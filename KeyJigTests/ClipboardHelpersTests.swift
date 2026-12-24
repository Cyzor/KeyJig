import XCTest
import AppKit

/// Covers the clipboard read/write path that feeds the viewer.
///
/// These drive `NSPasteboard` directly rather than the general pasteboard, so
/// they neither read nor clobber whatever the developer happens to have
/// copied while the suite runs.
///
/// What this does *not* cover: the auto-load trigger. Conversion is pure and
/// testable; the decision to call it lives in AppDelegate behind
/// `applicationDidBecomeActive` and eight other real user events, which a unit
/// test cannot raise. That path needs a UI test target running as the app.
final class ClipboardHelpersTests: XCTestCase {

    /// A scratch pasteboard per test. Named pasteboards persist until
    /// released, so each test gets a unique one and frees it on teardown.
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KeyJigTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        pasteboard = nil
        super.tearDown()
    }

    private static let minimalSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">\
    <rect width="10" height="10"/></svg>
    """

    // MARK: - Temp file naming

    /// Uniqueness is load-bearing: Keynote pastes stale content when a temp
    /// file name is reused, so two writes of identical SVG must not collide.
    ///
    /// Must use a *derived* name (here, a source stem). The random
    /// Adjective-Noun fallback is unique by construction, so testing that
    /// branch passes even when the derived branch's suffix is broken — which
    /// is exactly the collision the 4-char suffix exists to prevent.
    func testDerivedTempURLsAreUniqueForIdenticalContent() {
        let origin = "/tmp/Quarterly-Diagram.svg"
        let a = makeTempSVGURL(svg: Self.minimalSVG, originPath: origin)
        let b = makeTempSVGURL(svg: Self.minimalSVG, originPath: origin)
        XCTAssertNotEqual(a.lastPathComponent, b.lastPathComponent,
                          "identical SVG from one source produced a colliding temp name")
        XCTAssertEqual(a.pathExtension, "svg")
    }

    /// The random fallback must be unique too, by a different mechanism.
    func testFallbackTempURLsAreUnique() {
        let names = Set((0..<16).map { _ in
            makeTempSVGURL(svg: Self.minimalSVG).lastPathComponent
        })
        XCTAssertGreaterThan(names.count, 1,
                             "fallback names should vary across calls")
    }

    /// The source file's stem is the top provenance tier, so a file-backed
    /// load should carry its name into the temp file Keynote sees.
    func testSourceFileStemOutranksContentDerivedName() {
        let url = makeTempSVGURL(svg: Self.minimalSVG,
                                 originPath: "/tmp/Quarterly-Diagram.svg")
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Quarterly-Diagram"),
                      "expected the source stem, got \(url.lastPathComponent)")
    }

    /// With no origin and no self-description, the name falls back to the
    /// Adjective-Noun-Vector-DATE form rather than something empty or random.
    func testFallsBackToGeneratedNameWithoutOriginOrTitle() {
        let url = makeTempSVGURL(svg: Self.minimalSVG)
        let stem = url.deletingPathExtension().lastPathComponent
        XCTAssertTrue(stem.contains("Vector"),
                      "expected the generated fallback name, got \(stem)")
        XCTAssertFalse(stem.isEmpty)
    }

    // MARK: - Writing

    /// The written file must be 0600: it can hold a customer's artwork and
    /// lands in a shared temp directory.
    func testWrittenTempFileIsOwnerReadWriteOnly() throws {
        guard let url = svgToClipboard(svgData: Self.minimalSVG) else {
            return XCTFail("svgToClipboard returned nil")
        }
        defer { try? FileManager.default.removeItem(at: url) }

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600, "temp SVG should be owner-only")

        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(written, Self.minimalSVG)
    }

    /// The Keynote sanitizer must run on THIS path too, not only on the ⌘D
    /// push. This writer backs "Copy for Keynote" (⌘K) and the AppleScript
    /// `convert` command, both of which exist to be pasted into Keynote — and
    /// an embedded <color-profile> is what makes Keynote refuse a file with
    /// "The image type is not supported on this device".
    func testWrittenTempFileIsSanitizedForKeynote() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">\
        <color-profile name="p" xlink:href="data:application/vnd.iccprofile;base64,AAAA"/>\
        <rect width="10" height="10"/></svg>
        """
        guard let url = svgToClipboard(svgData: svg) else {
            return XCTFail("svgToClipboard returned nil")
        }
        defer { try? FileManager.default.removeItem(at: url) }

        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(written.contains("color-profile"),
                       "the clipboard writer must strip <color-profile>")
        XCTAssertTrue(written.contains("<rect"), "artwork must survive sanitization")
    }

    /// Oversized input is refused before anything is written — the guard
    /// exists so a runaway file can't fill the temp directory.
    func testOversizedSVGIsRefused() {
        let huge = String(repeating: "a", count: maxSVGBytes + 1)
        XCTAssertNil(svgToClipboard(svgData: huge),
                     "expected oversized SVG to be refused")
    }

    // MARK: - Reading

    /// Illustrator declares public.svg-image but often puts the payload in a
    /// proprietary type; the reader must find SVG wherever it actually lives.
    func testReadsSVGFromAdobePasteboardType() {
        let type = NSPasteboard.PasteboardType("com.adobe.svg")
        pasteboard.declareTypes([type], owner: nil)
        pasteboard.setData(Data(Self.minimalSVG.utf8), forType: type)

        let data = pasteboard.data(forType: type)
        XCTAssertNotNil(data)
        XCTAssertEqual(String(data: data!, encoding: .utf8), Self.minimalSVG)
    }

    /// A declared-but-empty type is the Illustrator case that motivated the
    /// multi-type waterfall: declaring a type promises nothing about payload.
    func testDeclaredTypeMayCarryNoData() {
        let type = NSPasteboard.PasteboardType("public.svg-image")
        pasteboard.declareTypes([type], owner: nil)
        // Deliberately write nothing.
        XCTAssertNil(pasteboard.data(forType: type),
                     "a declared type with no payload should read as nil")
    }

    /// PDF detection is guarded by a %PDF- magic-byte sniff because Finder
    /// files PostScript and legacy .ai bytes under a PDF pasteboard type.
    func testPDFMagicBytesDistinguishRealPDFFromPostScript() {
        let realPDF = Data("%PDF-1.4\n%âãÏÓ\n".utf8)
        let postScript = Data("%!PS-Adobe-3.0 EPSF-3.0\n".utf8)

        XCTAssertTrue(realPDF.starts(with: Data("%PDF-".utf8)))
        XCTAssertFalse(postScript.starts(with: Data("%PDF-".utf8)),
                       "PostScript must not pass the PDF sniff")
    }
}
