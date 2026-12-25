import XCTest
@testable import ClipDiary

/// Guards the promises made in the privacy page: nothing leaves without a yes,
/// and what leaves is only what's listed.
@MainActor
final class TelemetryTests: XCTestCase {
    private let suite = "TelemetryTests"
    private var defaults: UserDefaults!
    private var sent: [URLRequest] = []
    private var delivers = true
    private var today = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        sent = []
        delivers = true
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func config(_ appID: String = "APP", namespace: String = "", test: Bool = false) -> Telemetry.Config? {
        Telemetry.Config(infoDictionary: ["ClipDiaryTelemetryAppID": appID,
                                          "ClipDiaryTelemetryNamespace": namespace],
                         isTestMode: test)
    }

    private func makeTelemetry(_ config: Telemetry.Config?) -> Telemetry {
        Telemetry(config: config, defaults: defaults, now: { self.today }) { request in
            await MainActor.run { self.sent.append(request); return self.delivers }
        }
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
        return try XCTUnwrap((json as? [[String: Any]])?.first)
    }

    func testNothingIsSentOrStoredWithoutAYes() async {
        let telemetry = makeTelemetry(config())
        await telemetry.record(.dayActive(nil))?.value
        telemetry.setConsent(false)
        await telemetry.record(.projectCreated)?.value
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(defaults.string(forKey: "telemetryInstallID"))
    }

    func testNoAppIDTurnsTelemetryOff() async {
        XCTAssertNil(config(""))
        let telemetry = makeTelemetry(nil)
        XCTAssertFalse(telemetry.isAvailable)
        telemetry.setConsent(true)
        await telemetry.record(.projectCreated)?.value
        XCTAssertTrue(sent.isEmpty)
    }

    func testTheSharedInstanceIsOffUnderTests() {
        XCTAssertFalse(Telemetry.shared.isAvailable)
    }

    func testRequestCarriesOnlyTheDocumentedFields() async throws {
        let telemetry = makeTelemetry(config(namespace: "clip", test: true))
        telemetry.setConsent(true)
        let project = Telemetry.ProjectSummary(clips: 73, sourceFolders: 2, usesMusic: true,
                                               usesCards: false, usesCaptions: false, usesCrop: true)
        await telemetry.record(.dayActive(project))?.value

        let request = try XCTUnwrap(sent.first)
        XCTAssertEqual(request.url?.absoluteString, "https://nom.telemetrydeck.com/v2/namespace/clip/")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        let event = try body(request)
        XCTAssertEqual(Set(event.keys), ["appID", "clientUser", "type", "isTestMode", "payload"])
        XCTAssertEqual(event["type"] as? String, "App.dayActive")
        XCTAssertEqual(event["isTestMode"] as? Bool, true)
        let payload = try XCTUnwrap(event["payload"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), [
            "TelemetryDeck.AppInfo.version", "TelemetryDeck.Device.operatingSystem",
            "TelemetryDeck.Device.systemMajorMinorVersion", "TelemetryDeck.Retention.distinctDaysUsed",
            "Project.clips", "Project.sourceFolders", "Project.usesMusic",
            "Project.usesCards", "Project.usesCaptions", "Project.usesCrop",
        ])
        XCTAssertEqual(payload["Project.clips"] as? String, "50-199")
    }

    func testDailyEventsAreSentOncePerDayAndDaysAreCounted() async throws {
        let telemetry = makeTelemetry(config())
        telemetry.setConsent(true)
        await telemetry.record(.dayActive(nil))?.value
        await telemetry.record(.dayActive(nil))?.value
        await telemetry.record(.clipsAdded(.sourceFolders))?.value
        await telemetry.record(.clipsAdded(.importedFiles))?.value
        await telemetry.record(.clipsAdded(.sourceFolders))?.value
        XCTAssertEqual(sent.count, 3)

        today += 24 * 3600
        await telemetry.record(.dayActive(nil))?.value
        XCTAssertEqual(sent.count, 4)
        let payload = try XCTUnwrap(try body(sent[3])["payload"] as? [String: Any])
        XCTAssertEqual(payload["TelemetryDeck.Retention.distinctDaysUsed"] as? Int, 2)
        XCTAssertEqual(try body(sent[0])["clientUser"] as? String, try body(sent[3])["clientUser"] as? String)
    }

    func testEveryExportCounts() async {
        let telemetry = makeTelemetry(config())
        telemetry.setConsent(true)
        for _ in 0..<2 {
            await telemetry.record(.videoExported(range: "month", clips: 30, usesCards: false))?.value
        }
        XCTAssertEqual(sent.count, 2)
    }

    func testAnUndeliveredDailyEventIsTriedAgain() async {
        let telemetry = makeTelemetry(config())
        telemetry.setConsent(true)
        delivers = false
        await telemetry.record(.dayActive(nil))?.value
        delivers = true
        await telemetry.record(.dayActive(nil))?.value
        await telemetry.record(.dayActive(nil))?.value
        XCTAssertEqual(sent.count, 2)
    }

    func testTurningSharingOffDeletesTheIdentifier() async throws {
        let telemetry = makeTelemetry(config())
        telemetry.setConsent(true)
        await telemetry.record(.dayActive(nil))?.value
        let first = try body(sent[0])["clientUser"] as? String
        telemetry.setConsent(false)
        XCTAssertNil(defaults.string(forKey: "telemetryInstallID"))
        XCTAssertNil(defaults.stringArray(forKey: "telemetrySentToday"))
        telemetry.setConsent(true)
        await telemetry.record(.dayActive(nil))?.value
        XCTAssertNotEqual(first, try body(sent[1])["clientUser"] as? String)
    }

    func testTheAnswerIsRemembered() {
        XCTAssertNil(makeTelemetry(config()).consent)
        makeTelemetry(config()).setConsent(false)
        XCTAssertEqual(makeTelemetry(config()).consent, false)
    }

    func testBuckets() {
        XCTAssertEqual([0, 1, 9, 10, 50, 200, 999, 1000].map(Telemetry.bucket),
                       ["0", "1-9", "1-9", "10-49", "50-199", "200-999", "200-999", "1000+"])
    }
}
