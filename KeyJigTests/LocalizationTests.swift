import XCTest

/// Guards the four `.strings` catalogues against the two ways they break
/// silently — a key that exists in one language but not another, and a quoting
/// error that truncates the file.
///
/// Both have bitten this project. A `„Immer"` written with a straight closing
/// quote ended the string early and left the rest of the German file
/// unparseable; `▸` escapes (which `.strings` does not interpret) shipped
/// as a literal `u25b8` in an alert. Neither shows up in a build: a malformed
/// catalogue just makes `NSLocalizedString` return the key, and a missing key
/// does the same, so the app runs and shows gibberish only in that language.
///
/// These read the source `.lproj` directories directly rather than a built
/// bundle, so they fail at test time rather than after a release is cut.
final class LocalizationTests: XCTestCase {

    /// Every localization the app ships. `en` is the reference.
    private static let languages = ["en", "de", "es", "ja"]

    /// The repository's `KeyJig/` directory, derived from this file's own
    /// compile-time path — the test target has no TEST_HOST and copies no
    /// resources, so there is no bundle to look in.
    private static var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)      // …/KeyJigTests/LocalizationTests.swift
            .deletingLastPathComponent()     // …/KeyJigTests
            .deletingLastPathComponent()     // …/
            .appendingPathComponent("KeyJig")
    }

    private static func stringsURL(_ language: String) -> URL {
        sourceRoot
            .appendingPathComponent("\(language).lproj")
            .appendingPathComponent("Localizable.strings")
    }

    /// Parses a `.strings` file via the same plist machinery the OS uses, so a
    /// file that fails here is one the app would also fail to read.
    private func parse(_ language: String,
                       file: StaticString = #filePath,
                       line: UInt = #line) throws -> [String: String] {
        let url = Self.stringsURL(language)
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil)
        guard let dict = plist as? [String: String] else {
            XCTFail("\(language): not a string dictionary", file: file, line: line)
            return [:]
        }
        return dict
    }

    /// A catalogue that doesn't parse makes *every* lookup in that language
    /// fall back to the raw key. Rather than assert on a parsed result, this
    /// checks the file is well-formed at all.
    func testEveryCatalogueParses() throws {
        for language in Self.languages {
            let strings = try parse(language)
            XCTAssertFalse(strings.isEmpty,
                           "\(language) parsed to zero keys")
        }
    }

    /// Key parity. A translation dropped during an edit leaves the app showing
    /// a raw key like `settings.accessibility.limited` to users of that
    /// language, while the developer's own language looks perfect.
    func testAllLanguagesDefineTheSameKeys() throws {
        let reference = Set(try parse("en").keys)
        XCTAssertFalse(reference.isEmpty, "en defines no keys")

        for language in Self.languages where language != "en" {
            let keys = Set(try parse(language).keys)

            let missing = reference.subtracting(keys)
            XCTAssertTrue(missing.isEmpty,
                          "\(language) is missing \(missing.count) key(s): "
                          + missing.sorted().prefix(10).joined(separator: ", "))

            let extra = keys.subtracting(reference)
            XCTAssertTrue(extra.isEmpty,
                          "\(language) defines \(extra.count) key(s) absent from en: "
                          + extra.sorted().prefix(10).joined(separator: ", "))
        }
    }

    /// No value may be empty: an empty translation renders as blank UI, which
    /// reads as a layout bug rather than a missing string.
    func testNoValueIsEmpty() throws {
        for language in Self.languages {
            for (key, value) in try parse(language)
            where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                XCTFail("\(language): \(key) is empty")
            }
        }
    }

    /// `.strings` has no `\uXXXX` escape. A literal `▸` in the source does
    /// not become `▸` — it ships as the text `u25b8`, which is exactly what
    /// happened in the Start Over alert. Write the character itself instead.
    func testNoUnicodeEscapesSurviveIntoValues() throws {
        for language in Self.languages {
            for (key, value) in try parse(language) {
                XCTAssertFalse(value.contains("\\u"),
                               "\(language): \(key) contains a literal \\u escape")
                XCTAssertNil(value.range(of: #"(?<![A-Za-z0-9])u[0-9a-fA-F]{4}\b"#,
                                         options: .regularExpression),
                             "\(language): \(key) looks like a mangled \\uXXXX escape: \(value)")
            }
        }
    }

    /// Format specifiers must match the reference. A `%@` that becomes `%d` in
    /// translation crashes at substitution time, and a dropped one silently
    /// omits the value the sentence was built around.
    func testFormatSpecifiersMatchReference() throws {
        let reference = try parse("en")

        func specifiers(_ s: String) -> [String] {
            let pattern = #"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?[@dDiuUxXoOfeEgGcCsSpaAF]"#
            let range = NSRange(s.startIndex..., in: s)
            let regex = try! NSRegularExpression(pattern: pattern)
            return regex.matches(in: s, range: range).compactMap {
                Range($0.range, in: s).map { r in String(s[r]) }
            }.sorted()
        }

        for language in Self.languages where language != "en" {
            let translated = try parse(language)
            for (key, englishValue) in reference {
                guard let value = translated[key] else { continue }  // parity test owns this
                XCTAssertEqual(specifiers(englishValue), specifiers(value),
                               "\(language): \(key) has mismatched format specifiers")
            }
        }
    }
}
