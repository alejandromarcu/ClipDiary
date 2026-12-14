import Foundation
import AppKit

/// Which build is running — **ClipDiary** (Release, `production`) or
/// **ClipDiary Dev** (Debug, `development`) — and the few values the Swift
/// code derives from that. The one place environment-specific behaviour lives.
///
/// The environment itself is chosen by the build configuration, never at run
/// time: the `CLIPDIARY_ENVIRONMENT` build setting is written into the
/// Info.plist as `ClipDiaryEnvironment`. The identity that keeps the two apps
/// apart — bundle id (`amarcu.ClipDiary` / `amarcu.ClipDiary.debug`), app name,
/// icon, Sparkle feed URL — is likewise per-configuration build settings, so it
/// needs no code. Because the app is sandboxed, the distinct bundle id alone
/// gives each build its own container (`~/Library/Containers/<bundle id>/`):
/// UserDefaults (last project, recents, view prefs), caches, temp files, saved
/// window state, Sparkle's state and the security-scoped bookmarks are never
/// shared.
///
/// What a bundle id can't separate is the **project folders** themselves —
/// they live wherever the user picks, and either app could open the same one.
/// So ClipDiary Dev keeps its projects under `~/Movies/ClipDiary-Dev/` and asks
/// before creating, opening or copying into a project anywhere else
/// (`needsConfirmation(toUse:)`); production behaves exactly as before.
struct AppEnvironment: Equatable {
    enum Kind: String {
        case production
        case development
    }

    let kind: Kind

    /// The running build's environment, read once from the Info.plist.
    static let current = AppEnvironment(infoDictionary: Bundle.main.infoDictionary ?? [:])

    init(kind: Kind) { self.kind = kind }

    /// Reads `ClipDiaryEnvironment`. A missing or unknown value fails safe to
    /// `development`: no auto-updates, and projects outside the Dev folder are
    /// confirmed before use — so a misconfigured build can't silently act like
    /// production.
    init(infoDictionary: [String: Any]) {
        let raw = infoDictionary["ClipDiaryEnvironment"] as? String ?? ""
        self.kind = Kind(rawValue: raw) ?? .development
    }

    var isDevelopment: Bool { kind == .development }

    /// The user-visible app name (matches the build's `PRODUCT_NAME`).
    var appName: String {
        switch kind {
        case .production: return "ClipDiary"
        case .development: return "ClipDiary Dev"
        }
    }

    /// Whether Sparkle runs: only the published build checks for and installs
    /// updates. ClipDiary Dev never starts an updater, shows no "Check for
    /// Updates…" item, and its Info.plist carries no feed URL either.
    var updatesEnabled: Bool { kind == .production }

    /// Window title for the main window: the open project's name, marked in
    /// ClipDiary Dev so its windows can't be mistaken for the real app's.
    func windowTitle(projectName: String?) -> String {
        guard let projectName else { return appName }
        return isDevelopment ? "\(projectName) — Dev" : projectName
    }

    // MARK: - Project folders

    /// Folder (under `~/Movies/`) that holds this build's projects by
    /// convention: `ClipDiary` for production, `ClipDiary-Dev` for development.
    var projectsFolderName: String {
        switch kind {
        case .production: return "ClipDiary"
        case .development: return "ClipDiary-Dev"
        }
    }

    func projectsDirectory(home: URL = AppEnvironment.userHomeDirectory) -> URL {
        home.appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent(projectsFolderName, isDirectory: true)
    }

    /// Where the New/Open Project panels start. Only ClipDiary Dev steers them
    /// (to its own folder); production keeps the panels' remembered location,
    /// exactly as before.
    var suggestedProjectsDirectory: URL? {
        isDevelopment ? projectsDirectory() : nil
    }

    /// Whether using the project at `url` (creating, opening, or copying a clip
    /// into it) needs an explicit OK first: true only in ClipDiary Dev, for a
    /// folder outside its projects directory — i.e. one that may be a real
    /// production project.
    func needsConfirmation(toUse url: URL, home: URL = AppEnvironment.userHomeDirectory) -> Bool {
        guard isDevelopment else { return false }
        return !Self.url(url, isInside: projectsDirectory(home: home))
    }

    /// Component-wise containment (so `ClipDiary-Dev2` isn't "inside"
    /// `ClipDiary-Dev`), after resolving `..` and symlinks. A folder counts as
    /// inside itself.
    static func url(_ url: URL, isInside directory: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let dir = directory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return path.count >= dir.count && Array(path.prefix(dir.count)) == dir
    }

    /// The user's real home folder. Inside the sandbox `NSHomeDirectory()` is
    /// the app's container, so ask the user database instead.
    static var userHomeDirectory: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// A path for display, with the home folder shortened to `~`.
    static func displayPath(_ url: URL, home: URL = AppEnvironment.userHomeDirectory) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        return path.hasPrefix(homePath + "/") ? "~" + path.dropFirst(homePath.count) : path
    }

    /// True while the app is the host of a unit-test run. The store then opens
    /// no project at launch, so tests start from a clean slate and never touch
    /// a real library.
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    // MARK: - Confirmation (ClipDiary Dev only)

    /// Asks before ClipDiary Dev uses a project outside its own folder;
    /// returns whether to go ahead. Always true in production. Never prompts
    /// under tests (declines instead). `verb` is the action, e.g. "Open".
    @MainActor
    func confirmUse(ofProjectAt url: URL, verb: String) -> Bool {
        guard needsConfirmation(toUse: url) else { return true }
        guard !Self.isRunningTests else { return false }
        let devFolder = Self.displayPath(projectsDirectory())
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(verb) “\(url.lastPathComponent)” in \(appName)?"
        alert.informativeText = """
            This project is outside \(devFolder), so it may be one of your real \
            ClipDiary projects. \(appName) is a development build — anything it \
            changes is written straight into the project.

            To experiment safely, copy the project into \(devFolder) and open \
            the copy instead.
            """
        alert.addButton(withTitle: "Cancel")              // default (Return)
        alert.addButton(withTitle: "\(verb) Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
