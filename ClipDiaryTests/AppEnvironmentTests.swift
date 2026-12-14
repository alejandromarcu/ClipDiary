import XCTest
@testable import ClipDiary

/// Guards the Debug/Release separation (see "Development vs. production
/// builds" in CLAUDE.md). The suite runs hosted in the Debug build, so the
/// `Bundle.main` checks assert what **ClipDiary Dev** actually ships with; the
/// value-level checks cover the production rules too. The Release build's
/// Info.plist is checked by `Tools/check_environments.sh` (and by the release
/// workflow before anything is signed).
@MainActor
final class AppEnvironmentTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    private let dev = AppEnvironment(kind: .development)
    private let prod = AppEnvironment(kind: .production)

    // MARK: - The running (Debug) build's identity

    func testDebugBuildIsTheDevelopmentEnvironment() {
        XCTAssertEqual(AppEnvironment.current.kind, .development)
        XCTAssertEqual(Bundle.main.bundleIdentifier, "amarcu.ClipDiary.debug")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
                       "ClipDiary Dev")
        XCTAssertEqual(AppEnvironment.current.appName, "ClipDiary Dev")
    }

    func testDebugBuildHasNoUpdateFeed() {
        XCTAssertFalse(AppEnvironment.current.updatesEnabled)
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        XCTAssertTrue(feed?.isEmpty ?? true, "ClipDiary Dev must not point at the production appcast")
    }

    /// The sandbox keys every per-app store off the bundle id, so these all
    /// live in ClipDiary Dev's own container, never production's.
    func testMutableStateLivesInTheDevContainer() {
        let container = "/Library/Containers/amarcu.ClipDiary.debug/"
        XCTAssertTrue(NSHomeDirectory().contains(container), NSHomeDirectory())
        XCTAssertTrue(FileManager.default.temporaryDirectory.path.contains(container)
                      || FileManager.default.temporaryDirectory.path.hasPrefix("/var/folders"),
                      FileManager.default.temporaryDirectory.path)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        XCTAssertTrue(caches.path.contains(container), caches.path)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        XCTAssertTrue(support.path.contains(container), support.path)
        XCTAssertFalse(NSHomeDirectory().contains("/Containers/amarcu.ClipDiary/"))
    }

    /// A test run must never open (and so never write to) a real library.
    func testStoreOpensNoProjectUnderTests() {
        XCTAssertTrue(AppEnvironment.isRunningTests)
        XCTAssertFalse(LibraryStore().hasProject)
    }

    // MARK: - Environment rules

    func testInfoPlistValueSelectsTheEnvironment() {
        XCTAssertEqual(AppEnvironment(infoDictionary: ["ClipDiaryEnvironment": "production"]).kind, .production)
        XCTAssertEqual(AppEnvironment(infoDictionary: ["ClipDiaryEnvironment": "development"]).kind, .development)
    }

    /// A build with a missing or garbled key must not behave like production.
    func testMissingOrUnknownEnvironmentFailsSafeToDevelopment() {
        XCTAssertEqual(AppEnvironment(infoDictionary: [:]).kind, .development)
        XCTAssertEqual(AppEnvironment(infoDictionary: ["ClipDiaryEnvironment": ""]).kind, .development)
        XCTAssertEqual(AppEnvironment(infoDictionary: ["ClipDiaryEnvironment": "Production"]).kind, .development)
    }

    func testOnlyProductionUpdates() {
        XCTAssertTrue(prod.updatesEnabled)
        XCTAssertFalse(dev.updatesEnabled)
    }

    func testNamesAndFolders() {
        XCTAssertEqual(prod.appName, "ClipDiary")
        XCTAssertEqual(dev.appName, "ClipDiary Dev")
        XCTAssertEqual(prod.projectsDirectory(home: home).path, "/Users/someone/Movies/ClipDiary")
        XCTAssertEqual(dev.projectsDirectory(home: home).path, "/Users/someone/Movies/ClipDiary-Dev")
        XCTAssertNil(prod.suggestedProjectsDirectory, "production keeps the panels' own remembered location")
        XCTAssertNotNil(dev.suggestedProjectsDirectory)
    }

    func testWindowTitleMarksDev() {
        XCTAssertEqual(prod.windowTitle(projectName: "Amelie"), "Amelie")
        XCTAssertEqual(dev.windowTitle(projectName: "Amelie"), "Amelie — Dev")
        XCTAssertEqual(prod.windowTitle(projectName: nil), "ClipDiary")
        XCTAssertEqual(dev.windowTitle(projectName: nil), "ClipDiary Dev")
    }

    // MARK: - Project-location guard

    func testDevUsesProjectsInsideItsFolderWithoutAsking() {
        XCTAssertFalse(dev.needsConfirmation(toUse: url("Movies/ClipDiary-Dev/Test project"), home: home))
        XCTAssertFalse(dev.needsConfirmation(toUse: url("Movies/ClipDiary-Dev/a/b/c"), home: home))
        XCTAssertFalse(dev.needsConfirmation(toUse: url("Movies/ClipDiary-Dev"), home: home))
    }

    func testDevAsksBeforeTouchingAnythingElse() {
        // The production projects folder, and other places real projects live.
        XCTAssertTrue(dev.needsConfirmation(toUse: url("Movies/ClipDiary/Amelie"), home: home))
        XCTAssertTrue(dev.needsConfirmation(toUse: url("MyClips/Amelie's life"), home: home))
        XCTAssertTrue(dev.needsConfirmation(toUse: URL(fileURLWithPath: "/Volumes/Backup/Amelie"), home: home))
        // Look-alike prefixes and path tricks don't count as inside.
        XCTAssertTrue(dev.needsConfirmation(toUse: url("Movies/ClipDiary-Dev2/x"), home: home))
        XCTAssertTrue(dev.needsConfirmation(toUse: url("Movies/ClipDiary-Dev/../ClipDiary/Amelie"), home: home))
    }

    func testProductionNeverAsks() {
        XCTAssertFalse(prod.needsConfirmation(toUse: url("MyClips/Amelie's life"), home: home))
        XCTAssertFalse(prod.needsConfirmation(toUse: url("Movies/ClipDiary-Dev/x"), home: home))
    }

    /// Under tests the guard declines instead of showing a modal alert.
    func testConfirmationDeclinesUnderTests() {
        XCTAssertFalse(dev.confirmUse(ofProjectAt: url("MyClips/Amelie"), verb: "Open"))
        XCTAssertTrue(prod.confirmUse(ofProjectAt: url("MyClips/Amelie"), verb: "Open"))
    }

    /// Opening a project outside the Dev folder in a Debug build is refused
    /// before anything is read or written.
    func testDebugStoreRefusesProjectOutsideDevFolder() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipDiaryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let clipsJSON = outside.appendingPathComponent("clips.json")
        try Data("[]".utf8).write(to: clipsJSON)
        let before = try FileManager.default.contentsOfDirectory(atPath: outside.path).sorted()

        let store = LibraryStore()
        store.openProject(at: outside)
        store.createProject(at: outside.appendingPathComponent("New"))

        XCTAssertFalse(store.hasProject)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path).sorted(), before,
                       "nothing may be created inside a project the Dev build wasn't allowed to use")
    }

    func testDisplayPathShortensHome() {
        XCTAssertEqual(AppEnvironment.displayPath(url("Movies/ClipDiary-Dev"), home: home),
                       "~/Movies/ClipDiary-Dev")
        XCTAssertEqual(AppEnvironment.displayPath(URL(fileURLWithPath: "/Volumes/X"), home: home),
                       "/Volumes/X")
    }

    private func url(_ relative: String) -> URL {
        home.appendingPathComponent(relative)
    }
}
