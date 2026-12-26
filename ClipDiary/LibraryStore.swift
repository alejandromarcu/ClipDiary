import Foundation
import AVFoundation
import AppKit
import Combine
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Owns the clip library for the **currently open project**: a user-chosen
/// directory holding `clips.json` (metadata) + a `Clips/` subfolder of copied
/// media files. The last-used project reopens across launches via a
/// security-scoped bookmark (the sandbox only grants persistent folder access
/// that way). With no project open the app shows its welcome screen.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var clips: [Clip] = [] {
        didSet {
            clipsByDayCache = nil; timelineLayoutCache = nil; timelineGridCache = nil; clipByIDCache = nil
            contentRevision &+= 1
        }
    }
    /// Bumped whenever `clips` or `sourceItems` change, so views can cache
    /// what they derive from them (the Timeline's month sections) and
    /// recompute only when this moves.
    private(set) var contentRevision = 0
    @Published var lastError: String?

    /// The open project's root directory, or nil when none is open.
    /// `clipsDir`/`metadataURL` are valid exactly when this is non-nil, so the
    /// file-accessing methods below are only reached with a project open.
    @Published private(set) var currentProjectURL: URL?

    /// The project's source folders (review-window inventory) and the media
    /// found inside them, sorted by capture time.
    @Published private(set) var sourceFolders: [SourceFolder] = []
    @Published private(set) var sourceItems: [SourceItem] = [] {
        didSet { sourceItemsByDayCache = nil; contentRevision &+= 1 }
    }
    @Published private(set) var isScanningSources = false

    /// The open project's render preferences (orientation, ending fade).
    /// Mutated only through `updateSettings`, which also persists.
    @Published private(set) var settings = ProjectSettings()

    /// The project's designed title cards (gallery), sorted by name. Each lives
    /// in its own folder under `Cards/` — see `Cards.swift`.
    @Published private(set) var cards: [CardDocument] = []

    private var clipsDir: URL!
    /// Subfolder of copied audio-track files (`Audio/`), parallel to `Clips/`.
    private var audioDir: URL!
    /// Subfolder of cached thumbnail JPEGs (`Thumbnails/`), parallel to
    /// `Clips/`. A disposable disk cache (not needed for backup/reconstruction):
    /// mirrors `thumbnailCache` so thumbnails survive across launches instead of
    /// re-decoding every video frame from scratch each time the app opens.
    private var thumbnailsDir: URL!
    private var metadataURL: URL!
    private var sourcesURL: URL!
    private var settingsURL: URL!
    private var cardsDir: URL!
    /// The security-scoped URL we currently hold access to (released before we
    /// switch to another project). nil for open/save-panel URLs, which the
    /// sandbox keeps accessible for the whole process without start/stop.
    private var accessingScopedURL: URL?
    /// Source folders we hold security-scoped access to (resolved from the
    /// project's stored bookmarks; released on project switch).
    private var accessingSourceURLs: [URL] = []
    private var scanTask: Task<Void, Never>?
    private let thumbnailCache = NSCache<NSUUID, NSImage>()
    /// Thumbnails for not-yet-picked source items (keyed by file path), shown in
    /// the day window's source rail. Separate from `thumbnailCache` because
    /// source items are keyed by path, not by a clip's UUID.
    private let sourceThumbnailCache = NSCache<NSString, NSImage>()
    /// Decoded card images, keyed by asset file + decode size
    /// (`cardAssetImage`). Bounded, since a tightly cropped photo is decoded
    /// at up to ~100 MB.
    private let cardAssetCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()
    /// Clips and source items grouped by calendar day (`startOfDay` key), built
    /// lazily and dropped whenever `clips`/`sourceItems` change. The calendar
    /// draws ~40 day cells, each querying its day's clips and availability
    /// several times per render; a full O(count) scan per query (with costly
    /// `Calendar.isDate(inSameDayAs:)` comparisons) made month navigation crawl
    /// once a library held thousands of clips.
    private var clipsByDayCache: [Date: [Clip]]?
    private var sourceItemsByDayCache: [Date: [SourceItem]]?
    /// Memoized timeline geometry (per-clip seconds) and the day/month grid over
    /// it — pure functions of `clips`, dropped whenever `clips` changes. The
    /// Soundtrack view recomputes these on every scroll frame; without the cache
    /// the repeated O(n log n) sort + per-clip `Calendar` work made a large
    /// project's timeline crawl.
    private var timelineLayoutCache: TimelineLayout?
    private var timelineGridCache: TimelineGrid?
    /// O(1) clip lookup by id, dropped whenever `clips` changes — hot paths
    /// (the editors' 30 Hz playback tick, per-row table lookups) would
    /// otherwise scan the whole array each time.
    private var clipByIDCache: [UUID: Clip]?
    /// Decoded audio waveforms + durations keyed by "fileName|buckets". The
    /// files in `Audio/` are immutable copies, so entries never go stale —
    /// they're dropped only when the file itself is pruned. A bucketed
    /// waveform is a few KB, so a plain dictionary is fine.
    private var audioWaveformCache: [String: (samples: [Float], duration: Double)] = [:]

    var currentProjectName: String? { currentProjectURL?.lastPathComponent }
    var hasProject: Bool { currentProjectURL != nil }

    /// What the opt-in usage statistics may say about the open project.
    var telemetrySummary: Telemetry.ProjectSummary? {
        guard hasProject else { return nil }
        return .init(clips: clips.count, sourceFolders: sourceFolders.count,
                     usesMusic: clips.contains { $0.audio != nil },
                     usesCards: !cards.isEmpty,
                     usesCaptions: clips.contains { !$0.caption.isEmpty },
                     usesCrop: clips.contains { $0.crop != nil })
    }

    init() {
        // A unit-test host starts with no project open (see AppEnvironment).
        if !AppEnvironment.isRunningTests { restoreLastProject() }
    }

    /// For tests: a store over media already in `url`'s project folders. It
    /// has no `clips.json`, so nothing is saved, and it isn't remembered as the
    /// last project.
    init(unsavedProjectAt url: URL, clips: [Clip]) {
        currentProjectURL = url
        clipsDir = url.appendingPathComponent("Clips", isDirectory: true)
        audioDir = url.appendingPathComponent("Audio", isDirectory: true)
        cardsDir = url.appendingPathComponent("Cards", isDirectory: true)
        thumbnailsDir = url.appendingPathComponent("Thumbnails", isDirectory: true)
        self.clips = clips
    }

    func fileURL(for clip: Clip) -> URL {
        clipsDir.appendingPathComponent(clip.fileName)
    }

    /// Location of an audio track's copied file in the project's `Audio/` folder.
    func audioURL(for track: AudioTrack) -> URL {
        audioDir.appendingPathComponent(track.fileName)
    }

    /// O(1) lookup of a clip by id (index rebuilt lazily after `clips` changes).
    func clip(withID id: UUID) -> Clip? {
        if clipByIDCache == nil {
            clipByIDCache = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
        }
        return clipByIDCache?[id]
    }

    // MARK: - Persistence

    /// Reads and decodes a project's clip list. Throws when the file can't
    /// be read or decoded — opening such a project as empty would overwrite
    /// the real data with `[]` on the next save.
    private static func loadClips(from url: URL) throws -> [Clip] {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Clip].self, from: data)
    }

    private func save() {
        guard let metadataURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(clips)
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            lastError = "Could not save library: \(error.localizedDescription)"
        }
    }

    /// Reads a project's `settings.json`, falling back to defaults when it's
    /// missing or unreadable (older projects never wrote one).
    private static func loadSettings(from url: URL) -> ProjectSettings {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ProjectSettings.self, from: data)
        else { return ProjectSettings() }
        return decoded
    }

    private func saveSettings() {
        guard let settingsURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(settings)
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            lastError = "Could not save project settings: \(error.localizedDescription)"
        }
    }

    /// Mutates the open project's settings and persists the result. The only
    /// supported way to change `settings` (which is otherwise read-only).
    func updateSettings(_ mutate: (inout ProjectSettings) -> Void) {
        mutate(&settings)
        saveSettings()
    }

    // MARK: - Projects

    /// Creates a new project directory at `url` (its `Clips/` subfolder + an
    /// empty `clips.json`), then opens it. `url` comes from a save panel, so
    /// the sandbox grants access for this launch.
    func createProject(at url: URL) {
        guard AppEnvironment.current.confirmUse(ofProjectAt: url, verb: "Create") else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent("Clips", isDirectory: true),
                withIntermediateDirectories: true
            )
            let metaURL = url.appendingPathComponent("clips.json")
            if !FileManager.default.fileExists(atPath: metaURL.path) {
                try Data("[]".utf8).write(to: metaURL, options: .atomic)
            }
        } catch {
            lastError = "Could not create project: \(error.localizedDescription)"
            return
        }
        openProject(at: url)
        if currentProjectURL == url { Telemetry.shared.record(.projectCreated) }
    }

    /// Opens an existing project directory (e.g. picked in the open panel).
    func openProject(at url: URL) {
        guard AppEnvironment.current.confirmUse(ofProjectAt: url, verb: "Open") else { return }
        activateProject(at: url, takeScope: false)
    }

    /// Restores the last-used project from its saved bookmark, if any.
    /// Pruning of dead bookmarks happens inside `openFromBookmark`.
    ///
    /// Runs from `init`, while SwiftUI is still building the app's scenes, so
    /// it must not put up UI: an alert there makes AppKit lay out a window
    /// mid-update, which aborts the app. A project ClipDiary Dev has to ask
    /// about therefore waits for the first turn of the run loop, once launch
    /// is done; anything else (always, in production) opens right away, with
    /// no flash of the welcome screen.
    func restoreLastProject() {
        guard let data = UserDefaults.standard.data(forKey: Keys.lastBookmark) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                              relativeTo: nil, bookmarkDataIsStale: &stale),
           AppEnvironment.current.needsConfirmation(toUse: url) {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { _ = self?.openFromBookmark(data) }
            }
        } else {
            openFromBookmark(data)
        }
    }

    /// Resolves a stored bookmark, takes security-scoped access, and opens the
    /// project. Returns false if it can't be opened; the bookmark is pruned
    /// when the folder is gone or no longer a project, but kept when only its
    /// clip list won't decode (the user can fix the file and retry).
    @discardableResult
    func openFromBookmark(_ data: Data) -> Bool {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data,
                                 options: .withSecurityScope,
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale)
        else {
            forgetBookmark(data)
            return false
        }
        // ClipDiary Dev re-confirms a project outside its own folder every
        // time (launch restore included); declining keeps the bookmark.
        guard AppEnvironment.current.confirmUse(ofProjectAt: url, verb: "Open") else { return false }
        guard url.startAccessingSecurityScopedResource() else {
            forgetBookmark(data)
            return false
        }
        switch activateProject(at: url, takeScope: true) {
        case .opened:
            return true
        case .notAProject:
            forgetBookmark(data)
            return false
        case .unreadableLibrary:
            return false
        }
    }

    private enum ActivationResult { case opened, notAProject, unreadableLibrary }

    /// Switches to `url`: loads its clips, releases the previous scope,
    /// optionally keeps security-scoped access, and records it as last-used +
    /// most-recent. Fails without switching (the current project stays open)
    /// if `url` isn't a project or its clip list won't decode — opening a
    /// project whose clips.json exists but can't be read would silently
    /// overwrite the real data with an empty library on the next save.
    @discardableResult
    private func activateProject(at url: URL, takeScope: Bool) -> ActivationResult {
        let metaURL = url.appendingPathComponent("clips.json")
        guard FileManager.default.fileExists(atPath: metaURL.path) else {
            if takeScope { url.stopAccessingSecurityScopedResource() }
            lastError = "“\(url.lastPathComponent)” isn’t a ClipDiary project (no clips.json). Use New Project to create one."
            return .notAProject
        }
        let loadedClips: [Clip]
        do {
            loadedClips = try Self.loadClips(from: metaURL)
        } catch {
            if takeScope { url.stopAccessingSecurityScopedResource() }
            lastError = "Could not read the clip list of “\(url.lastPathComponent)”: \(error.localizedDescription)\n\nThe project was not opened and its clips.json is untouched — restore or fix the file and try again."
            return .unreadableLibrary
        }
        releaseCurrentScope()
        accessingScopedURL = takeScope ? url : nil

        currentProjectURL = url
        clipsDir = url.appendingPathComponent("Clips", isDirectory: true)
        audioDir = url.appendingPathComponent("Audio", isDirectory: true)
        metadataURL = metaURL
        sourcesURL = url.appendingPathComponent("sources.json")
        settingsURL = url.appendingPathComponent("settings.json")
        cardsDir = url.appendingPathComponent("Cards", isDirectory: true)
        thumbnailsDir = url.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: clipsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbnailsDir, withIntermediateDirectories: true)
        thumbnailCache.removeAllObjects()
        sourceThumbnailCache.removeAllObjects()
        audioWaveformCache.removeAll()
        clips = loadedClips
        settings = Self.loadSettings(from: settingsURL)
        cards = Self.loadCards(from: cardsDir)
        loadSources()
        rememberProject(url)
        return .opened
    }

    private func releaseCurrentScope() {
        accessingScopedURL?.stopAccessingSecurityScopedResource()
        accessingScopedURL = nil
        scanTask?.cancel()
        accessingSourceURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        accessingSourceURLs = []
        sourceFolders = []
        sourceItems = []
        isScanningSources = false
        cards = []
    }

    // MARK: - Recent projects (security-scoped bookmarks)

    private enum Keys {
        static let lastBookmark = "lastProjectBookmark"
        static let recentBookmarks = "recentProjectBookmarks"
        /// Projects recently copied/posted to (the "Copy to Project" quick menu).
        static let recentCopyTargets = "recentCopyTargetBookmarks"
    }
    private static let maxRecents = 10

    /// Recently opened projects, newest first, for the Open Recent menu.
    /// Resolving for display doesn't take access — only opening one does.
    var recentProjects: [RecentProject] {
        storedRecentBookmarks().compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data,
                                     options: .withSecurityScope,
                                     relativeTo: nil,
                                     bookmarkDataIsStale: &stale)
            else { return nil }
            return RecentProject(url: url, bookmark: data)
        }
    }

    func clearRecentProjects() {
        UserDefaults.standard.removeObject(forKey: Keys.recentBookmarks)
        objectWillChange.send()
    }

    private func makeBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope,
                              includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func storedRecentBookmarks() -> [Data] {
        UserDefaults.standard.array(forKey: Keys.recentBookmarks) as? [Data] ?? []
    }

    /// Persists `url` as the last-used project and bumps it to the front of the
    /// recents list (also refreshing its bookmark, e.g. when it went stale).
    private func rememberProject(_ url: URL) {
        guard let bookmark = makeBookmark(for: url) else { return }
        let defaults = UserDefaults.standard
        defaults.set(bookmark, forKey: Keys.lastBookmark)

        var recents = storedRecentBookmarks().filter { data in
            var stale = false
            let existing = try? URL(resolvingBookmarkData: data,
                                    options: .withSecurityScope,
                                    relativeTo: nil, bookmarkDataIsStale: &stale)
            return existing?.standardizedFileURL != url.standardizedFileURL
        }
        recents.insert(bookmark, at: 0)
        defaults.set(Array(recents.prefix(Self.maxRecents)), forKey: Keys.recentBookmarks)
    }

    private func forgetBookmark(_ data: Data) {
        let defaults = UserDefaults.standard
        if defaults.data(forKey: Keys.lastBookmark) == data {
            defaults.removeObject(forKey: Keys.lastBookmark)
        }
        defaults.set(storedRecentBookmarks().filter { $0 != data }, forKey: Keys.recentBookmarks)
    }

    // MARK: - Copy a clip to another project ("post to project")

    /// Projects recently copied to, newest first, for the "Copy to Project"
    /// quick menu. The open project itself is filtered out — you copy *into*
    /// another project, never the one you're working in. Resolving for display
    /// doesn't take access; only the copy itself does.
    var recentCopyTargets: [RecentProject] {
        storedCopyTargets().compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data,
                                     options: .withSecurityScope,
                                     relativeTo: nil,
                                     bookmarkDataIsStale: &stale)
            else { return nil }
            return RecentProject(url: url, bookmark: data)
        }
        .filter { $0.url.standardizedFileURL != currentProjectURL?.standardizedFileURL }
    }

    private func storedCopyTargets() -> [Data] {
        UserDefaults.standard.array(forKey: Keys.recentCopyTargets) as? [Data] ?? []
    }

    /// Bumps `url` to the front of the recent copy-target list (deduped, capped),
    /// so the next copy is one click away.
    private func rememberCopyTarget(_ url: URL) {
        guard let bookmark = makeBookmark(for: url) else { return }
        var recents = storedCopyTargets().filter { data in
            var stale = false
            let existing = try? URL(resolvingBookmarkData: data,
                                    options: .withSecurityScope,
                                    relativeTo: nil, bookmarkDataIsStale: &stale)
            return existing?.standardizedFileURL != url.standardizedFileURL
        }
        recents.insert(bookmark, at: 0)
        UserDefaults.standard.set(Array(recents.prefix(Self.maxRecents)),
                                  forKey: Keys.recentCopyTargets)
        // Refresh the menu so the just-used target appears at the top next time.
        objectWillChange.send()
    }

    /// Copies one picked clip from the open project into another ClipDiary
    /// project on disk ("post to project"): copies its media — or, for a card
    /// clip, the card's whole folder — into the target and appends a fresh clip
    /// entry to the target's `clips.json`. The target is always a *different*
    /// project (the app only keeps one open), so its in-memory store isn't
    /// involved: we edit its files directly and the clip shows up when it's next
    /// opened. The copy lands at the end of its day (new `createdAt`) so it can
    /// be reordered in the target. Re-posting the same media reuses the target's
    /// existing copy, matched by content hash, instead of duplicating the file.
    /// Returns whether it succeeded; on failure `lastError` explains why.
    @discardableResult
    func copyClip(_ clip: Clip, toProjectAt targetURL: URL) -> Bool {
        guard let clipsDir, let cardsDir else { return false }
        guard targetURL.standardizedFileURL != currentProjectURL?.standardizedFileURL else {
            lastError = "That’s the project you’re copying from — choose a different one."
            return false
        }
        guard AppEnvironment.current.confirmUse(ofProjectAt: targetURL, verb: "Copy into") else { return false }

        let didStart = targetURL.startAccessingSecurityScopedResource()
        defer { if didStart { targetURL.stopAccessingSecurityScopedResource() } }

        let targetMeta = targetURL.appendingPathComponent("clips.json")
        guard FileManager.default.fileExists(atPath: targetMeta.path) else {
            lastError = "“\(targetURL.lastPathComponent)” isn’t a ClipDiary project (no clips.json)."
            return false
        }
        var targetClips: [Clip]
        do {
            targetClips = try Self.loadClips(from: targetMeta)
        } catch {
            lastError = "Could not read the clip list of “\(targetURL.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }

        var copy = clip
        copy.id = UUID()
        copy.createdAt = Date()
        // The clip wasn't picked from the target's source folders, so its
        // original source path doesn't apply there.
        copy.sourcePath = nil

        if let cardID = clip.cardID {
            // A card clip has no media bytes — copy the card's folder so the
            // live reference still resolves in the target (skip it if the
            // target already has that card from an earlier copy).
            let srcCardDir = cardsDir.appendingPathComponent(cardID.uuidString, isDirectory: true)
            guard FileManager.default.fileExists(atPath: srcCardDir.path) else {
                lastError = "This card no longer exists, so it can’t be copied."
                return false
            }
            let dstCardDir = targetURL.appendingPathComponent("Cards", isDirectory: true)
                .appendingPathComponent(cardID.uuidString, isDirectory: true)
            if !FileManager.default.fileExists(atPath: dstCardDir.path) {
                do {
                    try FileManager.default.createDirectory(
                        at: dstCardDir.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: srcCardDir, to: dstCardDir)
                } catch {
                    lastError = "Could not copy the card into “\(targetURL.lastPathComponent)”: \(error.localizedDescription)"
                    return false
                }
            }
            // cardID and the empty fileName carry over unchanged.
        } else {
            let srcFile = clipsDir.appendingPathComponent(clip.fileName)
            guard FileManager.default.fileExists(atPath: srcFile.path) else {
                lastError = "The media file for this clip is missing, so it can’t be copied."
                return false
            }
            let hash = clip.sourceHash ?? Self.contentDigest(of: srcFile)?.hash
            if let hash, let existing = targetClips.first(where: { $0.sourceHash == hash }) {
                // Same bytes already in the target — reuse that copy.
                copy.fileName = existing.fileName
                copy.sourceHash = existing.sourceHash
                copy.sourceBytes = existing.sourceBytes
            } else {
                let targetClipsDir = targetURL.appendingPathComponent("Clips", isDirectory: true)
                try? FileManager.default.createDirectory(at: targetClipsDir, withIntermediateDirectories: true)
                let fallbackExt = clip.kind == .photo ? "jpg" : "mov"
                let ext = srcFile.pathExtension.isEmpty ? fallbackExt : srcFile.pathExtension
                let newName = UUID().uuidString + "." + ext
                let dstFile = targetClipsDir.appendingPathComponent(newName)
                guard let digest = Self.copyComputingDigest(from: srcFile, to: dstFile) else {
                    lastError = "Could not copy the clip’s media into “\(targetURL.lastPathComponent)”."
                    return false
                }
                copy.fileName = newName
                copy.sourceHash = digest.hash
                copy.sourceBytes = digest.bytes
            }
        }

        // Bring an attached audio track along: copy its file into the target's
        // Audio/ folder and cap it to just this copied clip (a span's
        // `endClipID` references source-project clip ids that don't exist here).
        if let track = copy.audio {
            let srcAudio = audioURL(for: track)
            let targetAudioDir = targetURL.appendingPathComponent("Audio", isDirectory: true)
            if FileManager.default.fileExists(atPath: srcAudio.path),
               let newAudioName = try? Self.copyAudioBytes(at: srcAudio, intoAudioDir: targetAudioDir) {
                copy.audio?.fileName = newAudioName
                copy.audio?.endClipID = copy.id
            } else {
                copy.audio = nil   // couldn't bring the audio — drop it, don't dangle
            }
        }

        targetClips.append(copy)
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(targetClips)
            try data.write(to: targetMeta, options: .atomic)
        } catch {
            lastError = "Could not update the clip list of “\(targetURL.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }
        rememberCopyTarget(targetURL)
        return true
    }

    // MARK: - Source folders

    /// Loads `sources.json`, takes security-scoped access to each folder, and
    /// kicks off a scan. Folders whose bookmarks no longer resolve are
    /// dropped from view but kept on disk (the folder may reappear).
    private func loadSources() {
        var folders: [SourceFolder] = []
        if let data = try? Data(contentsOf: sourcesURL),
           let records = try? JSONDecoder().decode([SourceFolderRecord].self, from: data) {
            for record in records {
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: record.bookmark,
                                         options: .withSecurityScope,
                                         relativeTo: nil,
                                         bookmarkDataIsStale: &stale)
                else { continue }
                if url.startAccessingSecurityScopedResource() {
                    accessingSourceURLs.append(url)
                } else {
                    lastError = "Could not regain access to source folder “\(url.lastPathComponent)” — its files won't appear in review. Try removing and re-adding it in Sources."
                }
                folders.append(SourceFolder(url: url, bookmark: record.bookmark))
            }
        }
        sourceFolders = folders
        rescanSources()
    }

    private func saveSources() {
        let records = sourceFolders.map {
            SourceFolderRecord(bookmark: $0.bookmark, path: $0.url.path)
        }
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: sourcesURL, options: .atomic)
        } catch {
            lastError = "Could not save source folders: \(error.localizedDescription)"
        }
    }

    /// Adds a folder picked in an open panel (already accessible this launch;
    /// the bookmark regains access on later launches).
    func addSourceFolder(_ url: URL) {
        guard hasProject else { return }
        guard !sourceFolders.contains(where: { $0.id == url.standardizedFileURL.path }) else { return }
        guard let bookmark = makeBookmark(for: url) else {
            lastError = "Could not bookmark “\(url.lastPathComponent)” for future launches."
            return
        }
        sourceFolders.append(SourceFolder(url: url, bookmark: bookmark))
        saveSources()
        rescanSources()
    }

    func removeSourceFolder(_ folder: SourceFolder) {
        sourceFolders.removeAll { $0.id == folder.id }
        if let idx = accessingSourceURLs.firstIndex(of: folder.url) {
            accessingSourceURLs[idx].stopAccessingSecurityScopedResource()
            accessingSourceURLs.remove(at: idx)
        }
        saveSources()
        rescanSources()
    }

    /// Re-indexes the source folders' media in the background. Cancels and
    /// replaces any scan already underway.
    func rescanSources() {
        scanTask?.cancel()
        let folders = sourceFolders.map(\.url)
        guard !folders.isEmpty else {
            sourceItems = []
            isScanningSources = false
            return
        }
        isScanningSources = true
        let projectURL = currentProjectURL
        scanTask = Task { [weak self] in
            let items = await SourceScanner.scan(folders: folders, excluding: projectURL)
            guard !Task.isCancelled else { return }
            self?.sourceItems = items
            self?.isScanningSources = false
        }
    }

    /// How many clips were picked from this source item ("Added ✓" badge) —
    /// counting both the still and, for a Live Photo, its motion clip.
    func usageCount(of item: SourceItem) -> Int {
        var paths: Set<String> = [item.url.canonicalSourcePath]
        if let motion = item.motionURL { paths.insert(motion.canonicalSourcePath) }
        return clips.filter { ($0.sourcePath).map(paths.contains) ?? false }.count
    }

    /// What's available to review for a day: how many source videos (and their
    /// combined length) and how many source photos fall on it. Drives the
    /// per-day footage hint in the calendar, independent of what's been picked.
    func availability(on day: Date) -> DayAvailability {
        let key = Calendar.current.startOfDay(for: day)
        return tally(sourceItemsByDay()[key] ?? [])
    }

    /// Same tally across a whole month, for the calendar header (one scan per
    /// header render, so a plain filter is fine — no month index needed).
    func availability(inMonthOf month: Date) -> DayAvailability {
        tally(sourceItems.filter { ($0.captureDate?.isSameMonth(as: month)) ?? false })
    }

    private func tally(_ items: [SourceItem]) -> DayAvailability {
        var result = DayAvailability()
        for item in items {
            switch item.kind {
            case .video:
                result.videoCount += 1
                result.videoDuration += item.duration ?? 0
            case .photo:
                result.photoCount += 1
            }
        }
        return result
    }

    /// Source items grouped by capture day (`startOfDay`), built lazily and
    /// cached until `sourceItems` changes. Undated items (no `captureDate`) are
    /// left out — they're reviewed in their own bucket, not placed on a day.
    private func sourceItemsByDay() -> [Date: [SourceItem]] {
        if let sourceItemsByDayCache { return sourceItemsByDayCache }
        let cal = Calendar.current
        var index: [Date: [SourceItem]] = [:]
        for item in sourceItems {
            guard let date = item.captureDate else { continue }
            index[cal.startOfDay(for: date), default: []].append(item)
        }
        sourceItemsByDayCache = index
        return index
    }

    /// Clips grouped by their calendar day (`startOfDay`), built lazily and
    /// cached until `clips` changes. Backs the per-day calendar/editor queries.
    private func clipsByDay() -> [Date: [Clip]] {
        if let clipsByDayCache { return clipsByDayCache }
        let cal = Calendar.current
        var index: [Date: [Clip]] = [:]
        for clip in clips {
            index[cal.startOfDay(for: clip.date), default: []].append(clip)
        }
        clipsByDayCache = index
        return index
    }

    // MARK: - Queries

    func clips(on day: Date) -> [Clip] {
        let key = Calendar.current.startOfDay(for: day)
        return (clipsByDay()[key] ?? [])
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Distinct days (startOfDay), oldest first, that have at least one clip —
    /// the Timeline view's row list. Built from the cached `clipsByDay()`
    /// grouping, so it only scans the (small) set of distinct days.
    func contentDays() -> [Date] {
        clipsByDay().keys.sorted()
    }

    /// Source items captured on a day, in capture order — the day window's
    /// "Available" rail. Undated items are excluded (they live in the review
    /// flow's undated bucket, not on any day).
    func sourceItems(on day: Date) -> [SourceItem] {
        let key = Calendar.current.startOfDay(for: day)
        return sourceItemsByDay()[key] ?? []
    }

    /// The nearest day before/after `day` that has either picked clips or source
    /// media — the day window's day-stepping. nil at the ends. Reuses the cached
    /// day groupings, so it only scans the (small) set of distinct days.
    func adjacentContentDay(from day: Date, forward: Bool) -> Date? {
        let key = Calendar.current.startOfDay(for: day)
        var days = Set(clipsByDay().keys)
        days.formUnion(sourceItemsByDay().keys)
        return forward ? days.filter { $0 > key }.min()
                       : days.filter { $0 < key }.max()
    }

    /// Whether the library has any clips — a cheap, short-circuiting test
    /// for enabling Create Video, instead of building a filtered array of the
    /// whole (possibly multi-thousand-clip) library just to check emptiness.
    func hasClips() -> Bool {
        !clips.isEmpty
    }

    func clips(inMonthOf month: Date) -> [Clip] {
        clips.filter { $0.date.isSameMonth(as: month) }
            .sorted {
                $0.date == $1.date ? $0.createdAt < $1.createdAt : $0.date < $1.date
            }
    }

    /// Clips whose day falls inside an arbitrary render range (month, year, all
    /// or custom), in the same date-then-createdAt order Preview and Export
    /// stitch them.
    func clips(in range: RenderRange) -> [Clip] {
        clips.filter { range.contains($0.date) }
            .sorted {
                $0.date == $1.date ? $0.createdAt < $1.createdAt : $0.date < $1.date
            }
    }

    // MARK: - Mutations

    /// Copies the file into the library and registers a clip for it.
    /// Videos and photos are both accepted; the clip's day defaults to the
    /// recording date when available.
    func importMedia(from sourceURL: URL) async {
        guard hasProject else { return }
        let didStart = sourceURL.startAccessingSecurityScopedResource()
        defer { if didStart { sourceURL.stopAccessingSecurityScopedResource() } }

        let isImage = UTType(filenameExtension: sourceURL.pathExtension.lowercased())?
            .conforms(to: .image) == true
        if isImage {
            importPhoto(from: sourceURL)
        } else {
            await importVideo(from: sourceURL)
        }
    }

    private func importVideo(from sourceURL: URL) async {
        let ext = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
        let newName = UUID().uuidString + "." + ext
        let destURL = clipsDir.appendingPathComponent(newName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            let asset = AVURLAsset(url: destURL)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                try? FileManager.default.removeItem(at: destURL)
                lastError = "\(sourceURL.lastPathComponent) doesn't look like a playable video."
                return
            }

            var clipDate = Date()
            if let item = try? await asset.load(.creationDate),
               let dateValue = try? await item.load(.dateValue) {
                clipDate = dateValue
            } else if let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
                      let created = attrs[.creationDate] as? Date {
                clipDate = created
            }

            var clip = Clip(
                fileName: newName,
                date: clipDate.dayKey,
                inSeconds: 0,
                outSeconds: duration,
                durationSeconds: duration,
                musicLevel: .off
            )
            if let digest = Self.contentDigest(of: destURL) {
                clip.sourceHash = digest.hash
                clip.sourceBytes = digest.bytes
            }
            clips.append(clip)
            save()
        } catch {
            lastError = "Import failed for \(sourceURL.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Moves a video the app itself produced (e.g. a per-day segment cut
    /// from a 1SE export) into the library and registers it for `date`.
    /// 1SE segments pass `showsDateOverlay: false` — their frames already
    /// carry a burned-in stamp.
    func adoptVideo(at tempURL: URL, date: Date, showsDateOverlay: Bool = true) async {
        guard hasProject else { return }
        let newName = UUID().uuidString + ".mp4"
        let destURL = clipsDir.appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: tempURL, to: destURL)
            let asset = AVURLAsset(url: destURL)
            let duration = try await asset.load(.duration).seconds
            var clip = Clip(
                fileName: newName,
                date: date.dayKey,
                inSeconds: 0,
                outSeconds: duration,
                durationSeconds: duration,
                showsDateOverlay: showsDateOverlay,
                musicLevel: .off
            )
            if let digest = Self.contentDigest(of: destURL) {
                clip.sourceHash = digest.hash
                clip.sourceBytes = digest.bytes
            }
            clips.append(clip)
            save()
        } catch {
            lastError = "Import failed: \(error.localizedDescription)"
        }
    }

    /// SHA-256 (lowercase hex) and byte size of a file's contents, streamed in
    /// 1 MB chunks so large videos aren't loaded into memory. Recorded on each
    /// clip's copied media so the project can be reconstructed by content if
    /// `Clips/` is lost. nil when the file can't be read.
    static func contentDigest(of url: URL) -> (hash: String, bytes: Int64)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var bytes: Int64 = 0
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            bytes += Int64(chunk.count)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hash, bytes)
    }

    /// Copies `src` to `dst` in 1 MB chunks while hashing the bytes, so the file
    /// is read once for both the copy and its SHA-256 (a separate `copyItem` +
    /// `contentDigest` would read it twice — wasteful across thousands of large
    /// clips). Returns the digest + byte count, or nil if the copy fails.
    /// Unlike `copyItem` it doesn't preserve file attributes; library copies
    /// don't need them.
    nonisolated static func copyComputingDigest(
        from src: URL, to dst: URL
    ) -> (hash: String, bytes: Int64)? {
        guard let input = try? FileHandle(forReadingFrom: src) else { return nil }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: dst.path, contents: nil),
              let output = try? FileHandle(forWritingTo: dst) else { return nil }
        defer { try? output.close() }
        var hasher = SHA256()
        var bytes: Int64 = 0
        do {
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
                hasher.update(data: chunk)
                bytes += Int64(chunk.count)
            }
        } catch {
            try? FileManager.default.removeItem(at: dst)
            return nil
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hash, bytes)
    }

    /// Imports one 1SE "Download Your Data" project (see `DataExportImport.swift`):
    /// copies each snippet's `video.mov` into `Clips/` untrimmed and registers it
    /// on its timeline day, with the date stamp on (these raw snippets aren't
    /// pre-stamped, unlike a mashed-video import). `snippets` arrive in 1SE play
    /// order; within a day that order is preserved by seeding `createdAt` from the
    /// day plus an in-day index, so any clip added later still lands last. The
    /// heavy copy+hash runs off the main actor and clips are flushed/saved in
    /// batches, so a multi-thousand-clip import stays responsive and a partial
    /// run survives interruption. `progress` reports clips processed (1...count).
    func importDataExportProject(
        _ snippets: [DataExportSnippet],
        progress: @MainActor (Int) -> Void
    ) async {
        guard hasProject, let dir = clipsDir else { return }
        var batch: [Clip] = []
        var lastDay: Date?
        var inDayIndex = 0
        for (i, snippet) in snippets.enumerated() {
            if snippet.date == lastDay {
                inDayIndex += 1
            } else {
                inDayIndex = 0
                lastDay = snippet.date
            }
            let createdAt = snippet.date.addingTimeInterval(Double(inDayIndex))
            if let clip = await Self.adoptDataExportSnippet(
                videoURL: snippet.videoURL, into: dir,
                date: snippet.date, createdAt: createdAt, caption: snippet.caption
            ) {
                batch.append(clip)
            }
            if batch.count >= 100 {
                clips.append(contentsOf: batch)
                batch.removeAll(keepingCapacity: true)
                save()
            }
            progress(i + 1)
        }
        if !batch.isEmpty {
            clips.append(contentsOf: batch)
            save()
        }
    }

    /// Copies one export snippet's video into `clipsDir` (hashing in the same
    /// pass) and builds its full-length `Clip`. nil if the copy fails or the
    /// file isn't a playable video. Runs off the main actor.
    nonisolated private static func adoptDataExportSnippet(
        videoURL: URL, into clipsDir: URL, date: Date, createdAt: Date, caption: String
    ) async -> Clip? {
        let newName = UUID().uuidString + ".mov"
        let destURL = clipsDir.appendingPathComponent(newName)
        guard let digest = copyComputingDigest(from: videoURL, to: destURL) else {
            return nil
        }
        let asset = AVURLAsset(url: destURL)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        guard duration.isFinite, duration > 0 else {
            try? FileManager.default.removeItem(at: destURL)
            return nil
        }
        var clip = Clip(
            fileName: newName,
            date: date,
            inSeconds: 0,
            outSeconds: duration,
            durationSeconds: duration,
            createdAt: createdAt,
            caption: caption,
            musicLevel: .off
        )
        clip.sourceHash = digest.hash
        clip.sourceBytes = digest.bytes
        return clip
    }

    /// How long an imported photo is shown by default, in seconds.
    static let defaultPhotoDuration = 3.0

    private func importPhoto(from sourceURL: URL) {
        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension
        let newName = UUID().uuidString + "." + ext
        let destURL = clipsDir.appendingPathComponent(newName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            guard let source = CGImageSourceCreateWithURL(destURL as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                try? FileManager.default.removeItem(at: destURL)
                lastError = "\(sourceURL.lastPathComponent) doesn't look like a readable image."
                return
            }

            var clipDate = Date()
            if let taken = exifCreationDate(of: source) {
                clipDate = taken
            } else if let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
                      let created = attrs[.creationDate] as? Date {
                clipDate = created
            }

            var clip = Clip(
                fileName: newName,
                date: clipDate.dayKey,
                inSeconds: 0,
                outSeconds: Self.defaultPhotoDuration,
                durationSeconds: Self.defaultPhotoDuration,
                kind: .photo
            )
            if let digest = Self.contentDigest(of: destURL) {
                clip.sourceHash = digest.hash
                clip.sourceBytes = digest.bytes
            }
            clips.append(clip)
            save()
        } catch {
            lastError = "Import failed for \(sourceURL.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Registers `draft` (trimmed/cropped in the review window) as a
    /// clip picked from source `item`, copying the file into the library —
    /// or reusing the existing copy when this source was picked before, so
    /// several segments of one long video share one media file.
    /// `from` selects which file to copy: the item's still by default, or its
    /// Live Photo motion clip when the user chose to add that instead. The
    /// still and the motion are distinct sources, so picking both yields two
    /// clips (and two copies), while re-picking the same one reuses its copy.
    func pick(_ item: SourceItem, draft: Clip, from sourceURL: URL? = nil) {
        guard hasProject else { return }
        let source = sourceURL ?? item.url
        var clip = draft
        let newID = UUID()
        // A "this clip only" audio track added during review caps itself with the
        // draft's id; carry that over to the new id so it stays this-clip-only.
        if clip.audio?.endClipID == clip.id { clip.audio?.endClipID = newID }
        clip.id = newID
        clip.createdAt = Date()
        let sourcePath = source.canonicalSourcePath
        clip.sourcePath = sourcePath
        if let existing = clips.first(where: { $0.sourcePath == sourcePath }) {
            clip.fileName = existing.fileName
            // Same bytes as the shared copy — reuse its digest instead of
            // re-hashing (e.g. two segments cut from one long video).
            clip.sourceHash = existing.sourceHash
            clip.sourceBytes = existing.sourceBytes
        } else {
            let fallbackExt = clip.kind == .photo ? "jpg" : "mov"
            let ext = source.pathExtension.isEmpty ? fallbackExt : source.pathExtension
            let newName = UUID().uuidString + "." + ext
            do {
                try FileManager.default.copyItem(
                    at: source, to: clipsDir.appendingPathComponent(newName)
                )
            } catch {
                lastError = "Could not copy \(source.lastPathComponent): \(error.localizedDescription)"
                return
            }
            clip.fileName = newName
            if let digest = Self.contentDigest(of: source) {
                clip.sourceHash = digest.hash
                clip.sourceBytes = digest.bytes
            }
        }
        clips.append(clip)
        save()
        Telemetry.shared.record(.clipsAdded(.sourceFolders))
        // Remember a photo's duration so the next photo reviewed defaults to it.
        if clip.kind == .photo, settings.lastPhotoDuration != clip.durationSeconds {
            updateSettings { $0.lastPhotoDuration = clip.durationSeconds }
        }
    }

    func update(_ clip: Clip) {
        guard let idx = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        var clip = clip
        // Within-day order is managed solely through `reorderClips` (which
        // reassigns `createdAt`). Editors snapshot a clip on open and write it
        // back wholesale here, so preserve the stored `createdAt` — otherwise a
        // reorder made while an editor is open would be clobbered by its stale
        // snapshot on save.
        clip.createdAt = clips[idx].createdAt
        // Audio is owned by the Soundtrack window and the dedicated audio
        // methods (setAudioTrack/moveAudioTrack). Editors snapshot a
        // clip on open and write it back wholesale here, so keep the stored
        // audio — otherwise an audio edit made in the Soundtrack window while an
        // editor is open would be clobbered by its stale snapshot on save.
        clip.audio = clips[idx].audio
        // Same for the music level: set live through `setMusicLevel` (editors
        // and the Soundtrack window's clip strip), never via a stale snapshot.
        clip.musicLevel = clips[idx].musicLevel
        // The day/photo editors save on disappear, so just clicking through a
        // day's clips (or closing the editor untouched) would otherwise
        // re-encode and rewrite the entire library each time — skip the write
        // when nothing actually changed.
        guard clips[idx] != clip else { return }
        if clips[idx].thumbnailKey != clip.thumbnailKey {
            thumbnailCache.removeObject(forKey: clip.id as NSUUID)
            try? FileManager.default.removeItem(at: thumbnailDiskURL(for: clip.id))
        }
        clips[idx] = clip
        save()
    }

    /// Imposes a new within-day order on `day`'s clips, e.g. after a drag in
    /// the day editor — letting clips run out of strict chronological order
    /// when that makes for nicer transitions. Order within a day is keyed only
    /// on `createdAt`, so this reassigns those timestamps to match `orderedIDs`:
    /// strictly increasing, 1s apart, anchored at the day's earliest existing
    /// `createdAt` so the values stay plausible. The calendar, preview and
    /// export all already sort by `createdAt`, so they follow automatically.
    /// `orderedIDs` must be exactly the day's clips, reordered.
    func reorderClips(on day: Date, orderedIDs: [UUID]) {
        let existing = clips(on: day)
        guard orderedIDs.count == existing.count,
              Set(orderedIDs) == Set(existing.map(\.id)) else { return }
        let base = existing.map(\.createdAt).min() ?? Date()
        for (offset, id) in orderedIDs.enumerated() {
            guard let idx = clips.firstIndex(where: { $0.id == id }) else { continue }
            clips[idx].createdAt = base.addingTimeInterval(Double(offset))
        }
        save()
    }

    func delete(_ clip: Clip) {
        // Re-anchor any audio track that *ends* on this clip to the clip just
        // before it in render order (never earlier than the track's own start
        // clip). A dangling end id reads as open-ended at render, which would
        // silently extend the song to the end of the whole timeline — past
        // other tracks.
        let order = orderedClips
        if let deletedPos = order.firstIndex(where: { $0.id == clip.id }) {
            for i in clips.indices {
                guard clips[i].id != clip.id, clips[i].audio?.endClipID == clip.id else { continue }
                let startPos = order.firstIndex(where: { $0.id == clips[i].id }) ?? 0
                clips[i].audio?.endClipID = order[max(startPos, deletedPos - 1)].id
                clips[i].audio?.endWithinSeconds = nil   // was measured inside the deleted clip
            }
        }
        clips.removeAll { $0.id == clip.id }
        // Card clips have no media file in `Clips/` (they render from their card
        // document). For real media, clips picked twice from one source share a
        // file — only remove it when the last of them goes.
        if !clip.isCard,
           !clips.contains(where: { $0.fileName == clip.fileName }) {
            try? FileManager.default.removeItem(at: fileURL(for: clip))
        }
        // Drop the attached audio file too, unless another clip still uses it.
        if let track = clip.audio { pruneUnusedAudioFile(track) }
        thumbnailCache.removeObject(forKey: clip.id as NSUUID)
        try? FileManager.default.removeItem(at: thumbnailDiskURL(for: clip.id))
        save()
    }

    // MARK: - Timeline layout

    /// All clips in the canonical render order (`date` then `createdAt`) — the
    /// order the exporter stitches and audio spans are measured in.
    var orderedClips: [Clip] {
        clips.sorted { $0.date == $1.date ? $0.createdAt < $1.createdAt : $0.date < $1.date }
    }

    /// A resolved audio placement: `track`, anchored on `startClipID`, occupying
    /// `start..<end` timeline seconds — its `audibleSpan`, after the layout-wide
    /// overlap clamp (but before any file-length cap, which needs the asset).
    struct PlacedAudioTrack: Identifiable {
        let track: AudioTrack
        let startClipID: UUID
        var start: Double
        var end: Double
        var id: UUID { track.id }
    }

    /// Where each clip sits on the project-wide rendered timeline (seconds),
    /// using the same per-clip durations the exporter lays down. The single
    /// source of truth shared by the exporter's audio positioning and the
    /// Soundtrack view, so the lane shows exactly what renders.
    struct TimelineLayout {
        var order: [Clip]
        var startByID: [UUID: Double]
        var endByID: [UUID: Double]
        var total: Double
        /// Every placed audio track in play order, spans resolved through
        /// `audibleSpan` and then clamped so no span overlaps the next one —
        /// the one placement list the exporter, the Soundtrack lane, and the
        /// editors' music bar all consume. The Soundtrack drags already forbid
        /// overlap at the gesture level, but later clip edits (a re-trim
        /// shifting collapsed spans onto each other) can re-introduce it in
        /// the stored data; clamping here repairs it identically everywhere
        /// instead of letting two songs mix at render. A fully-covered track
        /// keeps a zero-length span (start == end): silent, but still listed,
        /// so the lane can show and remove it.
        var tracks: [PlacedAudioTrack] = []
        /// Every clip's start second plus the timeline end, ascending — the
        /// Soundtrack lane's snap targets, precomputed once per layout instead
        /// of per drag tick.
        var boundaries: [Double] = []
        /// Per-clip rendered length, matching the exporter's segment lengths
        /// (videos = trimmed length; photos/cards floored to 0.5s).
        static func duration(of clip: Clip) -> Double {
            clip.kind == .photo ? max(0.5, clip.trimmedDuration) : clip.trimmedDuration
        }

        /// The timeline span `track` occupies when it starts on `startClipID`,
        /// before any file-length cap: from the audible start (the clip's start
        /// plus a non-negative offset) to where `endClipID`/`endWithinSeconds`
        /// stop it. The one resolver shared by the exporter and the Soundtrack
        /// lane, so stale references left by later edits are repaired the same
        /// way everywhere instead of silently diverging:
        /// - a mid-clip stop is clamped to the end clip's current length (a
        ///   re-trim can leave `endWithinSeconds` pointing past it);
        /// - a span that no longer holds together — the end clip re-dated
        ///   before the start clip, or deleted before ends were re-anchored —
        ///   collapses to the start clip's own segment, so the track stays a
        ///   visible, editable block (and audible over its start clip) instead
        ///   of vanishing from the lane, or swallowing the rest of the
        ///   timeline, while still sitting in the data.
        /// Only `endClipID == nil` plays open-ended to the timeline's end.
        /// Nil when the start clip isn't on the timeline.
        func audibleSpan(of track: AudioTrack, startingOn startClipID: UUID) -> (start: Double, end: Double)? {
            guard let s = startByID[startClipID], let ownEnd = endByID[startClipID] else { return nil }
            var start = s + max(0, track.offsetSeconds)
            var end: Double
            if let e = track.endClipID {
                if let es = startByID[e], let ee = endByID[e] {
                    end = min(track.endWithinSeconds.map { es + $0 } ?? ee, ee)
                } else {
                    end = ownEnd   // end clip deleted (data from before re-anchoring)
                }
            } else {
                end = total        // open-ended
            }
            if end <= start {
                // Collapsed span: play over (at least the tail of) the start
                // clip. The start only ever moves *back* here, so the stored
                // offset — possibly past a re-trimmed clip's new end — can't
                // push the block out of existence.
                end = ownEnd
                start = min(start, max(s, ownEnd - 0.2))
            }
            return end > start ? (start, end) : nil
        }
    }

    func timelineLayout() -> TimelineLayout {
        if let cached = timelineLayoutCache { return cached }
        let order = orderedClips
        var startByID: [UUID: Double] = [:]
        var endByID: [UUID: Double] = [:]
        var cursor = 0.0
        for c in order {
            startByID[c.id] = cursor
            cursor += TimelineLayout.duration(of: c)
            endByID[c.id] = cursor
        }
        var layout = TimelineLayout(order: order, startByID: startByID, endByID: endByID, total: cursor)
        // Resolve every placed track once, in play order, and clamp each span
        // to the next track's start (see `TimelineLayout.tracks`).
        var tracks: [PlacedAudioTrack] = []
        for c in order {
            guard let t = c.audio, let span = layout.audibleSpan(of: t, startingOn: c.id) else { continue }
            tracks.append(PlacedAudioTrack(track: t, startClipID: c.id, start: span.start, end: span.end))
        }
        tracks.sort {
            $0.start == $1.start
                ? (startByID[$0.startClipID] ?? 0) < (startByID[$1.startClipID] ?? 0)
                : $0.start < $1.start
        }
        for i in tracks.indices.dropLast() where tracks[i].end > tracks[i + 1].start {
            tracks[i].end = max(tracks[i].start, tracks[i + 1].start)
        }
        layout.tracks = tracks
        layout.boundaries = order.compactMap { startByID[$0.id] } + [cursor]
        timelineLayoutCache = layout
        return layout
    }

    /// A run of consecutive clips sharing a calendar day or month, with the
    /// label to draw above it and the timeline seconds it spans. Drives the
    /// Soundtrack view's day-number and month-name rows.
    struct TimelineSpan: Identifiable {
        let key: String
        let label: String
        /// Roomier variant drawn when the span is wide enough at the current
        /// zoom (day spans carry "Sun 7"; months don't need one).
        var longLabel: String? = nil
        let start: Double
        let end: Double
        var id: String { key }
    }

    /// The day/month grid over the timeline: day spans (with day-number labels),
    /// month spans (with "Mar 2026" labels + scroll keys), and the start seconds
    /// of clips that fall *within* a day (the dotted intra-day separators).
    struct TimelineGrid {
        var days: [TimelineSpan]
        var months: [TimelineSpan]
        var clipLines: [Double]
    }

    /// Canonical month key ("2026-03") shared by `timelineGrid` and the
    /// Soundtrack view's "scroll to month" anchors, so they always match.
    static func monthKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// Groups the timeline into day and month spans (memoized). Pure over
    /// `clips`; the per-clip `Calendar` work made the Soundtrack view crawl when
    /// recomputed on every scroll frame, so the result is cached.
    func timelineGrid() -> TimelineGrid {
        if let cached = timelineGridCache { return cached }
        let layout = timelineLayout()
        let order = layout.order
        let cal = Calendar.current
        var days: [TimelineSpan] = []
        var months: [TimelineSpan] = []
        var clipLines: [Double] = []

        var idx = 0
        while idx < order.count {
            let clip = order[idx]
            let day = clip.date.dayKey
            let start = layout.startByID[clip.id] ?? 0
            var end = layout.endByID[clip.id] ?? start
            var j = idx + 1
            while j < order.count, order[j].date.dayKey == day {
                if let s = layout.startByID[order[j].id] { clipLines.append(s) }
                end = layout.endByID[order[j].id] ?? end
                j += 1
            }
            days.append(TimelineSpan(key: "\(day.timeIntervalSinceReferenceDate)",
                                     label: "\(cal.component(.day, from: clip.date))",
                                     longLabel: clip.date.formatted(.dateTime.weekday(.abbreviated).day()),
                                     start: start, end: end))
            idx = j
        }

        idx = 0
        while idx < order.count {
            let clip = order[idx]
            let key = Self.monthKey(clip.date)
            let start = layout.startByID[clip.id] ?? 0
            var end = layout.endByID[clip.id] ?? start
            var j = idx + 1
            while j < order.count, Self.monthKey(order[j].date) == key {
                end = layout.endByID[order[j].id] ?? end
                j += 1
            }
            months.append(TimelineSpan(key: key,
                                       label: clip.date.formatted(.dateTime.month(.abbreviated).year()),
                                       start: start, end: end))
            idx = j
        }

        let grid = TimelineGrid(days: days, months: months, clipLines: clipLines)
        timelineGridCache = grid
        return grid
    }

    // MARK: - Audio tracks

    /// Copies `fileURL` (an audio file the user chose) into the project's
    /// `Audio/` folder and returns the new file name to store in an
    /// `AudioTrack`, or nil on failure. The editor sets the resulting track on
    /// its clip draft (persisted via the usual save path), so this only handles
    /// the security-scoped copy — mirroring `importVideo`.
    func copyAudioFile(from fileURL: URL) -> String? {
        guard hasProject, let audioDir else { return nil }
        let didStart = fileURL.startAccessingSecurityScopedResource()
        defer { if didStart { fileURL.stopAccessingSecurityScopedResource() } }

        do {
            return try Self.copyAudioBytes(at: fileURL, intoAudioDir: audioDir)
        } catch {
            lastError = "Could not add audio \(fileURL.lastPathComponent): \(error.localizedDescription)"
            return nil
        }
    }

    /// Copies an audio file's bytes into `dir` under a fresh UUID name (keeping
    /// the source extension, defaulting to m4a) and returns the new name — the
    /// one naming scheme every `Audio/` file uses. Shared by `copyAudioFile`
    /// and the cross-project clip copy so the two can't drift.
    static func copyAudioBytes(at source: URL, intoAudioDir dir: URL) throws -> String {
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension
        let newName = UUID().uuidString + "." + ext
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(newName))
        return newName
    }

    /// A copied audio file's full duration, read synchronously from the local
    /// file's header — measured once at add time and stored on the track
    /// (`AudioTrack.fileDurationSeconds`) so span capping never needs an
    /// asset load. Nil when the file can't be read.
    func measuredAudioDuration(ofFileNamed name: String) -> Double? {
        guard let audioDir,
              let player = try? AVAudioPlayer(contentsOf: audioDir.appendingPathComponent(name)),
              player.duration.isFinite, player.duration > 0 else { return nil }
        return player.duration
    }

    /// The waveform + duration of `track`'s file, decoded once per (file,
    /// resolution) and cached — the Soundtrack window and the editors' music
    /// bar open the same songs over and over, and the files are immutable.
    func audioWaveform(for track: AudioTrack, buckets: Int) async -> (samples: [Float], duration: Double) {
        let key = "\(track.fileName)|\(buckets)"
        if let hit = audioWaveformCache[key] { return hit }
        let result = await loadAudioWaveform(url: audioURL(for: track), buckets: buckets)
        audioWaveformCache[key] = result
        return result
    }

    /// Deletes `track`'s file unless a clip's audio still points at it — called
    /// by the editor after a removal/replacement is saved, and by `delete(_:)`.
    func pruneUnusedAudioFile(_ track: AudioTrack) {
        guard audioDir != nil,
              !clips.contains(where: { $0.audio?.fileName == track.fileName }) else { return }
        try? FileManager.default.removeItem(at: audioURL(for: track))
        for key in audioWaveformCache.keys where key.hasPrefix("\(track.fileName)|") {
            audioWaveformCache.removeValue(forKey: key)
        }
    }

    /// Drops the orphaned `Audio/` copy behind a review draft's music track —
    /// the draft was never added, so nothing in the library references the file
    /// (and it's a no-op when the draft *was* added, since the picked clip now
    /// references it). The one cleanup every editor discard path (close,
    /// revert, skip) calls, so the rule can't drift between editors.
    func discardDraftAudio(of draft: Clip) {
        guard let track = draft.audio else { return }
        pruneUnusedAudioFile(track)
    }

    /// Sets, replaces, or clears (`nil`) a clip's audio track, pruning a
    /// now-unreferenced previous file. Used by the Soundtrack timeline.
    /// How loud the soundtrack plays over one clip. Saved immediately (like the
    /// audio methods) so an open preview and the Soundtrack lane follow along.
    func setMusicLevel(_ level: MusicLevel, onClip clipID: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }),
              clips[index].musicLevel != level else { return }
        clips[index].musicLevel = level
        save()
    }

    func setAudioTrack(_ track: AudioTrack?, onClip clipID: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        let previous = clips[index].audio
        clips[index].audio = track
        if let previous, previous.fileName != track?.fileName {
            pruneUnusedAudioFile(previous)
        }
        save()
    }

    /// Relocates an existing audio block (matched by track id) to a new start
    /// clip, carrying its file/name/volume/fades, with a recomputed
    /// `offset`/`endClipID`. Used when the Soundtrack timeline drags a block
    /// onto a different clip. `fileStart` (non-nil) also rewrites the trim-in
    /// point — the trim bar moves it together with the span; nil keeps the
    /// current one. No-op if the track or new clip isn't found — or
    /// if the new clip already starts a *different* song: a clip owns at most
    /// one track, so landing there would silently destroy the other track (and
    /// orphan its file). Refusing the move makes the drag snap back instead.
    func moveAudioTrack(_ trackID: UUID, toStartClip newStart: UUID,
                        offset: Double, endClipID: UUID?, endWithin: Double?,
                        fileStart: Double? = nil) {
        guard let oldIndex = clips.firstIndex(where: { $0.audio?.id == trackID }),
              var track = clips[oldIndex].audio,
              let newIndex = clips.firstIndex(where: { $0.id == newStart }) else { return }
        guard newIndex == oldIndex || clips[newIndex].audio == nil else { return }
        track.offsetSeconds = offset
        track.endClipID = endClipID
        track.endWithinSeconds = endWithin
        if let fileStart { track.fileStartSeconds = max(0, fileStart) }
        if clips[oldIndex].id != newStart { clips[oldIndex].audio = nil }
        clips[newIndex].audio = track
        save()
    }

    /// The audio tracks (with their start clips) that are *playing over* `clip`
    /// in the global render order but didn't start on it — the editors' music
    /// bar (`ClipMusicLane`) shows these as read-only "plays from an earlier
    /// day" entries. Reads the memoized layout's resolved placements (the same
    /// spans the lane and exporter use) — this runs on every editor body pass,
    /// so no fresh sort or per-id linear scans. A span is additionally capped
    /// by where the song's file runs out (when its length is known), so an
    /// open-ended track doesn't claim clips it's actually silent over — which
    /// would also hide those clips' "＋ Add music" bar.
    func activeAudio(over clip: Clip) -> [ActiveAudioRef] {
        let layout = timelineLayout()
        guard let clipStart = layout.startByID[clip.id],
              let clipEnd = layout.endByID[clip.id] else { return [] }
        var result: [ActiveAudioRef] = []
        for placed in layout.tracks {
            guard placed.startClipID != clip.id else { continue }
            var end = placed.end
            if let fileLength = placed.track.fileDurationSeconds {
                end = min(end, placed.start + max(0, fileLength - placed.track.fileInPoint))
            }
            guard placed.start < clipEnd, end > clipStart + 0.001,
                  let startClip = self.clip(withID: placed.startClipID) else { continue }
            result.append(ActiveAudioRef(track: placed.track, startClip: startClip))
        }
        return result
    }

    // MARK: - Cards

    /// Where a card is currently used across the project. Drives the card
    /// editor's "Where it's used" panel so the user can judge the blast radius of
    /// an edit (and decide to duplicate first). Since every use is a live
    /// reference, editing a card affects every entry here on the next render.
    struct CardUsage {
        /// Human labels of the render periods using the card as cover / ending.
        var coverPeriods: [String]
        var endingPeriods: [String]
        /// Days the card is placed on, with how many times it appears on each.
        var days: [(date: Date, count: Int)]
        var isEmpty: Bool { coverPeriods.isEmpty && endingPeriods.isEmpty && days.isEmpty }

        /// Total placements: covers + endings + every day appearance.
        var total: Int {
            coverPeriods.count + endingPeriods.count + days.reduce(0) { $0 + $1.count }
        }
    }

    /// Tallies the cover/ending periods and the days where card `id` is used.
    func cardUsage(of id: UUID) -> CardUsage {
        func periods(_ pick: (BookendSettings) -> UUID?) -> [String] {
            settings.bookendsByPeriod
                .filter { pick($0.value) == id }
                .compactMap { RenderRange(periodKey: $0.key) }
                .sorted { $0.anchorDate < $1.anchorDate }
                .map(\.label)
        }
        let grouped = Dictionary(grouping: clips.filter { $0.cardID == id },
                                 by: { $0.date.dayKey })
        let days = grouped.map { (date: $0.key, count: $0.value.count) }
            .sorted { $0.date < $1.date }
        return CardUsage(coverPeriods: periods(\.coverCardID),
                         endingPeriods: periods(\.endingCardID),
                         days: days)
    }

    /// Loads every saved card by scanning `Cards/<id>/card.json`, sorted by
    /// name. Unreadable folders are skipped rather than failing the load.
    private static func loadCards(from dir: URL) -> [CardDocument] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return [] }
        let decoder = JSONDecoder()
        let docs = entries.compactMap { entry -> CardDocument? in
            let url = entry.appendingPathComponent("card.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(CardDocument.self, from: data)
        }
        return docs.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The folder holding a card's `card.json` and its image assets.
    func cardDir(for doc: CardDocument) -> URL {
        cardsDir.appendingPathComponent(doc.id.uuidString, isDirectory: true)
    }

    /// On-disk URL of one of a card's image assets.
    func cardAssetURL(card: CardDocument, assetID: String) -> URL {
        cardDir(for: card).appendingPathComponent(assetID)
    }

    /// Whether `name` (case-insensitively) is free for a card, ignoring the card
    /// with `excluding` (so saving a card under its own name is allowed).
    func cardNameAvailable(_ name: String, excluding id: UUID? = nil) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !cards.contains {
            $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// A free card name based on `base`, appending "copy" / "copy N" as needed.
    private func uniqueCardName(basedOn base: String) -> String {
        var candidate = "\(base) copy"
        var n = 2
        while !cardNameAvailable(candidate) {
            candidate = "\(base) copy \(n)"
            n += 1
        }
        return candidate
    }

    /// Writes a card's `card.json` and registers it (or updates the existing
    /// entry). The folder is created on demand, so a brand-new card's assets can
    /// be stored before its first save.
    func saveCard(_ doc: CardDocument) {
        guard cardsDir != nil else { return }
        let dir = cardDir(for: doc)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(doc)
            try data.write(to: dir.appendingPathComponent("card.json"), options: .atomic)
        } catch {
            lastError = "Could not save card “\(doc.name)”: \(error.localizedDescription)"
            return
        }
        Telemetry.shared.record(.cardSaved)
        if let idx = cards.firstIndex(where: { $0.id == doc.id }) {
            cards[idx] = doc
        } else {
            cards.append(doc)
        }
        cards.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // Drop cached thumbnails of this card's day placements so the calendar
        // and rail re-render its new design (their task ids change too, via
        // `thumbnailKey(for:)`, which folds in the card's hash).
        for clip in clips where clip.cardID == doc.id {
            thumbnailCache.removeObject(forKey: clip.id as NSUUID)
            try? FileManager.default.removeItem(at: thumbnailDiskURL(for: clip.id))
        }
    }

    /// Copies a card's folder (assets included) under a new id + "copy" name.
    @discardableResult
    func duplicateCard(_ doc: CardDocument) -> CardDocument? {
        guard cardsDir != nil else { return nil }
        var copy = doc
        copy.id = UUID()
        copy.name = uniqueCardName(basedOn: doc.name)
        do {
            try FileManager.default.copyItem(at: cardDir(for: doc), to: cardDir(for: copy))
        } catch {
            lastError = "Could not duplicate card “\(doc.name)”: \(error.localizedDescription)"
            return nil
        }
        // Overwrite the copied card.json with the new id/name (assets keep their
        // names, and elements address them by name within this folder).
        saveCard(copy)
        return copy
    }

    func deleteCard(_ doc: CardDocument) {
        try? FileManager.default.removeItem(at: cardDir(for: doc))
        cards.removeAll { $0.id == doc.id }
    }

    /// Removes a never-saved card's folder (e.g. its pasted assets) when the
    /// editor is cancelled, so trying out a new card leaves nothing behind.
    func discardUnsavedCard(_ doc: CardDocument) {
        guard !cards.contains(where: { $0.id == doc.id }) else { return }
        try? FileManager.default.removeItem(at: cardDir(for: doc))
    }

    /// Copies an image file into a card's folder, returning the new asset id
    /// (the stored file name) to reference from a `.image` element.
    func importCardImage(from url: URL, into doc: CardDocument) -> String? {
        let dir = cardDir(for: doc)
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let assetID = UUID().uuidString + "." + ext
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dir.appendingPathComponent(assetID))
            return assetID
        } catch {
            lastError = "Could not add image: \(error.localizedDescription)"
            return nil
        }
    }

    /// Stores a pasted image as a PNG card asset, returning its asset id.
    func importCardImage(_ image: NSImage, into doc: CardDocument) -> String? {
        let dir = cardDir(for: doc)
        guard let data = image.pngData() else {
            lastError = "Could not read the pasted image."
            return nil
        }
        let assetID = UUID().uuidString + ".png"
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent(assetID), options: .atomic)
            return assetID
        } catch {
            lastError = "Could not add the pasted image: \(error.localizedDescription)"
            return nil
        }
    }

    /// Renders a card to an image at `size`, loading its image assets from the
    /// card's folder. The single rendering path for the editor canvas, gallery
    /// thumbnails, day snapshots and cover/ending segments.
    func renderCardImage(_ doc: CardDocument, size: CGSize) -> CGImage? {
        let maxPixel = Int(max(size.width, size.height).rounded())
        // A cropped image is decoded larger, so the part that's kept is still
        // sharp when it fills its box.
        var decodeSizes: [String: Int] = [:]
        for element in doc.elements {
            guard let assetID = element.imageAssetID else { continue }
            let pixels = CardRenderer.decodePixels(maxPixel: maxPixel, crop: element.imageCrop)
            decodeSizes[assetID] = max(decodeSizes[assetID] ?? 0, pixels)
        }
        var assets: [String: CGImage] = [:]
        for (assetID, pixels) in decodeSizes {
            assets[assetID] = cardAssetImage(card: doc, assetID: assetID, maxPixel: pixels)
        }
        return CardRenderer.drawCard(doc, assets: assets, size: size)
    }

    /// A card's stored image, upright, at most `maxPixel` on its longer side.
    /// Cached, because the editor re-renders the card on every drag step; asset
    /// files are never rewritten, so an entry can't go stale.
    func cardAssetImage(card: CardDocument, assetID: String, maxPixel: Int) -> CGImage? {
        let key = "\(assetID)@\(maxPixel)" as NSString
        if let cached = cardAssetCache.object(forKey: key) { return cached }
        guard let image = loadOrientedCGImage(from: cardAssetURL(card: card, assetID: assetID),
                                              maxPixel: maxPixel) else { return nil }
        cardAssetCache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Registers `doc` as a **live card reference** clip on `day`: no media file
    /// is written — the card is rendered fresh from its current document wherever
    /// the clip is shown (thumbnail, preview, export), so later edits to the card
    /// flow through. The display duration is per-placement (seeded from the card
    /// default, editable in the photo editor); the date stamp is off (cards are
    /// already composed).
    func addCard(_ doc: CardDocument, to day: Date) {
        guard hasProject else { return }
        let clip = Clip(
            fileName: "",
            date: day.dayKey,
            inSeconds: 0,
            outSeconds: Card.defaultDisplaySeconds,
            durationSeconds: Card.defaultDisplaySeconds,
            kind: .photo,
            cardID: doc.id,
            showsDateOverlay: false
        )
        clips.append(clip)
        save()
    }

    // MARK: - Thumbnails

    /// Cache/task key for a clip's thumbnail. A card clip folds in its card's
    /// current design (its `Hashable` value), so editing a card refires the
    /// views' regeneration tasks and refreshes its placements' thumbnails.
    func thumbnailKey(for clip: Clip) -> String {
        guard let cardID = clip.cardID else { return clip.thumbnailKey }
        let version = cards.first(where: { $0.id == cardID })?.hashValue ?? 0
        return "\(clip.thumbnailKey)|card:\(version)"
    }

    /// A card-aspect thumbnail size with the longer side ~480px.
    private func thumbnailSize(for aspect: ProjectSettings.Orientation) -> CGSize {
        let s = aspect.size
        let scale = 480 / max(s.width, s.height)
        return CGSize(width: s.width * scale, height: s.height * scale)
    }

    /// Disk location of a clip's cached thumbnail JPEG (`Thumbnails/<clip
    /// id>.jpg`), one file per still-existing clip. Kept in sync with
    /// `thumbnailCache`: removed at the same call sites that drop the memory
    /// entry, overwritten whenever a thumbnail is regenerated.
    private func thumbnailDiskURL(for clipID: UUID) -> URL {
        thumbnailsDir.appendingPathComponent(clipID.uuidString + ".jpg")
    }

    /// Writes a freshly generated thumbnail frame to disk so it survives
    /// across launches instead of re-decoding the source media every time.
    private func cacheThumbnailToDisk(_ cgImage: CGImage, clipID: UUID) {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        else { return }
        try? jpeg.write(to: thumbnailDiskURL(for: clipID))
    }

    /// Thumbnail at the clip's in-point (or the photo itself), cached in memory
    /// and on disk (`Thumbnails/`).
    func thumbnail(for clip: Clip) async -> NSImage? {
        if let cached = thumbnailCache.object(forKey: clip.id as NSUUID) {
            return cached
        }
        if let onDisk = NSImage(contentsOf: thumbnailDiskURL(for: clip.id)) {
            thumbnailCache.setObject(onDisk, forKey: clip.id as NSUUID)
            return onDisk
        }
        // Card clips have no media file — render the card document fresh.
        if let cardID = clip.cardID {
            guard let doc = cards.first(where: { $0.id == cardID }),
                  let cg = renderCardImage(doc, size: thumbnailSize(for: doc.aspect)) else {
                return nil
            }
            let image = NSImage(cgImage: cg, size: .zero)
            thumbnailCache.setObject(image, forKey: clip.id as NSUUID)
            cacheThumbnailToDisk(cg, clipID: clip.id)
            return image
        }
        if clip.kind == .photo {
            guard var cg = loadOrientedCGImage(from: fileURL(for: clip), maxPixel: 480) else {
                return nil
            }
            if let crop = clip.crop {
                cg = croppedImage(cg, to: crop)
            }
            let image = NSImage(cgImage: cg, size: .zero)
            thumbnailCache.setObject(image, forKey: clip.id as NSUUID)
            cacheThumbnailToDisk(cg, clipID: clip.id)
            return image
        }
        let asset = AVURLAsset(url: fileURL(for: clip))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let time = CMTime(seconds: clip.inSeconds, preferredTimescale: 600)
        do {
            var (cgImage, _) = try await generator.image(at: time)
            // The frame is oriented (appliesPreferredTrackTransform), so the
            // crop maps the same way it does for photos and the export.
            if let crop = clip.crop {
                cgImage = croppedImage(cgImage, to: crop)
            }
            let image = NSImage(cgImage: cgImage, size: .zero)
            thumbnailCache.setObject(image, forKey: clip.id as NSUUID)
            cacheThumbnailToDisk(cgImage, clipID: clip.id)
            return image
        } catch {
            return nil
        }
    }

    /// Thumbnail for a not-yet-picked source item (the still for a photo / Live
    /// Photo, an early frame for a video), cached in memory by file path.
    func thumbnail(for item: SourceItem) async -> NSImage? {
        let key = item.id as NSString
        if let cached = sourceThumbnailCache.object(forKey: key) {
            return cached
        }
        if item.kind == .photo {
            guard let cg = loadOrientedCGImage(from: item.url, maxPixel: 480) else {
                return nil
            }
            let image = NSImage(cgImage: cg, size: .zero)
            sourceThumbnailCache.setObject(image, forKey: key)
            return image
        }
        let asset = AVURLAsset(url: item.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        // A frame slightly in (not 0) avoids the occasional black first frame.
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        do {
            let (cgImage, _) = try await generator.image(at: time)
            let image = NSImage(cgImage: cgImage, size: .zero)
            sourceThumbnailCache.setObject(image, forKey: key)
            return image
        } catch {
            return nil
        }
    }
}

/// Decodes an image with its EXIF orientation baked in, downscaled so the
/// longest side is at most `maxPixel`. Crop coordinates are always relative
/// to this oriented image, so the editor and the exporter agree.
nonisolated func loadOrientedCGImage(from url: URL, maxPixel: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

/// Applies a clip's normalized crop to an oriented image. Shared by the
/// thumbnail generator and the export's photo-segment renderer.
nonisolated func croppedImage(_ image: CGImage, to crop: CropRect) -> CGImage {
    guard !crop.isFull else { return image }
    let pixelRect = CGRect(
        x: crop.x * Double(image.width),
        y: crop.y * Double(image.height),
        width: crop.width * Double(image.width),
        height: crop.height * Double(image.height)
    ).integral
    return image.cropping(to: pixelRect) ?? image
}

// MARK: - Project pickers

/// A recently opened project: its resolved location plus the security-scoped
/// bookmark needed to reopen it.
struct RecentProject: Identifiable {
    let url: URL
    let bookmark: Data
    var id: String { url.standardizedFileURL.path }
    var name: String { url.lastPathComponent }
}

/// A folder whose photos/videos feed the review window: resolved location
/// plus the security-scoped bookmark that regains access across launches.
struct SourceFolder: Identifiable {
    let url: URL
    let bookmark: Data
    var id: String { url.standardizedFileURL.path }
    var name: String { url.lastPathComponent }
}

/// On-disk form of a source folder (`sources.json` in the project root).
/// Keeps the path alongside the bookmark for human readability.
private struct SourceFolderRecord: Codable {
    var bookmark: Data
    var path: String
}

/// Save-panel flow for creating a new project folder (name + location).
@MainActor
func presentNewProjectPanel(store: LibraryStore) {
    let panel = NSSavePanel()
    panel.canCreateDirectories = true
    panel.nameFieldLabel = "Project name:"
    panel.nameFieldStringValue = "Untitled Project"
    panel.prompt = "Create"
    panel.message = "Choose where to create your ClipDiary project."
    if let dir = AppEnvironment.current.suggestedProjectsDirectory { panel.directoryURL = dir }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    store.createProject(at: url)
}

/// Open-panel flow for opening an existing project directory.
@MainActor
func presentOpenProjectPanel(store: LibraryStore) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Open"
    panel.message = "Choose a ClipDiary project folder."
    if let dir = AppEnvironment.current.suggestedProjectsDirectory { panel.directoryURL = dir }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    store.openProject(at: url)
}

/// Open-panel flow for choosing a *target* project to copy a clip into
/// ("post to project"). Unlike `presentOpenProjectPanel` it doesn't switch the
/// open project — it just returns the chosen folder (nil if cancelled).
@MainActor
func presentChooseCopyTargetPanel() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Copy Here"
    panel.message = "Choose the ClipDiary project to copy this clip into."
    if let dir = AppEnvironment.current.suggestedProjectsDirectory { panel.directoryURL = dir }
    guard panel.runModal() == .OK else { return nil }
    return panel.url
}
