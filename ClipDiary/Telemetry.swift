import Foundation
import AppKit
import Combine

/// Opt-in usage statistics: which features get used, and whether people come
/// back. **Nothing is sent, and no identifier exists, until the user says yes**
/// to the one-time question (`askIfNeeded`); the app menu's "Share Anonymous
/// Usage Data" changes the answer at any time, and turning it off deletes the
/// identifier.
///
/// What may be sent is exactly the `Event` cases below plus the app and macOS
/// versions: fixed words, yes/no flags and counts rounded to ranges
/// (`bucket`). Never names, paths, dates, captions or anything else a user
/// typed or filmed. `docs/privacy/index.html` describes the same list to
/// users — change both together.
///
/// Events go to TelemetryDeck over its plain HTTP API (Ingest v2), so there is
/// no SDK. A build with no app ID (`CLIPDIARY_TELEMETRY_APP_ID`) has telemetry
/// off altogether: no question, no menu item. ClipDiary Dev marks its events as
/// test data, which TelemetryDeck keeps out of the real numbers.
@MainActor
final class Telemetry: ObservableObject {
    static let shared = Telemetry(
        config: AppEnvironment.isRunningTests
            ? nil
            : Config(infoDictionary: Bundle.main.infoDictionary ?? [:],
                     isTestMode: AppEnvironment.current.isDevelopment))

    // MARK: - Events

    enum Event {
        enum ClipSource: String { case sourceFolders, importedFiles, oneSEVideo, oneSEDataExport }

        /// The app was used today, with a rough picture of the open project.
        case dayActive(ProjectSummary?)
        case projectCreated
        case clipsAdded(ClipSource)
        case cardSaved
        case musicAdded
        case soundtrackOpened
        case timelineOpened
        case previewWatched
        case videoExported(range: String, clips: Int, usesCards: Bool)
        case exportFailed

        var name: String {
            switch self {
            case .dayActive: return "App.dayActive"
            case .projectCreated: return "Project.created"
            case .clipsAdded: return "Clips.added"
            case .cardSaved: return "Card.saved"
            case .musicAdded: return "Music.added"
            case .soundtrackOpened: return "Soundtrack.opened"
            case .timelineOpened: return "Timeline.opened"
            case .previewWatched: return "Preview.watched"
            case .videoExported: return "Video.exported"
            case .exportFailed: return "Video.exportFailed"
            }
        }

        var payload: [String: String] {
            switch self {
            case .dayActive(let project):
                return project?.payload ?? ["Project.clips": "no project"]
            case .clipsAdded(let source):
                return ["Clips.source": source.rawValue]
            case .videoExported(let range, let clips, let usesCards):
                return ["Export.range": range,
                        "Export.clips": Telemetry.bucket(clips),
                        "Export.usesCoverOrEnding": String(usesCards)]
            default:
                return [:]
            }
        }

        /// Events that are counted at most once a day (per payload-independent
        /// key): what matters is on how many days a feature is used, not how
        /// many times it is clicked. nil = every occurrence counts.
        var dailyKey: String? {
            switch self {
            case .projectCreated, .videoExported, .exportFailed: return nil
            case .clipsAdded(let source): return "\(name).\(source.rawValue)"
            default: return name
            }
        }
    }

    /// Rough size of a project and which features its clips use.
    struct ProjectSummary: Equatable {
        var clips: Int
        var sourceFolders: Int
        var usesMusic: Bool
        var usesCards: Bool
        var usesCaptions: Bool
        var usesCrop: Bool

        var payload: [String: String] {
            ["Project.clips": Telemetry.bucket(clips),
             "Project.sourceFolders": Telemetry.bucket(sourceFolders),
             "Project.usesMusic": String(usesMusic),
             "Project.usesCards": String(usesCards),
             "Project.usesCaptions": String(usesCaptions),
             "Project.usesCrop": String(usesCrop)]
        }
    }

    /// Counts leave the Mac only as a range.
    nonisolated static func bucket(_ count: Int) -> String {
        switch count {
        case ..<1: return "0"
        case ..<10: return "1-9"
        case ..<50: return "10-49"
        case ..<200: return "50-199"
        case ..<1000: return "200-999"
        default: return "1000+"
        }
    }

    // MARK: - Configuration

    struct Config: Equatable {
        let appID: String
        let url: URL
        let isTestMode: Bool

        /// nil (telemetry off) when the build carries no app ID.
        init?(infoDictionary: [String: Any], isTestMode: Bool) {
            let appID = infoDictionary["ClipDiaryTelemetryAppID"] as? String ?? ""
            let namespace = infoDictionary["ClipDiaryTelemetryNamespace"] as? String ?? ""
            let base = "https://nom.telemetrydeck.com/v2/"
            guard !appID.isEmpty,
                  let url = URL(string: namespace.isEmpty ? base : "\(base)namespace/\(namespace)/")
            else { return nil }
            self.appID = appID
            self.url = url
            self.isTestMode = isTestMode
        }
    }

    // MARK: - State

    private enum Keys {
        static let consent = "telemetryConsent"
        static let installID = "telemetryInstallID"
        static let day = "telemetryDay"
        static let sentToday = "telemetrySentToday"
        static let daysUsed = "telemetryDaysUsed"
        /// Everything that describes this install; deleted when sharing stops.
        static let identifying = [installID, day, sentToday, daysUsed]
    }

    /// The user's answer: nil until they have given one.
    @Published private(set) var consent: Bool?
    var isAvailable: Bool { config != nil }

    private let config: Config?
    private let defaults: UserDefaults
    private let now: () -> Date
    private let send: (URLRequest) async -> Bool
    /// Daily events on their way out, so a second one isn't sent meanwhile.
    private var inFlight: Set<String> = []
    private var isAsking = false

    init(config: Config?,
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init,
         send: @escaping (URLRequest) async -> Bool = Telemetry.post) {
        self.config = config
        self.defaults = defaults
        self.now = now
        self.send = send
        consent = defaults.object(forKey: Keys.consent) as? Bool
    }

    func setConsent(_ allowed: Bool) {
        consent = allowed
        defaults.set(allowed, forKey: Keys.consent)
        if !allowed { Keys.identifying.forEach(defaults.removeObject(forKey:)) }
    }

    // MARK: - Recording

    /// Sends `event` if the user agreed to share. Fire and forget: failures
    /// (offline, server down) are silent, and a once-a-day event is then tried
    /// again the next time it happens.
    @discardableResult
    func record(_ event: Event) -> Task<Void, Never>? {
        guard let config, consent == true else { return nil }
        rollDay()
        let key = event.dailyKey
        if let key {
            guard !sentToday.contains(key), !inFlight.contains(key) else { return nil }
            inFlight.insert(key)
        }
        guard let request = makeRequest(for: event, config: config) else { return nil }
        let day = defaults.string(forKey: Keys.day)
        return Task {
            let delivered = await send(request)
            guard let key else { return }
            inFlight.remove(key)
            // Sharing may have been turned off, or midnight passed, meanwhile.
            if delivered, consent == true, defaults.string(forKey: Keys.day) == day {
                defaults.set(sentToday + [key], forKey: Keys.sentToday)
            }
        }
    }

    private var sentToday: [String] { defaults.stringArray(forKey: Keys.sentToday) ?? [] }

    /// On the first event of a calendar day: count the day, forget what was
    /// already sent on the previous one.
    private func rollDay() {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now())
        let today = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        guard defaults.string(forKey: Keys.day) != today else { return }
        defaults.set(today, forKey: Keys.day)
        defaults.removeObject(forKey: Keys.sentToday)
        defaults.set(defaults.integer(forKey: Keys.daysUsed) + 1, forKey: Keys.daysUsed)
    }

    /// A random number made up on the spot, tied to nothing about the Mac or
    /// its user. It only lets two events be recognised as the same install.
    private var installID: String {
        if let id = defaults.string(forKey: Keys.installID) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Keys.installID)
        return id
    }

    private func makeRequest(for event: Event, config: Config) -> URLRequest? {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        // TelemetryDeck's own names for these, so its ready-made charts work.
        var payload: [String: Any] = [
            "TelemetryDeck.AppInfo.version":
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "TelemetryDeck.Device.operatingSystem": "macOS",
            "TelemetryDeck.Device.systemMajorMinorVersion": "\(os.majorVersion).\(os.minorVersion)",
            "TelemetryDeck.Retention.distinctDaysUsed": defaults.integer(forKey: Keys.daysUsed),
        ]
        payload.merge(event.payload) { _, new in new }
        let body: [[String: Any]] = [[
            "appID": config.appID,
            "clientUser": installID,
            "type": event.name,
            "isTestMode": config.isTestMode,
            "payload": payload,
        ]]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: config.url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        // URLSession would otherwise add the user's preferred languages.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = data
        return request
    }

    /// No cookies, cache or stored credentials.
    private nonisolated static let session = URLSession(configuration: .ephemeral)

    nonisolated static func post(_ request: URLRequest) async -> Bool {
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    // MARK: - Asking

    /// Asks the one-time question if it hasn't been answered, then calls
    /// `completion` (right away when there is nothing to ask). Waits for a turn
    /// of the run loop, because an alert put up while SwiftUI is still building
    /// the launch window aborts the app (see `LibraryStore.restoreLastProject`).
    func askIfNeeded(then completion: @escaping @MainActor () -> Void) {
        guard isAvailable, consent == nil else { return completion() }
        guard !isAsking else { return }
        isAsking = true
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                self.setConsent(self.runQuestion())
                self.isAsking = false
                completion()
            }
        }
    }

    private func runQuestion() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Share anonymous usage data?"
        alert.informativeText = """
            It would help to know whether people come back to \
            \(AppEnvironment.current.appName) and which features they use.

            If you agree, the app sends things like “a video was exported” or \
            “music was added”, with the app and macOS versions and a random \
            number for this install. It never sends your videos, photos, music, \
            file names, dates or captions.

            You can change this at any time in the \(AppEnvironment.current.appName) menu. \
            Details: clipdiary.app/privacy
            """
        alert.addButton(withTitle: "Share")
        alert.addButton(withTitle: "Don’t Share")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
