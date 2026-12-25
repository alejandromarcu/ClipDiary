import SwiftUI
import Combine
import Sparkle
import AppKit

@main
struct ClipDiaryApp: App {
    @StateObject private var store = LibraryStore()

    // Sparkle auto-updater, production builds only (AppEnvironment): starting
    // it on launch enables the scheduled daily checks (on by default, see
    // SUEnableAutomaticChecks in Info.plist); the menu items below trigger a
    // manual one and turn the scheduled ones on or off. ClipDiary Dev never creates one, so it never
    // checks for, downloads or installs an update.
    private let updaterController: SPUStandardUpdaterController? =
        AppEnvironment.current.updatesEnabled
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil,
                                           userDriverDelegate: nil)
            : nil

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutButton()
                if let updaterController {
                    CheckForUpdatesButton(updater: updaterController.updater)
                    AutomaticUpdateChecksToggle(updater: updaterController.updater)
                }
                if Telemetry.shared.isAvailable { ShareUsageDataToggle() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { presentNewProjectPanel(store: store) }
                    .keyboardShortcut("n")
                Button("Open Project…") { presentOpenProjectPanel(store: store) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Menu("Open Recent") {
                    let recents = store.recentProjects
                    ForEach(recents) { recent in
                        Button(recent.name) { store.openFromBookmark(recent.bookmark) }
                    }
                    if !recents.isEmpty {
                        Divider()
                        Button("Clear Menu") { store.clearRecentProjects() }
                    }
                }
                .disabled(store.recentProjects.isEmpty)
            }
            // Replace the dead default "ClipDiary Help" (there's no help book)
            // with the keyboard-shortcuts cheat sheet — the standard macOS home
            // for "how do I learn the shortcuts".
            CommandGroup(replacing: .help) {
                ShortcutsHelpButton()
            }
        }

        // Month preview opens in its own (resizable) window — sheets on
        // macOS can't be resized by the user.
        WindowGroup("Preview", for: PreviewRequest.self) { $request in
            if let request {
                PreviewWindow(range: request.range,
                              includeBookends: request.includeBookends)
                    .environmentObject(store)
            }
        }

        // Interacting with a calendar day opens the day window: flip through the
        // source folders' photos/videos to add clips, and edit the day's
        // already-picked clips — both in one place.
        WindowGroup("Day", for: ReviewRequest.self) { $request in
            if let request {
                ReviewWindow(startDay: request.day, startUndated: request.startUndated,
                             focusSources: request.focusSources,
                             startClipID: request.startClipID)
                    .environmentObject(store)
            }
        }

        // The background-audio timeline ("Soundtrack"): the project's clips on a
        // time axis with a draggable audio lane beneath. Opened from the calendar
        // toolbar, seeded with the day to scroll to.
        WindowGroup("Soundtrack", for: SoundtrackRequest.self) { $request in
            if let request {
                SoundtrackView(anchorDate: request.anchorDate,
                               selectTrackID: request.selectTrackID)
                    .environmentObject(store)
            }
        }

        // The Cards gallery + editor in its own resizable window (opened with
        // openWindow(id: "cards") from the calendar toolbar).
        WindowGroup("Cards", id: "cards") {
            CardsManagerView()
                .environmentObject(store)
        }

        // The keyboard-shortcuts cheat sheet, a single shared window opened from
        // the Help menu or ⌘/.
        Window("Keyboard Shortcuts", id: "shortcuts") {
            ShortcutsView()
        }
        .windowResizability(.contentMinSize)
    }
}

/// App-menu "About ClipDiary…" ("About ClipDiary Dev" in Debug), replacing the standard one so the redundant
/// build-number parenthetical (identical to the marketing version) is hidden
/// and a contact line is shown as credits.
private struct AboutButton: View {
    var body: some View {
        Button("About \(AppEnvironment.current.appName)") {
            NSApplication.shared.orderFrontStandardAboutPanel(options: [
                .credits: NSAttributedString(
                    string: "contact@clipdiary.app",
                    attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]),
                .version: "",
            ])
        }
    }
}

/// App-menu "Check for Updates…" backed by Sparkle. Disabled while a check is
/// already in progress, tracked via Sparkle's `canCheckForUpdates` KVO.
private struct CheckForUpdatesButton: View {
    let updater: SPUUpdater
    @State private var canCheck = true

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!canCheck)
            .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}

/// App-menu "Automatically Check for Updates" checkmark. Sparkle stores the
/// choice itself; the updater is only written when the user flips it, because
/// a stored value overrides the Info.plist default for good.
private struct AutomaticUpdateChecksToggle: View {
    let updater: SPUUpdater
    @State private var isOn: Bool

    init(updater: SPUUpdater) {
        self.updater = updater
        _isOn = State(initialValue: updater.automaticallyChecksForUpdates)
    }

    var body: some View {
        Toggle("Automatically Check for Updates", isOn: Binding(
            get: { isOn },
            set: { updater.automaticallyChecksForUpdates = $0 }))
            .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { isOn = $0 }
    }
}

/// App-menu "Share Anonymous Usage Data" checkmark (see `Telemetry`).
private struct ShareUsageDataToggle: View {
    @ObservedObject private var telemetry = Telemetry.shared

    var body: some View {
        Toggle("Share Anonymous Usage Data", isOn: Binding(
            get: { telemetry.consent == true },
            set: { telemetry.setConsent($0) }))
    }
}

/// Help-menu item that opens the keyboard-shortcuts window. A small view so it
/// can reach `openWindow` from the environment inside the commands builder.
private struct ShortcutsHelpButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("\(AppEnvironment.current.appName) Keyboard Shortcuts") { openWindow(id: "shortcuts") }
            .keyboardShortcut("/", modifiers: .command)
    }
}
