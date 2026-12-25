import Foundation
import CoreGraphics

/// Whether a clip is a video file or a still photo.
enum ClipKind: String, Codable {
    case video, photo
}

/// The Cover/Ending cards (and their fades) chosen for one render period in the
/// Create Video window. Stored per period (keyed by `RenderRange.periodKey`) so
/// each month/year/custom span remembers its own bookends — selecting a card
/// for "2025" doesn't carry over to "May 2026".
struct BookendSettings: Codable, Equatable {
    /// The card shown at the very start of the rendered video, or nil for none.
    var coverCardID: UUID? = nil
    /// The card shown at the very end of the rendered video, or nil for none.
    var endingCardID: UUID? = nil
    /// Fade in/out for the cover and ending cards (the cards carry none).
    var coverTransition = SegmentTransition()
    var endingTransition = SegmentTransition()
    /// How long the cover / ending card is shown, in seconds. Cards no longer
    /// carry a duration, so it's set here per period (only used when the
    /// matching card is non-nil).
    var coverDurationSeconds: Double = Card.defaultDisplaySeconds
    var endingDurationSeconds: Double = Card.defaultDisplaySeconds
    /// With **no cover card**, fade the first clip in from black over this many
    /// seconds at the start of the video (0 = no fade). Ignored when a cover
    /// card is set — the card's own fade opens the video instead.
    var firstClipFadeInSeconds: Double = 0
    /// With **no ending card**, fade the last clip out to black over this many
    /// seconds at the end of the video (0 = no fade). Ignored when an ending
    /// card is set.
    var lastClipFadeOutSeconds: Double = 0

    /// True when nothing is configured — no cards and no fades. Such an entry is
    /// dropped rather than stored so the period map stays sparse.
    var isDefault: Bool {
        coverCardID == nil && endingCardID == nil
            && coverTransition.isEmpty && endingTransition.isEmpty
            && firstClipFadeInSeconds == 0 && lastClipFadeOutSeconds == 0
    }

    init() {}

    // Decoded field-by-field with `decodeIfPresent` so entries written before a
    // field existed (and future additions) load without migration.
    enum CodingKeys: String, CodingKey {
        case coverCardID, endingCardID, coverTransition, endingTransition,
             coverDurationSeconds, endingDurationSeconds,
             firstClipFadeInSeconds, lastClipFadeOutSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        coverCardID = try c.decodeIfPresent(UUID.self, forKey: .coverCardID)
        endingCardID = try c.decodeIfPresent(UUID.self, forKey: .endingCardID)
        coverTransition = try c.decodeIfPresent(SegmentTransition.self, forKey: .coverTransition) ?? SegmentTransition()
        endingTransition = try c.decodeIfPresent(SegmentTransition.self, forKey: .endingTransition) ?? SegmentTransition()
        coverDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .coverDurationSeconds) ?? Card.defaultDisplaySeconds
        endingDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .endingDurationSeconds) ?? Card.defaultDisplaySeconds
        firstClipFadeInSeconds = try c.decodeIfPresent(Double.self, forKey: .firstClipFadeInSeconds) ?? 0
        lastClipFadeOutSeconds = try c.decodeIfPresent(Double.self, forKey: .lastClipFadeOutSeconds) ?? 0
    }
}

/// Per-project render preferences, persisted next to the clips in
/// `settings.json`. Every field has a default and decodes with
/// `decodeIfPresent`, so projects created before settings existed (no file) —
/// and any future option added here — load cleanly with no migration.
struct ProjectSettings: Codable, Equatable {
    /// The month video's aspect/size, used for both Preview and Export.
    var orientation: Orientation = .landscape
    /// The time range last chosen in the Create Video window, remembered per
    /// project. `nil` means "never changed" — the window then defaults to the
    /// current month, which keeps following the calendar instead of sticking.
    var renderRange: RenderRange? = nil
    /// Cover/Ending cards (and their fades) remembered **per render period**,
    /// keyed by `RenderRange.periodKey`. Picking a cover for "2025" and then
    /// switching the Create Video window to "May 2026" shows that period's own
    /// (initially empty) bookends; switching back restores 2025's. Use
    /// `bookends(for:)` / `setBookends(_:for:)` rather than touching this map.
    var bookendsByPeriod: [String: BookendSettings] = [:]
    /// The display duration last used for a photo, so the next photo reviewed
    /// defaults to it instead of always restarting at the standard default.
    var lastPhotoDuration: Double = LibraryStore.defaultPhotoDuration
    /// The calendar month last shown for this project, so reopening it returns
    /// to that month instead of the current one. `nil` → never navigated.
    var lastViewedMonth: Date? = nil

    /// The Cover/Ending bookends saved for `range`'s period (defaults if none).
    func bookends(for range: RenderRange) -> BookendSettings {
        bookendsByPeriod[range.periodKey] ?? BookendSettings()
    }

    /// Remember `bookends` for `range`'s period; a default (empty) value drops
    /// the entry so the map only holds periods the user actually configured.
    mutating func setBookends(_ bookends: BookendSettings, for range: RenderRange) {
        if bookends.isDefault {
            bookendsByPeriod[range.periodKey] = nil
        } else {
            bookendsByPeriod[range.periodKey] = bookends
        }
    }

    enum Orientation: String, Codable, CaseIterable, Identifiable {
        case portrait, landscape
        var id: String { rawValue }
        var label: String {
            self == .portrait ? "Portrait (1080×1920)" : "Landscape (1920×1080)"
        }
        /// Just the orientation word, for compact read-only mentions (the
        /// Create Video sheet's footnote).
        var shortLabel: String {
            self == .portrait ? "Portrait" : "Landscape"
        }
        var size: CGSize {
            self == .portrait ? CGSize(width: 1080, height: 1920)
                              : CGSize(width: 1920, height: 1080)
        }
    }

    init() {}

    enum CodingKeys: String, CodingKey {
        case orientation, renderRange,
             bookendsByPeriod, lastPhotoDuration, lastViewedMonth
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orientation = try c.decodeIfPresent(Orientation.self, forKey: .orientation) ?? .landscape
        renderRange = try c.decodeIfPresent(RenderRange.self, forKey: .renderRange)
        bookendsByPeriod = try c.decodeIfPresent([String: BookendSettings].self, forKey: .bookendsByPeriod) ?? [:]
        lastPhotoDuration = try c.decodeIfPresent(Double.self, forKey: .lastPhotoDuration) ?? LibraryStore.defaultPhotoDuration
        lastViewedMonth = try c.decodeIfPresent(Date.self, forKey: .lastViewedMonth)
    }
}

/// A span of calendar days rendered into one video — a specific month, a
/// specific year, the whole project, or an explicit start…end. Chosen in the
/// Create Video window and used by both Preview and Export. Persists in
/// `settings.json` and rides along as the Preview window's value, so it stays
/// `Codable`/`Hashable` (both synthesized for enums with associated values).
enum RenderRange: Codable, Hashable {
    case month(Date)
    case year(Date)
    case all
    case custom(start: Date, end: Date)

    /// Whether `date`'s calendar day falls within the range (inclusive ends).
    func contains(_ date: Date) -> Bool {
        switch self {
        case .month(let anchor):
            return date.isSameMonth(as: anchor)
        case .year(let anchor):
            let cal = Calendar.current
            return cal.component(.year, from: date) == cal.component(.year, from: anchor)
        case .all:
            return true
        case .custom(let start, let end):
            let day = date.dayKey
            return day >= start.dayKey && day <= end.dayKey
        }
    }

    /// Which kind of range this is, without its dates (usage statistics).
    var kindName: String {
        switch self {
        case .month: return "month"
        case .year: return "year"
        case .all: return "all"
        case .custom: return "custom"
        }
    }

    /// Human-readable label for titles and summaries, e.g. "June 2026", "2026",
    /// "All clips", "Jan 1, 2026 – Mar 31, 2026".
    var label: String {
        switch self {
        case .month(let anchor):
            return anchor.formatted(.dateTime.month(.wide).year())
        case .year(let anchor):
            return String(Calendar.current.component(.year, from: anchor))
        case .all:
            return "All clips"
        case .custom(let start, let end):
            let s = start.formatted(date: .abbreviated, time: .omitted)
            // A single-day range (e.g. the day editor's Preview Day) reads as
            // one date, not "Jun 14, 2026 – Jun 14, 2026".
            guard start.dayKey != end.dayKey else { return s }
            let e = end.formatted(date: .abbreviated, time: .omitted)
            return "\(s) – \(e)"
        }
    }

    /// Filename-safe version of `label` for the export's default save name.
    var fileNameLabel: String {
        switch self {
        case .month, .year:
            return label
        case .all:
            return "All"
        case .custom(let start, let end):
            let s = Self.fileDateFormatter.string(from: start)
            guard start.dayKey != end.dayKey else { return s }
            return "\(s)–\(Self.fileDateFormatter.string(from: end))"
        }
    }

    /// The capture date stamped into an exported file's metadata: the last day
    /// of the period at 11:59 pm (e.g. March 2026 → Mar 31, 2026 23:59). For
    /// `.all`, there's no fixed period end, so the last day that has a clip is
    /// used instead. Returns nil when there's nothing to anchor on.
    func exportCreationDate(clips: [Clip]) -> Date? {
        let cal = Calendar.current
        let endDay: Date?
        switch self {
        case .month(let anchor):
            if let dayRange = cal.range(of: .day, in: .month, for: anchor) {
                var comps = cal.dateComponents([.year, .month], from: anchor)
                comps.day = dayRange.count
                endDay = cal.date(from: comps)
            } else {
                endDay = nil
            }
        case .year(let anchor):
            var comps = cal.dateComponents([.year], from: anchor)
            comps.month = 12
            comps.day = 31
            endDay = cal.date(from: comps)
        case .custom(_, let end):
            endDay = end
        case .all:
            endDay = clips.map(\.date).max()
        }
        guard let day = endDay else { return nil }
        return cal.date(bySettingHour: 23, minute: 59, second: 0, of: day)
    }

    /// A canonical string identifying the *period* (not the exact anchor date),
    /// so any `.month` anchored anywhere in June 2025 keys the same as another.
    /// Used to remember per-period Cover/Ending bookends in `ProjectSettings`.
    var periodKey: String {
        let cal = Calendar.current
        switch self {
        case .month(let anchor):
            let c = cal.dateComponents([.year, .month], from: anchor)
            return String(format: "month:%04d-%02d", c.year ?? 0, c.month ?? 0)
        case .year(let anchor):
            return "year:\(cal.component(.year, from: anchor))"
        case .all:
            return "all"
        case .custom(let start, let end):
            return "custom:\(Self.fileDateFormatter.string(from: start.dayKey))..\(Self.fileDateFormatter.string(from: end.dayKey))"
        }
    }

    /// Reconstructs a range from a `periodKey` (the inverse of `periodKey`), so a
    /// stored bookend key can be shown with its human `label`. Returns nil for an
    /// unrecognized key.
    init?(periodKey key: String) {
        let cal = Calendar.current
        if key == "all" {
            self = .all
        } else if key.hasPrefix("month:") {
            let parts = key.dropFirst("month:".count).split(separator: "-")
            guard parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]),
                  let date = cal.date(from: DateComponents(year: y, month: m, day: 1))
            else { return nil }
            self = .month(date)
        } else if key.hasPrefix("year:") {
            guard let y = Int(key.dropFirst("year:".count)),
                  let date = cal.date(from: DateComponents(year: y, month: 1, day: 1))
            else { return nil }
            self = .year(date)
        } else if key.hasPrefix("custom:") {
            let parts = key.dropFirst("custom:".count).components(separatedBy: "..")
            guard parts.count == 2,
                  let start = Self.fileDateFormatter.date(from: parts[0]),
                  let end = Self.fileDateFormatter.date(from: parts[1])
            else { return nil }
            self = .custom(start: start, end: end)
        } else {
            return nil
        }
    }

    /// The representative date a range hangs off — its month/year, the start of
    /// a custom range, or today for `.all`. Used to seed the picker controls.
    var anchorDate: Date {
        switch self {
        case .month(let anchor), .year(let anchor): return anchor
        case .all: return Date()
        case .custom(let start, _): return start
        }
    }

    /// The same range with its year replaced (month and year cases only).
    func withYear(_ year: Int) -> RenderRange {
        let cal = Calendar.current
        switch self {
        case .month(let anchor):
            var comps = cal.dateComponents([.year, .month], from: anchor)
            comps.year = year
            return .month(cal.date(from: comps) ?? anchor)
        case .year(let anchor):
            var comps = cal.dateComponents([.year], from: anchor)
            comps.year = year
            return .year(cal.date(from: comps) ?? anchor)
        default:
            return self
        }
    }

    /// The same range with its month replaced (month case only).
    func withMonth(_ month: Int) -> RenderRange {
        guard case .month(let anchor) = self else { return self }
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month], from: anchor)
        comps.month = month
        return .month(cal.date(from: comps) ?? anchor)
    }

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

/// Crop rectangle in unit image coordinates (origin top-left, values 0…1).
struct CropRect: Codable, Equatable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = CropRect(x: 0, y: 0, width: 1, height: 1)
    var isFull: Bool { self == .full }
}

/// A music/audio track laid over the rendered video, attached to a **start
/// clip** (`Clip.audio`). Its file is copied into the project's `Audio/`
/// subfolder. It mixes with the underlying clips' own audio and plays alone over
/// silent photos. It can play over just its start clip, or span following clips
/// (in render order) until a later clip caps it. Played once — when the file is
/// shorter than the span, the tail is silent (no loop).
struct AudioTrack: Codable, Equatable, Hashable {
    var id: UUID = UUID()
    /// File name inside the project's `Audio/` subfolder (we copy imports there).
    var fileName: String
    /// The song's display name, defaulting to the picked file's name without its
    /// extension (e.g. "Summer Song"), shown in place of the generated `fileName`
    /// and editable in the Soundtrack window. Empty → fall back to `fileName`
    /// (tracks made before this field carry no display name).
    var displayName: String = ""
    /// Where the audio starts relative to the start clip's beginning, in
    /// seconds. **Positive** delays it (silence over the clip's first `offset`
    /// seconds); **negative** means the file is already `|offset|` seconds in
    /// when the clip begins (skip into the file). The file's t=0 is placed on the
    /// timeline at `startClipStart + offsetSeconds`.
    var offsetSeconds: Double = 0
    /// Where the track stops, in the project's global render order
    /// (`date` then `createdAt`):
    /// - `== ` the start clip's id → plays only over the start clip;
    /// - `nil` → open-ended: plays forward until the file ends or the render ends;
    /// - any other clip's id → plays through that clip's segment, then stops.
    /// A stale reference — the end clip deleted, or re-dated before the start
    /// clip — collapses the span to the start clip at render
    /// (`TimelineLayout.audibleSpan`), so the track neither silently swallows
    /// the rest of the timeline nor vanishes from the Soundtrack lane.
    var endClipID: UUID? = nil
    /// Where inside the **end clip** the audio stops, in seconds from that clip's
    /// start. `nil` → it plays through the end clip's full segment. Set by the
    /// Soundtrack timeline so an end can
    /// fall mid-clip — letting a drag keep the song's exact length instead of
    /// snapping to a clip boundary. Ignored when `endClipID` is nil; clamped to
    /// the end clip's current length at render (a re-trim can shorten the clip
    /// after this was measured).
    var endWithinSeconds: Double? = nil
    /// Trim into the audio file, in seconds: how much of the file's head is
    /// cut, i.e. the file time heard at the track's audible start (0 = the
    /// song plays from its top). Set by the Soundtrack inspector's trim bar.
    /// This picks *which part of the file* plays; `offsetSeconds` picks
    /// *where on the timeline* it starts — the two together let a song start
    /// mid-clip AND mid-file. Tracks from before this field express the same
    /// idea as a negative `offsetSeconds`; read `fileInPoint`, which folds
    /// both together.
    var fileStartSeconds: Double = 0
    /// The track's own playback level, 1.0 = 100% (0 mutes, up to 4.0 = 400%),
    /// mirroring `Clip.volume`.
    var volume: Double = 1.0
    /// Optional fade in / out of the audio itself.
    var transition = SegmentTransition()
    /// The audio file's full length in seconds, measured once when the file is
    /// copied into `Audio/` (the copy is never modified afterwards). Lets the
    /// main-actor store cap a track's span by where the song actually runs out
    /// without opening the asset (`activeAudio(over:)`, the lane before its
    /// async duration load lands). `nil` = unknown (tracks from before this
    /// field, or the measurement failed) — consumers then skip the cap, as
    /// before.
    var fileDurationSeconds: Double? = nil

    /// What to show in the UI: the original name when known, else the stored file.
    var label: String { displayName.isEmpty ? fileName : displayName }

    /// The effective trim-in point: `fileStartSeconds` plus the legacy
    /// negative-offset skip. Every consumer that maps span time → file time
    /// (exporter, previews, the Soundtrack lane and trim bar) starts the file
    /// here at the audible start.
    var fileInPoint: Double { fileStartSeconds + max(0, -offsetSeconds) }

    enum CodingKeys: String, CodingKey {
        case id, fileName, displayName, offsetSeconds, endClipID, endWithinSeconds,
             fileStartSeconds, volume, transition, fileDurationSeconds
    }
}

extension AudioTrack {
    // Declared in an extension so the compiler still synthesizes the memberwise
    // init (the pattern `Clip` uses below). Every field decoded with
    // `decodeIfPresent` so a track stored before a field existed (e.g.
    // `displayName`) loads without migration.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fileName = try c.decode(String.self, forKey: .fileName)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        offsetSeconds = try c.decodeIfPresent(Double.self, forKey: .offsetSeconds) ?? 0
        endClipID = try c.decodeIfPresent(UUID.self, forKey: .endClipID)
        endWithinSeconds = try c.decodeIfPresent(Double.self, forKey: .endWithinSeconds)
        fileStartSeconds = try c.decodeIfPresent(Double.self, forKey: .fileStartSeconds) ?? 0
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0
        transition = try c.decodeIfPresent(SegmentTransition.self, forKey: .transition) ?? SegmentTransition()
        fileDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .fileDurationSeconds)
    }
}

/// How loud the soundtrack (any `AudioTrack` playing over it) is while a clip
/// is on screen — so one song can run across many clips yet duck under a video
/// whose own sound matters. Applied on top of the track's own volume. New
/// videos start at `.off` (their sound usually is the point), photos and cards
/// at `.full`; clips stored before this field decode as `.full`.
enum MusicLevel: String, Codable, CaseIterable, Identifiable {
    case off, low, medium, full

    var id: Self { self }

    /// Linear gain on the music. Low/Medium sit well under full (≈ −16 / −8 dB)
    /// because songs are mastered much louder than phone-video audio.
    var gain: Double {
        switch self {
        case .off: 0
        case .low: 0.15
        case .medium: 0.4
        case .full: 1
        }
    }

    var label: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .full: "Full"
        }
    }

    var symbol: String {
        switch self {
        case .off: "speaker.slash.fill"
        case .low: "speaker.wave.1.fill"
        case .medium: "speaker.wave.2.fill"
        case .full: "speaker.wave.3.fill"
        }
    }

    /// Height of this level on the Soundtrack lane's level line, 0…1 — evenly
    /// spaced steps, since the control is four steps rather than a fader.
    var displayHeight: Double {
        switch self {
        case .off: 0
        case .low: 1.0 / 3
        case .medium: 2.0 / 3
        case .full: 1
        }
    }
}

/// The music level across a run of consecutive clips as a piecewise-linear
/// curve: flat at each clip's value, with a short ramp wherever it changes.
/// The ramp sits inside the **louder** clip — the music dips before a quieter
/// clip begins and comes back up only after it ends — so a clip set to Off is
/// silent for its whole length. Shared by the exporter (gains, local seconds)
/// and the Soundtrack lane (heights, global seconds) so both shape it alike.
struct MusicLevelCurve {
    struct Segment {
        var start: Double
        var end: Double
        var value: Double
    }

    /// How long a level change takes, at most (capped to half the louder clip
    /// so ramps at both of its ends never overlap).
    static let rampSeconds = 0.4

    /// The curve's corners, ascending in time; linear in between.
    let points: [(t: Double, value: Double)]

    /// `segments` must be contiguous and ascending (a run of clips).
    init(segments: [Segment]) {
        var pts: [(t: Double, value: Double)] = []
        for (i, s) in segments.enumerated() {
            let ramp = min(Self.rampSeconds, (s.end - s.start) / 2)
            let prev = i > 0 ? segments[i - 1].value : nil
            let next = i + 1 < segments.count ? segments[i + 1].value : nil
            // Rising into this clip: start at the quieter neighbour's level.
            if let prev, prev < s.value {
                pts.append((s.start, prev))
                pts.append((s.start + ramp, s.value))
            } else {
                pts.append((s.start, s.value))
            }
            // Falling out of it: reach the next clip's level at the boundary.
            if let next, next < s.value {
                pts.append((s.end - ramp, s.value))
                pts.append((s.end, next))
            } else {
                pts.append((s.end, s.value))
            }
        }
        points = pts
    }

    /// True when every clip sits at `value` (no dips to draw or render).
    func isFlat(at value: Double) -> Bool {
        points.allSatisfy { abs($0.value - value) < 0.0001 }
    }

    /// The level at time `t`, held flat beyond either end.
    func value(at t: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if t <= first.t { return first.value }
        if t >= last.t { return last.value }
        // First corner at or after t (binary search — a long song can cross
        // hundreds of clips).
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        let b = points[lo], a = points[max(0, lo - 1)]
        guard b.t - a.t > 1e-9 else { return b.value }
        return a.value + (b.value - a.value) * (t - a.t) / (b.t - a.t)
    }
}

/// One video clip or photo assigned to a calendar day.
struct Clip: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    /// File name inside the app's library folder (we copy imports there).
    var fileName: String
    /// The calendar day this clip represents.
    var date: Date
    /// Trim in-point, in seconds from the start of the file.
    var inSeconds: Double = 0
    /// Trim out-point, in seconds from the start of the file.
    var outSeconds: Double
    /// Full duration of the source file, in seconds.
    var durationSeconds: Double
    /// The sole sort key among a day's clips. Set to "now" at creation so new
    /// clips land last, but reassigned by the day editor's drag-to-reorder
    /// (`LibraryStore.reorderClips`) when the user wants a non-chronological
    /// order for nicer transitions.
    var createdAt: Date = Date()
    /// Video file or still photo. For photos, durationSeconds/outSeconds hold
    /// the chosen display duration and inSeconds is 0.
    var kind: ClipKind = .video
    /// Normalized crop (nil = whole frame), in oriented top-left unit coords,
    /// of any shape. Photos crop the rendered still; for videos the same crop
    /// applies to every frame, fit into the render (letterboxed if its shape
    /// differs) with the rest of the frame masked off.
    var crop: CropRect? = nil
    /// When set, this `.photo` clip is a **live reference** to a designed card
    /// (matched by id in `LibraryStore.cards`): it has no media file in `Clips/`
    /// — the card is rendered fresh from its current document for thumbnails,
    /// preview and export, so editing the card updates the placement. Its
    /// display duration stays per-placement (in outSeconds/durationSeconds).
    var cardID: UUID? = nil
    /// Whether the month render burns this clip's date into the bottom-left
    /// corner. Off by default for 1SE imports, whose frames already carry a
    /// stamp; also handy off for cover photos.
    var showsDateOverlay: Bool = true
    /// Optional short caption rendered above the date stamp in the month video,
    /// e.g. "first time skating". Empty string means no caption.
    var caption: String = ""
    /// Path of the source-folder file this clip was picked from, if any.
    /// Several clips may share one source (and one copied media file), e.g.
    /// two segments cut from the same long video.
    var sourcePath: String? = nil
    /// Lowercase-hex SHA-256 of the copied media file's bytes, recorded when the
    /// clip is created. Lets the project be reconstructed if `Clips/` is lost:
    /// source files can be re-found by content even after renames/moves, since
    /// `sourcePath` (and file names) aren't reliable. nil for clips made before
    /// this field existed.
    var sourceHash: String? = nil
    /// Byte size of that media file — a near-free pre-filter and sanity check
    /// when matching `sourceHash` against source files. nil pre-this-field.
    var sourceBytes: Int64? = nil
    /// Optional fade in/out applied to this clip's segment in the rendered
    /// video. Edited in the day editor and review window.
    var transition = SegmentTransition()
    /// Playback level for this clip's audio in the rendered video, 1.0 = 100%.
    /// 0 mutes; values above 1 boost the volume (the editor caps it at 4.0 =
    /// 400%). Videos only — photos are silent, so it's ignored for them.
    var volume: Double = 1.0
    /// An optional music/audio track attached to this clip as its **start**.
    /// It mixes with the clips' own audio and can span following clips — see
    /// `AudioTrack`. nil = no overlaid audio.
    var audio: AudioTrack? = nil
    /// How loud the soundtrack plays over this clip — whichever track covers
    /// it, started here or earlier. Creation sites pass `.off` for videos;
    /// photos, cards and clips stored before this field keep `.full`.
    var musicLevel: MusicLevel = .full

    var trimmedDuration: Double { max(0, outSeconds - inSeconds) }

    /// True when this clip is a live reference to a designed card (no media file).
    var isCard: Bool { cardID != nil }

    /// Changes when the frame a thumbnail shows would change: the clip's
    /// identity, its trim in-point (videos) or its crop (photos). Views use
    /// it as a task id to regenerate thumbnails; the store uses it to drop
    /// stale cache entries on update.
    var thumbnailKey: String {
        let cropKey = crop.map { "\($0.x),\($0.y),\($0.width),\($0.height)" } ?? "full"
        return "\(id.uuidString)|\(inSeconds)|\(cropKey)"
    }

    enum CodingKeys: String, CodingKey {
        case id, fileName, date, inSeconds, outSeconds, durationSeconds, createdAt,
             kind, crop, cardID, showsDateOverlay, caption, sourcePath,
             sourceHash, sourceBytes, transition, volume, audio, musicLevel
    }
}

extension Clip {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileName = try container.decode(String.self, forKey: .fileName)
        date = try container.decode(Date.self, forKey: .date)
        inSeconds = try container.decode(Double.self, forKey: .inSeconds)
        outSeconds = try container.decode(Double.self, forKey: .outSeconds)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        kind = try container.decodeIfPresent(ClipKind.self, forKey: .kind) ?? .video
        crop = try container.decodeIfPresent(CropRect.self, forKey: .crop)
        cardID = try container.decodeIfPresent(UUID.self, forKey: .cardID)
        showsDateOverlay = try container.decodeIfPresent(Bool.self, forKey: .showsDateOverlay) ?? true
        caption = try container.decodeIfPresent(String.self, forKey: .caption) ?? ""
        sourcePath = try container.decodeIfPresent(String.self, forKey: .sourcePath)
        sourceHash = try container.decodeIfPresent(String.self, forKey: .sourceHash)
        sourceBytes = try container.decodeIfPresent(Int64.self, forKey: .sourceBytes)
        transition = try container.decodeIfPresent(SegmentTransition.self, forKey: .transition) ?? SegmentTransition()
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0
        audio = try container.decodeIfPresent(AudioTrack.self, forKey: .audio)
        musicLevel = try container.decodeIfPresent(MusicLevel.self, forKey: .musicLevel) ?? .full
    }
}

/// An audio track playing over a clip that it didn't start on — the owning
/// (start) clip paired with its track. Identified by the track so the editors'
/// music bar (`ClipMusicLane`) can list several. Returned by
/// `LibraryStore.activeAudio(over:)`.
struct ActiveAudioRef: Identifiable {
    let track: AudioTrack
    let startClip: Clip
    var id: UUID { track.id }
}

/// The 1SE-style date stamp rendered into the bottom-left corner of the
/// month video. Sizes are fractions of the render's smaller side so the
/// export and the in-app preview agree.
enum DateStamp {
    static let fontFraction: CGFloat = 0.053
    static let leftMarginFraction: CGFloat = 0.070
    static let bottomMarginFraction: CGFloat = 0.07
    /// Letter-spacing as a fraction of the font size (1SE tracks the stamp out).
    static let trackingFraction: CGFloat = 0.08
    /// The caption renders a bit smaller than the date stamp (≈22% smaller).
    static let captionFontScale: CGFloat = 0.78

    /// e.g. "MAR 03 2026", matching the stamp 1SE burns into its exports.
    static func text(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM dd yyyy"
        return formatter.string(from: date).uppercased()
    }
}

/// What a calendar day has waiting in the project's source folders: the count
/// and combined length of its videos, plus its photo count. Shown as a hint on
/// each day cell whether or not clips have been picked yet.
struct DayAvailability {
    var videoCount = 0
    var videoDuration = 0.0
    var photoCount = 0

    var isEmpty: Bool { videoCount == 0 && photoCount == 0 }
}

extension Date {
    /// Start of the calendar day, used as the canonical key for a day.
    var dayKey: Date { Calendar.current.startOfDay(for: self) }

    func isSameDay(as other: Date) -> Bool {
        Calendar.current.isDate(self, inSameDayAs: other)
    }

    func isSameMonth(as other: Date) -> Bool {
        let cal = Calendar.current
        return cal.component(.year, from: self) == cal.component(.year, from: other)
            && cal.component(.month, from: self) == cal.component(.month, from: other)
    }
}

func formatTime(_ seconds: Double) -> String {
    // Round to centiseconds before splitting, so 59.997 shows as
    // "1:00.00" rather than "0:60.00".
    let centiseconds = Int((max(0, seconds) * 100).rounded())
    let m = centiseconds / 6000
    let s = Double(centiseconds % 6000) / 100
    return String(format: "%d:%05.2f", m, s)
}

/// Coarse `m:ss` length (no fractional seconds) for at-a-glance totals like
/// a calendar day's available footage; totals of an hour or more read as
/// `h:mm:ss` instead of an unbounded minute count.
func formatDurationShort(_ seconds: Double) -> String {
    let total = Int(max(0, seconds).rounded())
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}
