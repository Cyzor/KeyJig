import XCTest

/// Guards the macOS-version split in the permissions code.
///
/// KeyJig ships one build for macOS 12 through 27.3+, which have two very
/// different Accessibility models:
///
///   - 12 … 27.2  — one global grant; `Privacy_Accessibility` is the only
///                  Settings anchor, and `tccutil` has no per-target service.
///   - 27.3 +     — grants are per-target ("System & App Protection Override").
///                  `AccessibilityPerTarget` exists, and `AXIsProcessTrusted()`
///                  returns true even when the AX call is then refused.
///
/// `accessibilityIsPerTarget` in KeynoteIntegration.swift is the single switch
/// between those worlds. It lives in the app target (which drags in AppState and
/// the whole graph, so it can't be compiled in here), so these tests pin the
/// *predicate* rather than importing it. Keep the expression below identical to
/// the one there.
///
/// Measured on real systems, 2026-12-09, via UTM guests:
///
/// | tccutil reset …       | macOS 15.6.1 | macOS 27.3 |
/// |-----------------------|--------------|------------|
/// | Accessibility         | rc=0         | rc=0       |
/// | AccessibilityPerTarget| rc=70 ✗      | rc=0       |
/// | (bogus service)       | rc=70 ✗      | rc=70 ✗    |
///
/// A pre-27.3 system fails the per-target reset with the *same* code as a
/// completely bogus service name, so issuing it unconditionally would report a
/// failure over an otherwise successful reset. Hence the gate.
final class PermissionGatingTests: XCTestCase {

    /// Mirror of `accessibilityIsPerTarget`'s expression.
    private func isPerTarget(_ major: Int, _ minor: Int) -> Bool {
        (major, minor) >= (27, 3)
    }

    func testLegacyAccessibilityModelBelow27_3() {
        // Every shipping macOS from the deployment target up to 27.2.
        for (major, minor) in [(12, 0), (12, 7), (13, 0), (14, 5),
                               (15, 3), (15, 6), (26, 0), (27, 0), (27, 2)] {
            XCTAssertFalse(isPerTarget(major, minor),
                           "macOS \(major).\(minor) predates per-target Accessibility")
        }
    }

    func testPerTargetModelFrom27_3Onward() {
        for (major, minor) in [(27, 3), (27, 4), (27, 10), (28, 0), (28, 1), (30, 0)] {
            XCTAssertTrue(isPerTarget(major, minor),
                          "macOS \(major).\(minor) uses per-target Accessibility")
        }
    }

    /// The boundary itself — 27.2 → 27.3 is where behavior flips, and a
    /// `>=` written against the major version alone would get 27.0–27.2 wrong.
    func testBoundaryIsExactly27_3() {
        XCTAssertFalse(isPerTarget(27, 2))
        XCTAssertTrue(isPerTarget(27, 3))
    }

    /// A minor-version bump must not drag the major comparison along: 28.0 is
    /// newer than 27.3 even though its minor version is lower.
    func testLaterMajorWithLowerMinorStillPerTarget() {
        XCTAssertTrue(isPerTarget(28, 0))
        XCTAssertTrue(isPerTarget(29, 1))
    }
}
