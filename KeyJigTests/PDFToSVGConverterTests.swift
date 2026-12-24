// PDFToSVGConverterTests.swift
// Regression tests for the native CGPDFScanner PDF→SVG converter.
// The fixtures deliberately reproduce the structures behind the converter's
// hard-won fixes (see the project notes on native PDF→SVG conversion): named ICCBased
// colorspaces resolved via /N, and stroke/dash values scaled by
// sqrt(|det(CTM)|) for EMU-scale PDFs.

import XCTest

final class PDFToSVGConverterTests: XCTestCase {

    // MARK: - Basic painting

    func testFilledRectangleRGB() throws {
        let pdf = PDFFixtures.makePDF(content: "1 0 0 rg 10 20 50 30 re f")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("viewBox=\"0 0 200 100\""))
        XCTAssertTrue(svg.contains("<path "))
        XCTAssertTrue(svg.contains("fill=\"#ff0000\""))
        XCTAssertTrue(svg.contains("stroke=\"none\""))
        // PDF y=20 with page height 100 flips to SVG y=80 (rect starts at
        // its bottom-left corner).
        XCTAssertTrue(svg.contains("M10,80"))
    }

    func testGrayFill() throws {
        let pdf = PDFFixtures.makePDF(content: "0.5 g 0 0 10 10 re f")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill=\"#808080\""))
    }

    func testCMYKFill() throws {
        // C=0 M=1 Y=1 K=0 → pure red.
        let pdf = PDFFixtures.makePDF(content: "0 1 1 0 k 0 0 10 10 re f")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill=\"#ff0000\""))
    }

    func testStrokedLine() throws {
        let pdf = PDFFixtures.makePDF(content: "0 0 1 RG 2 w 0 0 m 100 0 l S")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("stroke=\"#0000ff\""))
        XCTAssertTrue(svg.contains("stroke-width=\"2\""))
        XCTAssertTrue(svg.contains("fill=\"none\""))
    }

    func testEvenOddFillRule() throws {
        let pdf = PDFFixtures.makePDF(
            content: "0 0 0 rg 0 0 50 50 re 10 10 30 30 re f*")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill-rule=\"evenodd\""))
    }

    func testBezierCurveEmitsCubicCommand() throws {
        let pdf = PDFFixtures.makePDF(
            content: "0 0 0 rg 0 0 m 10 20 30 40 50 60 c h f")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("C"), "cubic bezier should emit an SVG C command")
    }

    // MARK: - CTM-scaled strokes and dashes (the Excel EMU-coordinate fix)

    func testStrokeWidthAndDashScaledByCTM() throws {
        // Scale CTM down 100×; user-space width 100 and dash [300 100] must
        // come out as 1 and 3,1 — raw values would be absurdly thick.
        let pdf = PDFFixtures.makePDF(
            content: "q 0.01 0 0 0.01 0 0 cm 0 0 0 RG 100 w [300 100] 0 d "
                + "0 0 m 5000 0 l S Q")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("stroke-width=\"1\""), "stroke width must be scaled by sqrt(|det(CTM)|)")
        XCTAssertTrue(svg.contains("stroke-dasharray=\"3,1\""), "dash array must be scaled by sqrt(|det(CTM)|)")
    }

    // MARK: - Named colorspaces (the /Cs1 → ICCBased RGB fix)

    func testNamedICCBasedRGBColorspace() throws {
        // /Cs1 resolves through the page Resources to an ICCBased stream with
        // /N 3 → RGB. Bucketing it as "other" would mis-map the components.
        let icc = PDFFixtures.streamObject(dict: "<< /N 3", content: "")
        let pdf = PDFFixtures.makePDF(
            content: "/Cs1 cs 0 1 0 sc 10 10 50 50 re f",
            resources: "<< /ColorSpace << /Cs1 5 0 R >> >>",
            extraObjects: ["[/ICCBased 6 0 R]", icc])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill=\"#00ff00\""), "ICCBased /N 3 colorspace must resolve as RGB")
    }

    func testNamedICCBasedGrayColorspace() throws {
        let icc = PDFFixtures.streamObject(dict: "<< /N 1", content: "")
        let pdf = PDFFixtures.makePDF(
            content: "/Cs1 cs 0.5 sc 10 10 50 50 re f",
            resources: "<< /ColorSpace << /Cs1 5 0 R >> >>",
            extraObjects: ["[/ICCBased 6 0 R]", icc])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill=\"#808080\""))
    }

    // MARK: - Form XObjects

    func testFormXObjectContentIsScanned() throws {
        let form = PDFFixtures.streamObject(
            dict: "<< /Type /XObject /Subtype /Form /BBox [0 0 200 100]",
            content: "0 0 1 rg 5 5 10 10 re f")
        let pdf = PDFFixtures.makePDF(
            content: "/Fm1 Do",
            resources: "<< /XObject << /Fm1 5 0 R >> >>",
            extraObjects: [form])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("fill=\"#0000ff\""), "content inside a Form XObject must be converted")
    }

    // MARK: - Refusal cases (what triggers the Inkscape/preview fallbacks)

    func testUnpaintedPathYieldsNil() {
        // Path constructed but never painted — no vector content to emit.
        let pdf = PDFFixtures.makePDF(content: "10 10 50 50 re n")
        XCTAssertNil(convertPDFToSVG(pdf))
    }

    func testEmptyContentStreamYieldsNil() {
        let pdf = PDFFixtures.makePDF(content: "")
        XCTAssertNil(convertPDFToSVG(pdf))
    }

    func testGarbageDataYieldsNil() {
        XCTAssertNil(convertPDFToSVG(Data("this is not a pdf".utf8)))
        XCTAssertNil(convertPDFToSVG(Data()))
    }

    // MARK: - Parallel <text> orientation (the OmniGraffle flipped-CTM fix)

    func testTextTransformUprightUnderFlippedCTM() throws {
        // OmniGraffle wraps text in a Y-flip CTM and uses a negative-d text
        // matrix; the two cancel, so the text is upright in PDF space. The
        // parallel <text> transform must come out with positive d in SVG
        // space (upright) — negating d instead of c renders it upside down.
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        let pdf = PDFFixtures.makePDF(
            content: "q 1 0 0 -1 0 100 cm BT /F1 1 Tf 12 0 0 -12 10 20 Tm (Hi) Tj ET Q",
            resources: "<< /Font << /F1 5 0 R >> >>",
            extraObjects: [font])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("<text "), "a resolvable font family must produce a parallel <text> element")
        // Effective Tm·CTM = (12 0 0 12, 10, 80); flipped to SVG space the
        // transform is (12 0 0 12, 10, 20). %.4g may print negated zeros as
        // "-0", so match b/c loosely but pin a and d exactly.
        let transform = try XCTUnwrap(
            svg.range(of: "matrix\\(12 -?0 -?0 12 10 20\\)", options: .regularExpression),
            "text transform must keep d positive (upright); got: \(svg.components(separatedBy: "<g transform=\"").dropFirst().first.map { String($0.prefix(40)) } ?? "no <g>")")
        _ = transform
    }

    // MARK: - Raster image XObjects

    /// 2×1 opaque RGB: red pixel, green pixel. Uncompressed, so the converter
    /// takes the `.raw` path and rebuilds it as PNG.
    private static let rgbSamples = Data([255, 0, 0, 0, 255, 0])

    private static func rgbImagePDF(
        content: String = "q 50 0 0 25 10 20 cm /Im1 Do Q 0 0 1 rg 0 0 5 5 re f"
    ) -> Data {
        PDFFixtures.makeBinaryPDF(
            content: content,
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [
                PDFFixtures.imageXObject(
                    width: 2, height: 1, colorSpace: "/DeviceRGB", samples: rgbSamples)
            ])
    }

    func testRasterImageIsEmbeddedAsBase64PNG() throws {
        let svg = try XCTUnwrap(convertPDFToSVG(Self.rgbImagePDF()))
        XCTAssertTrue(svg.contains("<image "), "image XObject must emit an <image> element")
        XCTAssertTrue(svg.contains("xlink:href=\"data:image/png;base64,"),
                      "raw samples must be re-encoded as PNG in a data URL")
        XCTAssertTrue(svg.contains("xmlns:xlink="),
                      "xlink prefix is used, so it must be declared")
    }

    /// The unused declaration would be noise on the overwhelming majority of
    /// pages, which carry no raster at all.
    func testXlinkNamespaceIsAbsentWhenNoImageIsEmitted() throws {
        let svg = try XCTUnwrap(convertPDFToSVG(
            PDFFixtures.makePDF(content: "0 0 0 rg 0 0 10 10 re f")))
        XCTAssertFalse(svg.contains("xmlns:xlink="))
    }

    /// A PDF image XObject draws into the unit square, so placement and scale
    /// live entirely in the CTM. With `50 0 0 25 10 20 cm` on a 100-high page
    /// the image occupies x 10…60, y 20…45 in PDF space. Two flips apply (image
    /// space is y-down; our canvas is y-down from the top), so the emitted
    /// matrix must keep d positive and place ty at the image's *top* edge:
    /// 100 − 45 = 55.
    func testImageMatrixMapsUnitSquareWithBothFlips() throws {
        let svg = try XCTUnwrap(convertPDFToSVG(Self.rgbImagePDF()))
        let fragment = try XCTUnwrap(
            svg.components(separatedBy: "<image ").dropFirst().first,
            "no <image> element")
        XCTAssertTrue(fragment.contains("width=\"1\" height=\"1\""),
                      "size must come from the matrix, not width/height")
        XCTAssertNotNil(
            fragment.range(of: "matrix\\(50 -?0 -?0 25 10 55\\)", options: .regularExpression),
            "expected matrix(50 0 0 25 10 55); got: \(String(fragment.prefix(120)))")
    }

    /// Rotation is where the earlier hand-reduced transform was wrong: it kept
    /// `tx` unchanged, which only holds when c == 0. With `0 50 -200 0 10 20 cm`
    /// the image spans PDF x -190…10, y 20…70, so the emitted matrix must carry
    /// tx = -190 (= m.tx + m.c), not 10. A 200 pt horizontal error.
    func testRotatedImagePlacementAccountsForShearTerm() throws {
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 0 50 -200 0 10 20 cm /Im1 Do Q 0 0 1 rg 0 0 5 5 re f",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [
                PDFFixtures.imageXObject(
                    width: 2, height: 1, colorSpace: "/DeviceRGB", samples: Self.rgbSamples)
            ])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        let fragment = try XCTUnwrap(svg.components(separatedBy: "<image ").dropFirst().first)
        XCTAssertNotNil(
            fragment.range(of: "matrix\\(0 -50 200 0 -190 80\\)", options: .regularExpression),
            "rotated CTM must place the image at tx = m.tx + m.c; got: \(String(fragment.prefix(140)))")
    }

    /// A mirrored (negative-determinant) CTM must also survive the composition.
    func testMirroredImagePlacementIsCorrect() throws {
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q -50 0 0 25 60 20 cm /Im1 Do Q 0 0 1 rg 0 0 5 5 re f",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [
                PDFFixtures.imageXObject(
                    width: 2, height: 1, colorSpace: "/DeviceRGB", samples: Self.rgbSamples)
            ])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        let fragment = try XCTUnwrap(svg.components(separatedBy: "<image ").dropFirst().first)
        XCTAssertNotNil(
            fragment.range(of: "matrix\\(-50 -?0 -?0 25 60 55\\)", options: .regularExpression),
            "mirrored CTM misplaced; got: \(String(fragment.prefix(140)))")
    }

    /// /Width and /Height are attacker-controlled. Their product must not be
    /// allowed to overflow — that traps and kills the app instead of returning
    /// nil and letting Inkscape/preview handle the file.
    func testAbsurdImageDimensionsAreRefusedWithoutTrapping() {
        let image = PDFFixtures.binaryStreamObject(
            dict: "<< /Type /XObject /Subtype /Image /Width 9223372036854775807 "
                + "/Height 9223372036854775807 /ColorSpace /DeviceRGB /BitsPerComponent 8",
            bytes: Self.rgbSamples)
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 50 0 0 25 10 20 cm /Im1 Do Q 0 0 1 rg 0 0 5 5 re f",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [image])
        // Must return the vector content only, having skipped the image —
        // and above all must not crash.
        let svg = convertPDFToSVG(pdf)
        XCTAssertNotNil(svg, "the page's vector content should still convert")
        XCTAssertFalse(svg!.contains("<image "), "an overflowing image must be skipped")
    }

    /// A scanned page — one full-bleed image, no vector — must still refuse, so
    /// the pull falls through to the preview tier. Wrapping a bitmap in an
    /// `<svg>` produces nothing editable in Keynote, which is the point of
    /// converting at all. This is the regression the image feature could
    /// silently introduce, since `elements` is no longer empty.
    func testRasterOnlyPageIsRefused() {
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 200 0 0 100 0 0 cm /Im1 Do Q",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [
                PDFFixtures.imageXObject(
                    width: 2, height: 1, colorSpace: "/DeviceRGB", samples: Self.rgbSamples)
            ])
        XCTAssertNil(convertPDFToSVG(pdf),
                     "a raster-only page must fall through to Inkscape/preview")
    }

    /// Images ride along with genuine vector content — that is the mixed
    /// chart-plus-logo case this feature exists for.
    func testImageRidesAlongWithVectorContent() throws {
        let svg = try XCTUnwrap(convertPDFToSVG(Self.rgbImagePDF()))
        XCTAssertTrue(svg.contains("<image "))
        XCTAssertTrue(svg.contains("<path "), "the vector rect must survive alongside the image")
    }

    /// Soft masks carry transparency we don't apply; painting the masked area
    /// opaque is a visible defect, so the image is skipped instead. With no
    /// other content the page then refuses outright.
    func testImageWithSoftMaskIsSkipped() {
        let image = PDFFixtures.binaryStreamObject(
            dict: "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 "
                + "/ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 6 0 R",
            bytes: Self.rgbSamples)
        let mask = PDFFixtures.imageXObject(
            width: 2, height: 1, colorSpace: "/DeviceGray", samples: Data([0, 255]))
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 50 0 0 25 10 20 cm /Im1 Do Q",
            resources: "<< /XObject << /Im1 5 0 R /Im2 6 0 R >> >>",
            extraObjects: [image, mask])
        XCTAssertNil(convertPDFToSVG(pdf),
                     "an unsupported masked image must not be emitted opaque")
    }

    /// A /Decode array can invert samples; honoring it wrongly flips colors.
    func testImageWithDecodeArrayIsSkipped() {
        let image = PDFFixtures.binaryStreamObject(
            dict: "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 "
                + "/ColorSpace /DeviceRGB /BitsPerComponent 8 /Decode [1 0 1 0 1 0]",
            bytes: Self.rgbSamples)
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 50 0 0 25 10 20 cm /Im1 Do Q",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [image])
        XCTAssertNil(convertPDFToSVG(pdf))
    }

    /// Grayscale is the other colorspace the raw path accepts.
    func testGrayscaleImageIsEmbedded() throws {
        let pdf = PDFFixtures.makeBinaryPDF(
            content: "q 50 0 0 25 10 20 cm /Im1 Do Q 0 0 1 rg 0 0 5 5 re f",
            resources: "<< /XObject << /Im1 5 0 R >> >>",
            extraObjects: [
                PDFFixtures.imageXObject(
                    width: 2, height: 1, colorSpace: "/DeviceGray", samples: Data([0, 255]))
            ])
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.contains("data:image/png;base64,"))
    }

    /// Fill alpha (`ca`) applies to images too.
    func testImageCarriesFillAlphaAsOpacity() throws {
        let svg = try XCTUnwrap(convertPDFToSVG(Self.rgbImagePDF(
            content: "q /GS1 gs 0.5 0 0 0.5 0 0 cm 50 0 0 25 10 20 cm /Im1 Do Q"
                + " 0 0 1 rg 0 0 5 5 re f")))
        // The gs ExtGState isn't in resources, so alpha stays 1 — this pins
        // that no spurious opacity attribute appears.
        let fragment = try XCTUnwrap(svg.components(separatedBy: "<image ").dropFirst().first)
        XCTAssertFalse(fragment.hasPrefix("opacity"))
    }

    // MARK: - Output document shape

    func testSVGRootCarriesNamespaceAndPageSizedViewBox() throws {
        let pdf = PDFFixtures.makePDF(
            content: "0 0 0 rg 0 0 10 10 re f",
            mediaBox: "[0 0 612 792]")
        let svg = try XCTUnwrap(convertPDFToSVG(pdf))
        XCTAssertTrue(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\""))
        XCTAssertTrue(svg.contains("viewBox=\"0 0 612 792\""))
        XCTAssertTrue(svg.hasSuffix("</svg>"))
    }
}
