import AppKit
import SwiftUI

private let inkscapeDownloadURL = URL(string: "https://inkscape.org/release/")!
private let ghostscriptWebURL = URL(string: "https://www.ghostscript.com/")!
private let mupdfWebURL = URL(string: "https://mupdf.com/")!
private let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
private let automationSettingsURL    = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

// MARK: - Tooltip Text Constants for Settings

struct SettingsTooltips {
    static let inkscapeDetails = NSLocalizedString(
        "tooltip.settings.details",
        comment: "Tooltip for the Details button in the Inkscape row")

    static let downloadInkscape = NSLocalizedString(
        "tooltip.settings.download",
        comment: "Tooltip for the Download button when Inkscape is not installed")

    static let accessibilityOpen = NSLocalizedString(
        "tooltip.settings.accessibility_open",
        comment: "Tooltip for the Open Settings button in the Accessibility row")

    static let accessibilityStartOver = NSLocalizedString(
        "tooltip.settings.accessibility_start_over",
        comment: "Tooltip for the Start Over button that clears the per-app Accessibility grant")
}

/// Clears KeyJig's Accessibility grant and asks for it again.
///
/// On macOS 27.3+ a grant limited to chosen apps cannot be removed in System
/// Settings — the `−` button stays dimmed — so without this the user has no
/// route back to a clean prompt. `AccessibilityPerTarget` is reset before
/// `Accessibility`: clearing the parent first can leave the per-target row
/// behind. tccutil is case-sensitive on the bundle ID and reports success
/// either way, so this uses Bundle.main's own identifier rather than a literal.
private func resetAccessibilityGrant() {
    guard let id = Bundle.main.bundleIdentifier else { return }
    DispatchQueue.global(qos: .userInitiated).async {
        // `AccessibilityPerTarget` first: clearing the parent grant first can
        // leave the per-target row orphaned. tccutil exits non-zero when it
        // actually failed (a bogus service name gives 70), so the status is
        // worth keeping rather than firing blind.
        //
        // The per-target service only exists on 27.3+. Asking older systems to
        // reset it fails — correctly — and would raise the failure alert over
        // an otherwise successful reset, so don't ask. (The button is gated to
        // 27.3 today, but this function shouldn't depend on that to be right.)
        var services = ["Accessibility"]
        if accessibilityIsPerTarget { services.insert("AccessibilityPerTarget", at: 0) }

        var resetOK = true
        for service in services {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, id]
            do { try reset.run() } catch { resetOK = false; continue }
            reset.waitUntilExit()
            if reset.terminationStatus != 0 { resetOK = false }
        }
        DispatchQueue.main.async {
            // Re-ask. macOS shows the consent alert only on an app's *first*
            // ask, so after a reset this often displays nothing at all — which
            // is why the button appeared to do nothing. Open System Settings
            // unconditionally so the click always has a visible result.
            //
            // The alert only offers "Allow Until Tomorrow" anyway; "Always"
            // lives in the app-list sheet, which has no URL of its own (see
            // accessibilityAppsSettingsURL), so the user has to open it there.
            AXIsProcessTrustedWithOptions(
                ["AXTrustedCheckOptionPrompt": true] as NSDictionary)
            AppDelegate.shared?.refreshAccessibilityState()
            NSWorkspace.shared.open(accessibilitySettingsURL)

            if !resetOK {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString(
                    "alert.accessibility.reset_failed.title",
                    comment: "Alert title when clearing the Accessibility grant failed")
                alert.informativeText = NSLocalizedString(
                    "alert.accessibility.reset_failed.body",
                    comment: "Alert body when clearing the Accessibility grant failed")
                alert.runModal()
            }
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @State private var showingInkscapeDetails = false
    @State private var hookTestMessage: String = ""
    @AppStorage("alwaysShowOptionalKeynoteButtons") private var alwaysShowOptionalKeynoteButtons = false
    @AppStorage("completionHookScript") private var completionHookScript = ""
    @AppStorage("showCompletionScript") private var showCompletionScript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
//            Text(NSLocalizedString(
//                "settings.section.integration",
//                comment: "Settings section heading"))
//                .font(.title3.weight(.semibold))
//
//            Divider()

            // Inkscape Section
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString(
                    "settings.external_deps",
                    comment: "Settings sub-heading for external tool dependencies"))
                    .font(.headline)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        switch appState.inkscapeStatus {
                        case .checking:
                            ProgressView()
                                .scaleEffect(0.8)
                            Text(NSLocalizedString(
                                "settings.inkscape.checking",
                                comment: "Status shown while checking for Inkscape"))
                                .font(.body)

                        case .installed(let paths):
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.title3)
                                .accessibilityLabel(NSLocalizedString(
                                    "accessibility.inkscape_installed",
                                    comment: "VoiceOver label for the green check shown when Inkscape is installed"))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(NSLocalizedString(
                                    "settings.inkscape.name",
                                    comment: "Inkscape application name label"))
                                    .font(.body)
                                    .fontWeight(.semibold)
                                Text(String.localizedStringWithFormat(
                                    NSLocalizedString(
                                        "settings.inkscape.locations",
                                        comment: "Installed Inkscape location count, e.g. 'Installed — 2 locations'"),
                                    paths.count))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button(NSLocalizedString(
                                "settings.inkscape.details",
                                comment: "Button that opens the Inkscape installation details sheet")) {
                                showingInkscapeDetails = true
                            }
                            .font(.caption)
                            .help(SettingsTooltips.inkscapeDetails)

                        case .notInstalled:
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                                .font(.title3)
                                .accessibilityLabel(NSLocalizedString(
                                    "accessibility.inkscape_missing",
                                    comment: "VoiceOver label for the warning icon shown when Inkscape is not installed"))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(NSLocalizedString(
                                    "settings.inkscape.name",
                                    comment: "Inkscape application name label"))
                                    .font(.body)
                                    .fontWeight(.semibold)
                                Text(NSLocalizedString(
                                    "settings.inkscape.not_found",
                                    comment: "Status shown when Inkscape is not installed"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button(NSLocalizedString(
                                "settings.inkscape.download",
                                comment: "Button label to download Inkscape")) {
                                NSWorkspace.shared.open(inkscapeDownloadURL)
                            }
                            .font(.caption)
                            .help(SettingsTooltips.downloadInkscape)
                        }
                    }

                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .hidden()
                        Link("https://inkscape.org/", destination: inkscapeDownloadURL)
                            .font(.caption)
                            .help(NSLocalizedString(
                                "tooltip.settings.inkscape_website",
                                comment: "Tooltip on the Inkscape website link in the settings card"))
                    }
                }
                .padding(12)
                .background(Color(.controlBackgroundColor))
                .cornerRadius(6)

                // ── Ghostscript ──────────────────────────────────────────
                CommandLineToolRow(
                    name: NSLocalizedString("settings.ghostscript.name",
                        comment: "Ghostscript application name"),
                    status: appState.ghostscriptStatus,
                    accessibilityInstalledLabel: NSLocalizedString(
                        "accessibility.ghostscript_installed",
                        comment: "VoiceOver label when Ghostscript is installed"),
                    accessibilityMissingLabel: NSLocalizedString(
                        "accessibility.ghostscript_missing",
                        comment: "VoiceOver label when Ghostscript is not installed"),
                    downloadURL: ghostscriptWebURL,
                    websiteURL: ghostscriptWebURL,
                    websiteTooltip: NSLocalizedString(
                        "tooltip.settings.ghostscript_website",
                        comment: "Tooltip on the Ghostscript website link in the settings card"))

                // ── MuPDF (mutool) ───────────────────────────────────────
                CommandLineToolRow(
                    name: NSLocalizedString("settings.mutool.name",
                        comment: "MuPDF application name"),
                    status: appState.mutoolStatus,
                    accessibilityInstalledLabel: NSLocalizedString(
                        "accessibility.mutool_installed",
                        comment: "VoiceOver label when MuPDF is installed"),
                    accessibilityMissingLabel: NSLocalizedString(
                        "accessibility.mutool_missing",
                        comment: "VoiceOver label when MuPDF is not installed"),
                    downloadURL: mupdfWebURL,
                    websiteURL: mupdfWebURL,
                    websiteTooltip: NSLocalizedString(
                        "tooltip.settings.mutool_website",
                        comment: "Tooltip on the MuPDF website link in the settings card"))
            }
            Divider()

            // Accessibility Section
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString(
                    "settings.section.permissions",
                    comment: "Settings section heading for OS permissions"))
                    .font(.headline)

                HStack(spacing: 12) {
                    // Three states, not two. `AXIsProcessTrusted()` returns true
                    // under a macOS 27.3 per-app grant even though the operation
                    // is then refused, so a plain granted/not-granted row shows a
                    // green check over a setup that doesn't actually work. The
                    // middle state says so.
                    if appState.accessibilityLapsedForKeynote {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.orange)
                            .font(.title3)
                            .accessibilityLabel(NSLocalizedString(
                                "accessibility.accessibility_limited",
                                comment: "VoiceOver label when Accessibility is granted but refused for Keynote"))
                    } else if appState.accessibilityGranted {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.title3)
                            .accessibilityLabel(NSLocalizedString(
                                "accessibility.accessibility_granted",
                                comment: "VoiceOver label when Accessibility permission is granted"))
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                            .font(.title3)
                            .accessibilityLabel(NSLocalizedString(
                                "accessibility.accessibility_needed",
                                comment: "VoiceOver label when Accessibility permission is not granted"))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString(
                            "settings.accessibility.name",
                            comment: "Accessibility permission row label"))
                            .font(.body)
                            .fontWeight(.semibold)
                        Text(appState.accessibilityLapsedForKeynote
                            ? NSLocalizedString(
                                "settings.accessibility.limited",
                                comment: "Status when Accessibility is granted but refused for Keynote")
                            : appState.accessibilityGranted
                            ? NSLocalizedString(
                                "settings.accessibility.granted",
                                comment: "Status when Accessibility permission is granted")
                            : NSLocalizedString(
                                "settings.accessibility.needed",
                                comment: "Status when Accessibility permission is not granted"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    // macOS 27.3+ only: a grant limited to chosen apps cannot be
                    // removed in System Settings (its − stays dimmed), so the
                    // user has no way back to a clean prompt without this.
                    //
                    // Shown only when access is actually insufficient — either
                    // untrusted outright, or trusted-but-refused for Keynote
                    // (the per-target case). This button *revokes* a grant, so
                    // offering it beside a working setup invites the user to
                    // destroy a good configuration to fix a problem they
                    // don't have.
                    if accessibilityIsPerTarget
                        && (!appState.accessibilityGranted
                            || appState.accessibilityLapsedForKeynote) {
                        Button(NSLocalizedString(
                            "settings.accessibility.start_over",
                            comment: "Button that clears the per-app Accessibility grant and asks again")) {
                            resetAccessibilityGrant()
                        }
                        .font(.caption)
                        .help(SettingsTooltips.accessibilityStartOver)
                    }

                    Button(NSLocalizedString(
                        "settings.accessibility.open_settings",
                        comment: "Button that opens System Settings to grant or revoke Accessibility permission")) {
                        NSWorkspace.shared.open(accessibilitySettingsURL)
                    }
                    .font(.caption)
                    .help(SettingsTooltips.accessibilityOpen)
                }
                .padding(12)
                .background(Color(.controlBackgroundColor))
                .cornerRadius(6)

                // Automation row — only surfaced when explicitly denied.
                // "Not yet determined" is fine: the system will prompt on first
                // use and grant automatically on approval, so no warning needed.
                if appState.keynoteAutomationGranted == false {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                            .font(.title3)
                            .accessibilityLabel(NSLocalizedString(
                                "accessibility.automation_denied",
                                comment: "VoiceOver label when Automation permission for Keynote is denied"))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(NSLocalizedString(
                                "settings.automation.name",
                                comment: "Automation permission row label"))
                                .font(.body)
                                .fontWeight(.semibold)
                            Text(NSLocalizedString(
                                "settings.automation.denied",
                                comment: "Status when Automation access for Keynote has been revoked"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Button(NSLocalizedString(
                            "settings.accessibility.open_settings",
                            comment: "Button that opens System Settings")) {
                            NSWorkspace.shared.open(automationSettingsURL)
                        }
                        .font(.caption)
                        .help(NSLocalizedString(
                            "tooltip.settings.automation_open",
                            comment: "Tooltip for the Open Settings button in the Automation row"))
                    }
                    .padding(12)
                    .background(Color(.controlBackgroundColor))
                    .cornerRadius(6)
                }
            }

            Text(NSLocalizedString(
                "settings.accessibility.description",
                comment: "Explanatory text about why Accessibility permission is needed"))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if appState.keynoteAutomationGranted == false {
                Text(NSLocalizedString(
                    "settings.automation.description",
                    comment: "Explanatory text shown when Automation permission for Keynote has been revoked"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Appearance Section
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString(
                    "settings.section.appearance",
                    comment: "Settings section heading for appearance options"))
                    .font(.headline)

                Toggle(isOn: $alwaysShowOptionalKeynoteButtons) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString(
                            "settings.appearance.always_show_keynote_buttons",
                            comment: "Toggle label: always show the optional Keynote pull buttons"))
                            .font(.body)
                        Text(NSLocalizedString(
                            "settings.appearance.always_show_keynote_buttons.description",
                            comment: "Description for the always-show Keynote buttons toggle"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if showCompletionScript {
                Divider()

                // Completion Hook Section
                // Shown via: defaults write com.cyzor.KeyJig showCompletionScript -bool true
                VStack(alignment: .leading, spacing: 8) {
                    Text(NSLocalizedString(
                        "settings.section.hook",
                        comment: "Settings section heading for the completion hook script"))
                        .font(.headline)

                    Text(NSLocalizedString(
                        "settings.hook.description",
                        comment: "Description for the completion hook script tokens"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    // The escaping rules and {source} values used to sit in the
                    // body text above, which repeated this very line. Kept as a
                    // tooltip on the tokens they describe.
                    Text("{svgPath}  ·  {svgName}  ·  {source}")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                        .help(NSLocalizedString(
                            "tooltip.settings.hook_tokens",
                            comment: "Tooltip explaining hook token escaping and the {source} values"))

                    ASScriptEditor(text: $completionHookScript)
                        .frame(minHeight: 88)

                    HStack(spacing: 8) {
                        if !hookTestMessage.isEmpty {
                            Text(hookTestMessage)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(NSLocalizedString(
                            "settings.hook.test",
                            comment: "Button to run the completion hook with the current result")) {
                            testCompletionHook()
                        }
                        .font(.caption)
                        .disabled(completionHookScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

        }
        .padding(24)
        .frame(minWidth: 400)
        .sheet(isPresented: $showingInkscapeDetails) {
            InkscapeDetailsView(appState: appState, isPresented: $showingInkscapeDetails)
        }
    }

    private func testCompletionHook() {
        let outputPath = appState.previewPDFURL?.path ?? appState.bridgeFileURL?.path ?? ""
        guard !outputPath.isEmpty else {
            hookTestMessage = NSLocalizedString(
                "settings.hook.test.no_result",
                comment: "Message shown when the test button is pressed but no conversion result is available")
            return
        }
        hookTestMessage = NSLocalizedString(
            "settings.hook.test.running",
            comment: "Message shown briefly while the test script is running")
        fireCompletionHook(outputPath: outputPath,
            svgName: svgDisplayName(for: appState),
            source: .test)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            hookTestMessage = ""
        }
    }
}

// MARK: - Command-line tool row (Ghostscript, MuPDF)

/// Displays the installed/not-found status of a single command-line tool.
/// Simpler than the Inkscape row: only one path, no details sheet.
private struct CommandLineToolRow: View {
    let name: String
    let status: CommandLineToolStatus
    let accessibilityInstalledLabel: String
    let accessibilityMissingLabel: String
    var downloadURL: URL? = nil
    var websiteURL: URL? = nil
    var websiteTooltip: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // Status icon
                switch status {
                case .checking:
                    ProgressView().scaleEffect(0.8)
                    Text(NSLocalizedString(
                        "settings.inkscape.checking",
                        comment: "Status shown while checking for a tool"))

                case .installed:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .font(.title3)
                        .accessibilityLabel(accessibilityInstalledLabel)

                case .notInstalled:
                    Image(systemName: "minus.circle")
                        .foregroundColor(.secondary)
                        .font(.title3)
                        .accessibilityLabel(accessibilityMissingLabel)
                }

                // Name + subtitle
                switch status {
                case .checking:
                    EmptyView()

                case .installed(let path):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.body).fontWeight(.semibold)
                        Text(path)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(NSLocalizedString(
                        "settings.cmdtool.reveal",
                        comment: "Button to reveal a command-line tool in Finder")) {
                        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                    }
                    .font(.caption)

                case .notInstalled:
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.body).fontWeight(.semibold)
                        Text(NSLocalizedString(
                            "settings.cmdtool.not_found",
                            comment: "Status shown when a command-line tool is not installed"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if let url = downloadURL {
                        Button(NSLocalizedString(
                            "settings.inkscape.download",
                            comment: "Button label to download a tool")) {
                            NSWorkspace.shared.open(url)
                        }
                        .font(.caption)
                        .help(NSLocalizedString(
                            "tooltip.settings.download_tool",
                            comment: "Tooltip for the Download button on a command-line tool row"))
                    }
                }
            }

            if let url = websiteURL {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .hidden()
                    Link(url.absoluteString, destination: url)
                        .font(.caption)
                        .help(websiteTooltip)
                }
            }
        }
        .padding(12)
        .background(Color(.controlBackgroundColor))
        .cornerRadius(6)
    }
}

// MARK: - Inkscape Details Sheet

struct InkscapeDetailsView: View {
    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(NSLocalizedString(
                    "settings.inkscape.installation_title",
                    comment: "Title of the Inkscape installation details sheet"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button(NSLocalizedString(
                    "settings.inkscape.done",
                    comment: "Button to close the Inkscape details sheet")) {
                    isPresented = false
                }
                .font(.caption)
                .help(NSLocalizedString(
                    "tooltip.settings.done",
                    comment: "Tooltip for the Done button in the Inkscape details sheet"))
            }

            if case .installed(let paths) = appState.inkscapeStatus {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(paths, id: \.self) { path in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                let textView = Text(path)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(3)

                                if #available(macOS 12.0, *) {
                                    textView.textSelection(.enabled)
                                } else {
                                    textView
                                }

                                HStack(spacing: 8) {
                                    Button(action: {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(path, forType: .string)
                                    }) {
                                        Text(NSLocalizedString(
                                            "settings.inkscape.copy",
                                            comment: "Button to copy an Inkscape path to clipboard"))
                                            .font(.caption)
                                    }
                                    .help(NSLocalizedString(
                                        "tooltip.settings.copy_path",
                                        comment: "Tooltip for the Copy path button"))

                                    Button(action: {
                                        NSWorkspace.shared.selectFile(
                                            path, inFileViewerRootedAtPath: "")
                                    }) {
                                        Text(NSLocalizedString(
                                            "settings.inkscape.reveal",
                                            comment: "Button to reveal an Inkscape installation in Finder"))
                                            .font(.caption)
                                    }
                                    .help(NSLocalizedString(
                                        "tooltip.settings.reveal",
                                        comment: "Tooltip for the Reveal in Finder button"))
                                }
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(Color(.controlBackgroundColor))
                        .cornerRadius(4)
                    }
                }
            } else {
                Text(NSLocalizedString(
                    "settings.inkscape.no_installation",
                    comment: "Message shown in the details sheet when no Inkscape is found"))
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 250)
    }
}

// MARK: - AppleScript syntax-highlighted editor

private struct ASScriptEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = ASHighlightingStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let tv = NSTextView(frame: .zero, textContainer: container)
        tv.isEditable = true
        tv.isSelectable = true
        tv.allowsUndo = true
        tv.isRichText = false
        tv.backgroundColor = .textBackgroundColor
        tv.textColor = .labelColor
        tv.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        // Required for the text view to expand vertically inside the scroll view
        // and to receive mouse events. Without these it stays zero-sized.
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 4, height: 4)
        tv.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = tv

        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            // Clamp the saved selection to the new string length so restoring
            // it never throws a range exception after an external text change.
            let len = (text as NSString).length
            let clamped = NSRange(location: min(sel.location, len),
                                  length: min(sel.length, max(0, len - sel.location)))
            tv.setSelectedRange(clamped)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ASScriptEditor
        init(_ p: ASScriptEditor) { parent = p }
        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

// MARK: - Syntax highlighting storage

private final class ASHighlightingStorage: NSTextStorage {
    private let backing = NSMutableAttributedString()

    override var string: String { backing.string }

    override func attributes(at location: Int,
                             effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        backing.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        beginEditing()
        backing.replaceCharacters(in: range, with: str)
        edited(.editedCharacters, range: range, changeInLength: (str as NSString).length - range.length)
        endEditing()
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        beginEditing()
        backing.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
        endEditing()
    }

    override func processEditing() {
        highlight()
        super.processEditing()
    }

    private static let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize,
                                                          weight: .regular)

    private static let keywordPattern: String = {
        let words = ["tell","end","set","to","if","then","else","return","try","on","error",
                     "application","open","POSIX","file","repeat","exit","with","without",
                     "of","in","by","as","and","or","not","is","are","property","my","its",
                     "get","considering","ignoring","timeout","seconds","every","activate",
                     "close","make","new","document","delete","export","name","true","false",
                     "result","front","whose","that","copy","count","slide","slides",
                     "selection","width","height","position"]
        return #"\b("# + words.joined(separator: "|") + #")\b"#
    }()

    private static let keywordRegex  = try? NSRegularExpression(pattern: keywordPattern)
    private static let stringRegex   = try? NSRegularExpression(pattern: #""[^"\n]*""#)
    private static let commentRegex  = try? NSRegularExpression(pattern: #"--[^\n]*"#)

    private func highlight() {
        let str = backing.string
        guard !str.isEmpty else { return }
        let full = NSRange(str.startIndex..., in: str)

        // 1. Reset: base attributes on the whole string.
        backing.setAttributes([.foregroundColor: NSColor.labelColor,
                                .font: ASHighlightingStorage.font], range: full)

        // 2. Keywords — applied first so strings and comments can override them.
        ASHighlightingStorage.keywordRegex?.enumerateMatches(in: str, range: full) { m, _, _ in
            if let r = m?.range { backing.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: r) }
        }
        // 3. String literals.
        ASHighlightingStorage.stringRegex?.enumerateMatches(in: str, range: full) { m, _, _ in
            if let r = m?.range { backing.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: r) }
        }
        // 4. Comments — highest priority, applied last.
        ASHighlightingStorage.commentRegex?.enumerateMatches(in: str, range: full) { m, _, _ in
            if let r = m?.range { backing.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: r) }
        }
    }
}

#Preview {
    SettingsView(appState: AppState())
}
