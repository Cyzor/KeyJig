import Cocoa
import os

private let log = Logger(subsystem: "com.cyzor.KeyJig", category: "Keynote")

// MARK: - Error type

enum KeynoteInsertError: LocalizedError {
    case keynoteNotRunning
    case keynoteTooOld(String)
    case noDocumentOpen
    case accessibilityDenied
    /// macOS 27.3+: we are trusted overall, but not for *this* Keynote —
    /// either the per-app grant is set to "Ask First" and has lapsed, or it
    /// was never extended to this app. Distinct from `accessibilityDenied`
    /// because the fix is a different control in a different pane.
    ///
    /// Carries the display name of the Keynote that was refused. With 14.x and
    /// 15+ installed side by side there are two apps to choose between in
    /// System Settings, so a message that just says "Keynote" names neither.
    case accessibilityLapsedForKeynote(String)
    case fileWriteError(Error)
    case pasteFailed

    var errorDescription: String? {
        switch self {
        case .keynoteNotRunning:
            return NSLocalizedString(
                "error.keynote.not_running",
                comment: "Error: Keynote is not running or has no document open")
        case .keynoteTooOld(let version):
            return String(
                format: NSLocalizedString(
                    "error.keynote.too_old",
                    comment: "Error: installed Keynote predates SVG import (needs 13.1+); %@ is the detected version"),
                version)
        case .noDocumentOpen:
            return NSLocalizedString(
                "error.keynote.no_document",
                comment: "Error: Keynote is running but has no open document")
        case .accessibilityDenied:
            return NSLocalizedString(
                "error.keynote.accessibility",
                comment: "Error: Accessibility access not granted")
        case .accessibilityLapsedForKeynote(let appName):
            return String(
                format: NSLocalizedString(
                    "error.keynote.accessibility_lapsed",
                    comment: "Error: permission to control Keynote has lapsed; set it to Always in the per-app list. %1$@ is the Keynote app's name (e.g. \"Keynote\" or \"Keynote Creator Studio\"); it appears twice, so translations may reorder or drop the second mention"),
                appName, appName)
        case .fileWriteError(let underlying):
            return underlying.localizedDescription
        case .pasteFailed:
            return NSLocalizedString(
                "error.keynote.paste_failed",
                comment: "Error: AX paste action did not succeed")
        }
    }
}

// MARK: - Accessibility scope (macOS 27.3+)

/// macOS 27.3 and later, where "System & App Protection Override" can grant
/// Accessibility for *chosen apps* rather than the whole Mac.
///
/// The per-target grant is the right one for KeyJig — it only ever drives
/// Keynote — but it has two sharp edges. The consent dialog's only
/// affirmative option is "Allow Until Tomorrow", and the persistent "Always"
/// setting is reachable only from System Settings afterward. And a grant that
/// is limited or lapsed still reads as trusted: `AXIsProcessTrusted()` returns
/// true while the actual AX call is refused.
let accessibilityIsPerTarget: Bool = {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return (v.majorVersion, v.minorVersion) >= (27, 3)
}()

/// System Settings destination for granting Accessibility.
///
/// This is `Privacy_Accessibility` on every version, including 27.3+. The
/// per-app list that 27.3 added — where a target is switched from "Ask First"
/// to "Always" — **cannot be linked to**: it is presented as a *sheet* from
/// this page (`AccessibilityDestinationsSheet` in SecurityPrivacyExtension),
/// not as a page of its own. `Privacy_AccessibilityApps` exists as a string in
/// that binary and is tempting, but no extension page is registered for it
/// (the Info.plist declares only `privacy-accessibility`), so System Settings
/// silently falls back to this same pane — the URL "works" while going
/// nowhere, which is worse than not trying. Verified on 27.3 RC.
///
/// So: send the user here, and have the UI text tell them to open the app list
/// and choose "Always". A link can't do that last step for them.
let accessibilityAppsSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

// MARK: - Keynote identity

/// Every bundle ID Keynote has shipped under, **newest identity first**.
///
/// Keynote 15.1 ("Creator Studio", January 2026) is a *separate app*, not an
/// update: it installs as `/Applications/Keynote Creator Studio.app` with the
/// iOS/visionOS identifier `com.apple.Keynote` and leaves any pre-15 install
/// in place. So both apps can be installed *and* both can be running, and a
/// hardcoded `com.apple.iWork.Keynote` silently misses the app the user is
/// actually working in ("Keynote isn't running" with Keynote on screen).
///
/// Order matters: it is the tiebreak when nothing else disambiguates.
let keynoteBundleIDs = ["com.apple.Keynote", "com.apple.iWork.Keynote"]

/// True when `bundleID` is any version of Keynote.
func isKeynoteBundleID(_ bundleID: String?) -> Bool {
    guard let bundleID else { return false }
    return keynoteBundleIDs.contains(bundleID)
}

/// Tracks the most recently activated Keynote, so the pipeline can target the
/// one the user is actually working in when both a 14.x and a 15.x install are
/// running.
///
/// The *instantaneous* frontmost app is useless at the moment of a push or
/// pull: the user just clicked KeyJig, so `NSWorkspace.frontmostApplication`
/// is KeyJig itself. `AppDelegate.appBeforePopover` covers only the popover
/// path — it is nil when the trigger came from a document window, which
/// silently collapsed the preference to "newest wins". Watching activations
/// gives one signal that is correct for both trigger paths.
final class KeynoteActivationTracker {
    static let shared = KeynoteActivationTracker()
    private var observer: NSObjectProtocol?

    /// Main thread only — written from the workspace notification queue (.main)
    /// and read via `preferredKeynoteApp()`, which asserts the same.
    private(set) var lastActive: NSRunningApplication?

    private init() {}

    /// Call once at launch. The tracker has to be listening *before* the first
    /// push or pull, or it has no activation history to answer from.
    func start() {
        guard observer == nil else { return }
        // Seed from the current frontmost so a session in which the user never
        // switches apps still resolves to the right Keynote.
        if let front = NSWorkspace.shared.frontmostApplication,
           isKeynoteBundleID(front.bundleIdentifier) {
            lastActive = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                    isKeynoteBundleID(app.bundleIdentifier) else { return }
                self?.lastActive = app
        }
    }
}

/// Best available signal for *which* Keynote the user means, most trustworthy
/// first. Pass the result as `runningKeynote(preferring:)`.
///
/// Deliberately separate from the `prevFrontApp` used for focus restoration:
/// that one must stay the user's real previous app (InDesign, say), while this
/// one is only ever a Keynote. Conflating them would restore focus to Keynote
/// after a pull.
///
/// **Main thread only.**
func preferredKeynoteApp() -> NSRunningApplication? {
    assert(Thread.isMainThread, "preferredKeynoteApp must be called on the main thread")
    // 1. The app that was frontmost before the popover took focus — exact when
    //    the pull was triggered from the menu-bar popover.
    if let app = AppDelegate.shared?.appBeforePopover,
       isKeynoteBundleID(app.bundleIdentifier) {
        return app
    }
    // 2. The last Keynote to activate. The only usable signal for a
    //    window-triggered push/pull, where (1) is nil and the live frontmost
    //    app is KeyJig.
    if let app = KeynoteActivationTracker.shared.lastActive, !app.isTerminated {
        return app
    }
    // 3. Nothing better — let runningKeynote fall through to newest-first.
    return nil
}

/// The Keynote the user is actually working in.
///
/// `preferring` should come from `preferredKeynoteApp()`. When it names a
/// Keynote it wins outright — with both versions running it is the only
/// trustworthy signal for which one the user means, and guessing wrong pastes
/// into the wrong document. Otherwise: any running Keynote, newest identity
/// first.
func runningKeynote(preferring preferred: NSRunningApplication? = nil) -> NSRunningApplication? {
    if let preferred, isKeynoteBundleID(preferred.bundleIdentifier), !preferred.isTerminated {
        return preferred
    }
    for bundleID in keynoteBundleIDs {
        if let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).first {
            return app
        }
    }
    return nil
}

/// Bundle ID to address Keynote by — the running instance's when there is one,
/// else the newest *installed*. Used for AppleScript (`tell application id …`)
/// and for the Automation permission request, both of which must name the same
/// app the rest of the pipeline drives. Falls back to the modern ID so a
/// not-installed Keynote still produces a coherent (if unsatisfiable) target.
func keynoteBundleID(preferring preferred: NSRunningApplication? = nil) -> String {
    if let running = runningKeynote(preferring: preferred),
       let bundleID = running.bundleIdentifier {
        return bundleID
    }
    for bundleID in keynoteBundleIDs
    where NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil {
        return bundleID
    }
    return keynoteBundleIDs[0]
}

// MARK: - Keynote version

/// Version string of the user's Keynote (e.g. "15.3.1"), read from the app
/// bundle's Info.plist — no Apple Events, no launch required. Prefers the
/// running instance's bundle; falls back to the newest installed app. nil when
/// Keynote isn't installed or the plist is unreadable.
func keynoteVersionString(preferring preferred: NSRunningApplication? = nil) -> String? {
    let url = runningKeynote(preferring: preferred)?.bundleURL
        ?? keynoteBundleIDs.lazy.compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }.first
    guard let url, let bundle = Bundle(url: url) else { return nil }
    return bundle.infoDictionary?["CFBundleShortVersionString"] as? String
}

/// Name to call the user's Keynote in UI text — "Keynote" for 14.x and
/// earlier, "Keynote Creator Studio" for the 15+ app.
///
/// **Read the raw Info.plist value, not the localized one.** Every obvious
/// source collapses the two apps to the same string, which is the whole bug
/// this exists to fix (measured, both installed):
///
/// | source | 14.5 | 15+/16 |
/// |---|---|---|
/// | `NSRunningApplication.localizedName` | Keynote | Keynote |
/// | `CFBundleName` | Keynote | Keynote |
/// | `object(forInfoDictionaryKey:)` (localized) | Keynote | **Keynote** |
/// | `FileManager.displayName` | Keynote.app | Keynote.app |
/// | `infoDictionary["CFBundleDisplayName"]` (raw) | Keynote | **Keynote Creator Studio** |
///
/// `object(forInfoDictionaryKey:)` is the trap: it performs the localized
/// lookup, and the 15+ app's `.lproj` tables map its display name back to
/// plain "Keynote". Only the raw plist value distinguishes them. The bundle's
/// file name agrees with the raw value and is the fallback.
///
/// Falls back to a generic localized "Keynote" when nothing is installed, so
/// callers can always interpolate something sensible.
func keynoteDisplayName(preferring preferred: NSRunningApplication? = nil) -> String {
    let url = runningKeynote(preferring: preferred)?.bundleURL
        ?? keynoteBundleIDs.lazy.compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }.first
    if let url {
        if let raw = Bundle(url: url)?.infoDictionary?["CFBundleDisplayName"] as? String,
           !raw.isEmpty {
            return raw
        }
        return url.deletingPathExtension().lastPathComponent
    }
    return NSLocalizedString(
        "app.keynote.generic_name",
        comment: "Fallback name for Keynote when no copy is installed")
}

/// Keynote's version for the log line, tagged when it is newer than anything
/// we've verified (see `isUntestedKeynoteVersion`).
///
/// Both pipelines log version + bundle ID so reports are triageable; this is
/// the one place that decides how that value reads, so push and pull can't
/// drift apart. Safe to interpolate with `privacy: .public` — the value comes
/// from Keynote's own Info.plist, never from user content.
func keynoteVersionLogString(preferring preferred: NSRunningApplication? = nil) -> String {
    guard let version = keynoteVersionString(preferring: preferred) else { return "unknown" }
    return isUntestedKeynoteVersion(version) ? "\(version) (untested)" : version
}

/// Keynote gained SVG import in 13.1 (June 2023 iWork update); the push
/// pipeline pastes an SVG file URL, so anything older silently produces
/// nothing on the slide. Unknown versions pass — feature absence will
/// surface as a paste error, which beats wrongly blocking a capable Keynote.
private func keynoteSupportsSVGImport(_ version: String?) -> Bool {
    guard let version else { return true }
    let parts = version.split(separator: ".").compactMap { Int($0) }
    guard let major = parts.first else { return true }
    let minor = parts.count > 1 ? parts[1] : 0
    return major > 13 || (major == 13 && minor >= 1)
}

// MARK: - Public entry point

/// Writes svgData to a temp file and inserts it into the current Keynote slide.
///
/// Uses pasteboard + AX menu-item press (not keystroke simulation).
/// The general pasteboard is saved before writing and restored after Keynote
/// reads it, minimising disruption to clipboard contents.
///
/// Must be called on the main thread. Calls completion on the main thread.
/// `originPath` is the source file the SVG was loaded from (AppState.svgURL),
/// used to derive a meaningful temp-file name; pass "" or nil when unknown.
func sendSVGToKeynote(
    svgData: String, originPath: String? = nil,
    completion: @escaping (KeynoteInsertError?) -> Void
) {
    assert(Thread.isMainThread, "sendSVGToKeynote must be called on the main thread")

    // 1. Write SVG to a temp file — clipboard untouched so far.
    let tempURL = makeTempSVGURL(svg: svgData, originPath: originPath)
    do {
        try sanitizeSVGForKeynote(svgData).write(to: tempURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
    } catch {
        log.error("Failed to write temp SVG: \(error.localizedDescription, privacy: .public)")
        completion(.fileWriteError(error))
        return
    }

    // 2. Verify Keynote is running. Resolved across both Keynote identities
    //    (see keynoteBundleIDs) and biased toward the app the user was last
    //    in, so a 14.x/15.x side-by-side install targets the right one.
    guard let keynoteApp = runningKeynote(preferring: preferredKeynoteApp()) else {
        completion(.keynoteNotRunning)
        return
    }
    let targetBundleID = keynoteApp.bundleIdentifier ?? keynoteBundleIDs[0]

    // 2b. Version gate: SVG paste needs Keynote ≥ 13.1. Logged either way so
    //     reports from untested versions are triageable.
    let keynoteVersion = keynoteVersionString(preferring: keynoteApp)
    log.info("push: Keynote \(keynoteVersionLogString(preferring: keynoteApp), privacy: .public) (\(targetBundleID, privacy: .public))")
    if !keynoteSupportsSVGImport(keynoteVersion) {
        completion(.keynoteTooOld(keynoteVersion ?? "?"))
        return
    }

    // 3. Verify Keynote has a document open (NSAppleScript is synchronous;
    //    main thread only — the timeout keeps a modally-blocked Keynote from
    //    beachballing KeyJig for the ~2-minute default AE timeout). Addressed
    //    by bundle ID, not name: with both Keynotes installed the process name
    //    is "Keynote" for either, so `tell application "Keynote"` is ambiguous.
    //    30 s, not 10 — Keynote 15 can take >15 s to answer its *first* Apple
    //    Event after launch, which spuriously failed the first push/pull.
    var scriptError: NSDictionary?
    NSAppleScript(source: """
        tell application id "\(targetBundleID)"
            with timeout of 30 seconds
            if not (exists front document) then error number -1728
            end timeout
        end tell
    """)!.executeAndReturnError(&scriptError)
    if scriptError != nil {
        completion(.noDocumentOpen)
        return
    }

    // 4. Check Accessibility permission. Prompts on first call if not yet granted.
    if !AXIsProcessTrusted() {
        AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        completion(.accessibilityDenied)
        return
    }

    // 5. Snapshot the general pasteboard so we can restore it after the paste.
    let snapshot = snapshotGeneralPasteboard()

    // 6. Place the SVG file URL on the general pasteboard.
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects([tempURL as NSURL])
    // Remember the count of *our* write so the delayed restore can detect a
    // pasteboard change by the user (or another app) and stand down.
    let pasteboardChangeCount = pb.changeCount

    // 7. Bring Keynote forward.
    let pid = keynoteApp.processIdentifier
    if #available(macOS 14.0, *) {
        keynoteApp.activate()
    } else {
        keynoteApp.activate(options: .activateIgnoringOtherApps)
    }

    // 8. Click the Paste menu item by its keyboard shortcut character — language-independent,
    //    no keystroke simulation.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        let outcome = pressMenuItemWithCmdChar("v", appPID: pid)
        log.info("AX paste press outcome: \(String(describing: outcome), privacy: .public)")

        // A refusal here, rather than at the AXIsProcessTrusted() gate above,
        // is the macOS 27.3 per-target case: trusted overall, not for this
        // Keynote. Reporting it as a generic paste failure would send the
        // user hunting for a problem in their artwork.
        let error: KeynoteInsertError?
        switch outcome {
        case .pressed:
            error = nil
        case .notPermitted:
            // Name the app that was actually refused — `keynoteApp` is the one
            // this push resolved and drove, not a fresh lookup that could pick
            // the other install.
            error = accessibilityIsPerTarget
                ? .accessibilityLapsedForKeynote(keynoteDisplayName(preferring: keynoteApp))
                : .accessibilityDenied
        case .menuItemNotFound, .pressFailed:
            error = .pasteFailed
        }

        // 9. Report the result now; restore the pasteboard later. The restore
        //    is deliberately generous (1.5 s): a busy Keynote can resolve the
        //    paste well after the AX press returns, and restoring too early
        //    makes it paste the user's old clipboard instead. The file URL on
        //    the pasteboard stays valid throughout, so a late restore is safe.
        completion(error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            // Skip the restore if something else (the user, another app)
            // changed the pasteboard in the meantime — don't clobber it.
            if NSPasteboard.general.changeCount == pasteboardChangeCount {
                restoreGeneralPasteboard(snapshot)
            }
        }
    }
}

// MARK: - Pasteboard snapshot / restore

private struct PasteboardEntry {
    let type: NSPasteboard.PasteboardType
    let data: Data
}

/// Per-flavor ceiling for the snapshot. A copied Keynote slide can carry tens
/// of MB in its native flavor; holding (and later re-writing) that much data
/// for a best-effort clipboard restore isn't worth the memory and main-thread
/// cost, so oversized flavors are dropped from the snapshot.
private let maxSnapshotFlavorBytes = 16 * 1024 * 1024

private func snapshotGeneralPasteboard() -> [[PasteboardEntry]] {
    let pb = NSPasteboard.general
    return (pb.pasteboardItems ?? []).map { item in
        item.types.compactMap { type in
            guard let data = item.data(forType: type) else { return nil }
            guard data.count <= maxSnapshotFlavorBytes else {
                log.info("pasteboard snapshot: dropping \(type.rawValue, privacy: .public) (\(data.count, privacy: .public) bytes)")
                return nil
            }
            return PasteboardEntry(type: type, data: data)
        }
    }
}

private func restoreGeneralPasteboard(_ snapshot: [[PasteboardEntry]]) {
    guard !snapshot.isEmpty else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    let items: [NSPasteboardItem] = snapshot.map { entries in
        let item = NSPasteboardItem()
        for e in entries { item.setData(e.data, forType: e.type) }
        return item
    }
    pb.writeObjects(items)
}

// MARK: - AX menu-item press

/// Why an AX menu press didn't happen — the caller needs to tell "macOS
/// refused us" apart from "the menu wasn't where we looked", because only the
/// first one is the user's to fix.
enum AXPressOutcome: Equatable {
    case pressed
    /// macOS refused the Accessibility API. On macOS 27.3 this is reachable
    /// *while* `AXIsProcessTrusted()` still returns true — see
    /// `accessibilityLimitedToChosenApps`.
    case notPermitted
    /// We were allowed in, but no Command-only item with that shortcut
    /// character existed in the target's menu bar.
    case menuItemNotFound
    /// Allowed in, item found, but the press itself failed.
    case pressFailed(AXError)
}

/// Walks the menu bar of the given process looking for a menu item whose
/// keyboard shortcut character matches `char` with no extra modifiers (i.e.
/// Command-only, since Command is implicit for menu shortcuts).
///
/// Returns *why* it failed, not just that it did: under macOS 27.3's
/// per-target Accessibility a denial surfaces here rather than at the
/// `AXIsProcessTrusted()` gate, and it must not be reported to the user as a
/// generic paste failure.
func pressMenuItemWithCmdChar(_ char: String, appPID: pid_t) -> AXPressOutcome {
    let app = AXUIElementCreateApplication(appPID)

    var menuBarRef: AnyObject?
    let menuBarErr = AXUIElementCopyAttributeValue(
        app, kAXMenuBarAttribute as CFString, &menuBarRef)
    guard menuBarErr == .success, let menuBar = menuBarRef else {
        // This is where a per-target denial lands: reading another app's menu
        // bar is itself an Accessibility operation, so we're refused before
        // any press is attempted.
        //
        // Match `.apiDisabled` (-25211) only. Measured on 27.3: a refused read
        // returns -25211, while -25204 (`.cannotComplete`) is also what a dead
        // or unresponsive target PID returns — treating that as a permission
        // problem would send the user to System Settings over a Keynote that
        // simply quit mid-operation.
        if menuBarErr == .apiDisabled {
            log.error("AX menu bar refused (\(menuBarErr.rawValue, privacy: .public)) — Accessibility not in effect for this target")
            return .notPermitted
        }
        log.error("Could not get Keynote menu bar (AX \(menuBarErr.rawValue, privacy: .public))")
        return .menuItemNotFound
    }
    let menuBarElement = menuBar as! AXUIElement

    var topItemsRef: AnyObject?
    let topItemsErr = AXUIElementCopyAttributeValue(
        menuBarElement, kAXChildrenAttribute as CFString, &topItemsRef)
    guard topItemsErr == .success, let topItems = topItemsRef as? [AXUIElement] else {
        if topItemsErr == .apiDisabled {
            log.error("AX menu children refused (\(topItemsErr.rawValue, privacy: .public))")
            return .notPermitted
        }
        return .menuItemNotFound
    }

    for topItem in topItems {
        // Each menu-bar item has one child: the drop-down AXMenu.
        guard let menu = axFirstChild(of: topItem) else { continue }

        var itemsRef: AnyObject?
        guard AXUIElementCopyAttributeValue(
            menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
              let items = itemsRef as? [AXUIElement] else { continue }

        for item in items {
            var cmdCharRef: AnyObject?
            guard AXUIElementCopyAttributeValue(
                item, "AXMenuItemCmdChar" as CFString, &cmdCharRef) == .success,
                  let cmdChar = cmdCharRef as? String,
                  cmdChar.lowercased() == char else { continue }

            // Modifiers value 0 = Command only (Command is always implicit).
            var modRef: AnyObject?
            AXUIElementCopyAttributeValue(
                item, "AXMenuItemCmdModifiers" as CFString, &modRef)
            guard (modRef as? Int) == 0 else { continue }

            let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
            log.debug("Pressed Cmd+\(char, privacy: .public), AX result \(result.rawValue, privacy: .public)")
            if result == .success { return .pressed }
            if result == .apiDisabled {
                log.error("AX press refused (\(result.rawValue, privacy: .public))")
                return .notPermitted
            }
            return .pressFailed(result)
        }
    }

    log.error("No Cmd+\(char, privacy: .public) menu item found in Keynote")
    return .menuItemNotFound
}

private func axFirstChild(of element: AXUIElement) -> AXUIElement? {
    var ref: AnyObject?
    guard AXUIElementCopyAttributeValue(
        element, kAXChildrenAttribute as CFString, &ref) == .success,
          let children = ref as? [AXUIElement] else { return nil }
    return children.first
}
