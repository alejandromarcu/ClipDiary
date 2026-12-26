import Foundation
import AVFoundation
import CoreGraphics
import AppKit
import QuartzCore

enum ExportError: LocalizedError {
    case noClips
    case noVideoTrack(String)
    /// `underlying` is the system error behind it, when there is one.
    case sessionFailed(String, underlying: Error? = nil)

    var errorDescription: String? {
        switch self {
        case .noClips: return "There are no clips to export."
        case .noVideoTrack(let name): return "No video track found in \(name)."
        case .sessionFailed(let reason, _): return "Export failed: \(reason)"
        }
    }
}

/// One stretch of the stitched timeline that shows a date stamp (and optional
/// caption). `fadeIn/OutSeconds` make the stamp fade in step with its clip's
/// transition (and the project ending fade for the last clip).
struct DateOverlay {
    let timeRange: CMTimeRange
    let text: String
    let caption: String
    var fadeInSeconds: Double = 0
    var fadeOutSeconds: Double = 0
}

/// A pre-rendered image (a Cover or Ending card) spliced onto the start or end
/// of a render for `seconds`. Carries no date stamp of its own, but may fade in
/// from / out to black via its `transition`.
struct Bookend {
    let image: CGImage
    let seconds: Double
    var transition = SegmentTransition()
}

/// A stitched month ready to play or export. Photo clips live as rendered
/// MP4 segments in `tempDir`, so the composition is only valid until
/// `cleanUp()` is called — the previewer owns it while the player is open.
struct MonthComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    /// Volume ramp that fades the audio out at the end, or nil when the
    /// project has no ending fade. Both the export session and the preview
    /// player apply it (it can't be baked into the composition itself).
    let audioMix: AVMutableAudioMix?
    /// Date stamps for clips with the overlay enabled. The export burns
    /// them in via Core Animation; the preview window draws them itself
    /// (the animation tool only works with export sessions, not AVPlayer).
    let dateOverlays: [DateOverlay]
    /// Clips left out because their media couldn't be read, in play order.
    let skippedClips: [SkippedClip]
    let tempDir: URL

    func cleanUp() {
        try? FileManager.default.removeItem(at: tempDir)
    }
}

/// How far along `Exporter.exportMovie` is.
enum ExportProgress {
    case saving(Double)
    /// The render failed; testing each video alone to find the culprits.
    case checkingClips(Double)
}

struct Exporter {

    /// Opaque black for the letterbox area behind each segment. Set explicitly
    /// on every instruction: relying on the default background makes the bars
    /// flash green while a segment's opacity ramps (fade in/out).
    private static let letterboxColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)

    /// Stitches the trimmed clips (in order) into a single MP4 at `outputURL`.
    /// Every clip is aspect-fit into `renderSize` (letterboxed if needed).
    ///
    /// Clips whose media can't be read are left out and returned, so one bad
    /// file doesn't cost the user the whole video. Some only fail while
    /// rendering, and AVFoundation doesn't say which clip it choked on — so
    /// when the render fails, each video is exported alone to find the
    /// culprits, and the movie is rendered once more without them. Throws an
    /// `ExportFailure` when that doesn't explain the failure or leaves nothing.
    static func exportMovie(
        clips: [Clip],
        store: LibraryStore,
        outputURL: URL,
        renderSize: CGSize,
        fadeInSeconds: Double? = nil,
        fadeOutSeconds: Double? = nil,
        creationDate: Date? = nil,
        leading: Bookend? = nil,
        trailing: Bookend? = nil,
        progress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> [SkippedClip] {
        func render(skipping known: [SkippedClip]) async throws -> [SkippedClip] {
            let built = try await buildComposition(
                clips: clips, store: store, renderSize: renderSize,
                fadeInSeconds: fadeInSeconds, fadeOutSeconds: fadeOutSeconds,
                leading: leading, trailing: trailing, skipping: known
            )
            defer { built.cleanUp() }
            do {
                try await runSession(built, outputURL: outputURL, renderSize: renderSize,
                                     creationDate: creationDate) { progress(.saving($0)) }
            } catch {
                try Task.checkCancellation()
                throw RenderError(underlying: error, skipped: built.skippedClips)
            }
            return built.skippedClips
        }

        let skipped: [SkippedClip]
        do {
            do {
                skipped = try await render(skipping: [])
            } catch let first as RenderError {
                // A full disk is no clip's fault.
                if ErrorDetails.isOutOfSpace(first.underlying) { throw first.underlying }
                let known = Set(first.skipped.map(\.id))
                let candidates = clips.filter { !known.contains($0.id) }
                let bad = try await findUnrenderableClips(
                    in: candidates, store: store, renderSize: renderSize
                ) { progress(.checkingClips($0)) }
                guard !bad.isEmpty, bad.count < candidates.count else {
                    throw ExportFailure(details: ErrorDetails(first.underlying),
                                        skipped: first.skipped + bad, testedClips: true)
                }
                progress(.saving(0))
                do {
                    skipped = try await render(skipping: first.skipped + bad)
                } catch let second as RenderError {
                    throw ExportFailure(details: ErrorDetails(second.underlying),
                                        skipped: second.skipped, testedClips: true)
                }
            }
        } catch let error where !(error is CancellationError || error is ExportFailure) {
            try Task.checkCancellation()
            throw ExportFailure(details: ErrorDetails(error))
        }
        progress(.saving(1))

        // AVAssetExportSession stamps the movie/track header atoms with the
        // wall-clock export time, which is what tools (and Photos) report as
        // the "Create Date" — `session.metadata` can't override it. So rewrite
        // those atoms in the finished file to the requested capture date.
        if let creationDate { stampHeaderDates(in: outputURL, to: creationDate) }
        return skipped
    }

    /// The final render (not the composition build) failed.
    private struct RenderError: Error {
        let underlying: Error
        /// What the build had already left out.
        let skipped: [SkippedClip]
    }

    /// Runs the export session for a built composition, polling `progress`.
    private static func runSession(
        _ built: MonthComposition,
        outputURL: URL,
        renderSize: CGSize,
        creationDate: Date? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        guard let session = AVAssetExportSession(
            asset: built.composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw ExportError.sessionFailed("Could not create export session.") }

        try? FileManager.default.removeItem(at: outputURL)
        session.outputURL = outputURL
        session.outputFileType = .mp4
        if !built.dateOverlays.isEmpty {
            built.videoComposition.animationTool = makeDateOverlayTool(
                overlays: built.dateOverlays, renderSize: renderSize
            )
        }
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        if let creationDate { session.metadata = creationMetadata(for: creationDate) }

        // Poll progress while exporting.
        let poller = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        // Cancelling the surrounding task (the Cancel Export button) aborts the
        // session mid-render instead of letting it run to completion.
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        poller.cancel()

        if session.status == .cancelled { throw CancellationError() }
        if session.status != .completed {
            throw ExportError.sessionFailed(
                session.error?.localizedDescription ?? "Unknown error.",
                underlying: session.error
            )
        }
    }

    /// Exports each video on its own, exactly as the movie would render it but
    /// without music (a bad song must not be blamed on the clips under it), and
    /// returns the ones that fail. Photos and cards are skipped: their segments
    /// were already written, and so checked, by the composition build.
    private static func findUnrenderableClips(
        in clips: [Clip],
        store: LibraryStore,
        renderSize: CGSize,
        progress: (Double) -> Void
    ) async throws -> [SkippedClip] {
        let videos = clips.filter { $0.kind == .video }
        let probeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipDiaryProbe-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: probeURL) }

        var bad: [SkippedClip] = []
        for (index, clip) in videos.enumerated() {
            try Task.checkCancellation()
            progress(Double(index) / Double(videos.count))
            do {
                let built = try await buildComposition(
                    clips: [clip], store: store, renderSize: renderSize, includeMusic: false
                )
                defer { built.cleanUp() }
                try await runSession(built, outputURL: probeURL, renderSize: renderSize)
            } catch ExportError.noClips {
                continue   // trimmed to nothing: never part of the movie
            } catch {
                try Task.checkCancellation()
                if ErrorDetails.isOutOfSpace(error) { throw error }
                bad.append(await SkippedClip(clip: clip, url: store.fileURL(for: clip), error: error))
            }
        }
        return bad
    }

    /// Builds the month composition without exporting it, for in-app preview
    /// (the same composition the export path uses). The caller must call
    /// `cleanUp()` on the result when done with it. `buildProgress` reports the
    /// fraction of clips processed (photo segments are rendered in this pass,
    /// which is what makes a build take a while) so the preview window can show
    /// a progress bar instead of a blank frame.
    ///
    /// A clip whose media can't be read is left out and listed in the result's
    /// `skippedClips`, along with the ones in `skipping` (already known to be
    /// bad); it throws only when no clip is left.
    static func buildComposition(
        clips: [Clip],
        store: LibraryStore,
        renderSize: CGSize,
        fadeInSeconds: Double? = nil,
        fadeOutSeconds: Double? = nil,
        leading: Bookend? = nil,
        trailing: Bookend? = nil,
        skipping: [SkippedClip] = [],
        includeMusic: Bool = true,
        buildProgress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> MonthComposition {
        guard !clips.isEmpty else { throw ExportError.noClips }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ExportError.sessionFailed("Could not create video track.") }
        let audioTrack = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var instructions: [AVMutableVideoCompositionInstruction] = []
        var overlays: [DateOverlay] = []
        var cursor = CMTime.zero
        // Each clip's placed timeline range, so an overlaid audio track can be
        // positioned by its start clip and span to its end clip's segment.
        var segmentByClipID: [UUID: CMTimeRange] = [:]
        // The first inserted **clip's** layer + timeline range (never the cover
        // card, which is handled before the loop), so a first-clip fade-in can
        // ramp exactly the opening clip.
        var firstClipLayer: AVMutableVideoCompositionLayerInstruction?
        var firstClipSegment: CMTimeRange?
        // True when that opening clip already fades itself in, so the fade-in
        // below doesn't ramp the same segment a second time.
        var firstClipFadedIn = false
        // The last successfully inserted clip's layer + timeline range, so an
        // ending fade can ramp exactly that segment (never an earlier one).
        var lastLayer: AVMutableVideoCompositionLayerInstruction?
        var lastSegment: CMTimeRange?
        // True when the last inserted segment already faded itself to black (an
        // ending card with its own fade-out), so the ending-fade below
        // doesn't ramp the same segment a second time.
        var lastSegmentFadedOut = false
        let knownBad = Dictionary(skipping.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var skipped: [SkippedClip] = []
        // Whether any clip contributed audio (an all-photos month has none, so
        // there's nothing for the ending fade's volume ramp to act on).
        var insertedAudio = false
        // One set of input parameters collects every per-clip and ending volume
        // ramp; the mix is only attached if at least one ramp was added.
        let audioParams = audioTrack.map { AVMutableAudioMixInputParameters(track: $0) }
        var audioMixUsed = false
        // Each audio clip's volume envelope, collected during the loop and
        // applied at the end (after the ending fade is known). Every segment is
        // covered by an explicit ramp so AVFoundation never *interpolates* a
        // clip's level toward its neighbour's — bare `setVolume` points smear
        // into each other (a 0% clip ends up merely quiet, not silent).
        var audioSegments: [(start: CMTime, duration: CMTime,
                             volume: Float, fadeIn: Double, fadeOut: Double)] = []

        // Collect clip file URLs (and, for card clips, a freshly rendered card
        // image) on the main actor before doing AV work. A card clip has no file
        // — its image comes from the current card document, so editing a card
        // changes the next render.
        let items: [(clip: Clip, url: URL, cardImage: CGImage?)] = await MainActor.run {
            clips.map { clip in
                let cardImage = clip.cardID.flatMap { id in
                    store.cards.first(where: { $0.id == id })
                        .flatMap { store.renderCardImage($0, size: renderSize) }
                }
                return (clip, store.fileURL(for: clip), cardImage)
            }
        }

        // Audio tracks are positioned over the **whole project's** render order
        // (date then createdAt), not just the clips in this render — so a song
        // that started on an earlier day/month keeps playing into the rendered
        // window (a single-day "Preview Day" included). The layout's resolved
        // placements are the same spans the Soundtrack lane draws — stale
        // references repaired, overlapping spans clamped — so what renders is
        // exactly what the lane showed; the AV pass below maps each span's
        // overlap onto this render's local timeline. Durations come from clip
        // metadata (no asset loads), mirroring how each segment is laid out
        // (photos floored to 0.5s).
        struct AudioPlacement {
            let url: URL
            let audibleStartGlobal: Double
            let spanEndGlobal: Double
            let track: AudioTrack
        }
        let (audioPlacements, globalStartByID): ([AudioPlacement], [UUID: Double]) = await MainActor.run {
            let layout = store.timelineLayout()
            let placements = (includeMusic ? layout.tracks : [])
                .filter { $0.end > $0.start }   // a fully-covered span plays nothing
                .map { AudioPlacement(url: store.audioURL(for: $0.track),
                                      audibleStartGlobal: $0.start,
                                      spanEndGlobal: $0.end,
                                      track: $0.track) }
            return (placements, layout.startByID)
        }

        // Photos are rendered into short video segments in a temp folder,
        // then stitched exactly like videos.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipDiaryExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: tempDir) } }

        // Splices a Cover/Ending card image in as a full-frame segment (no date
        // stamp), sharing the clip loop's aspect-fit + last-segment tracking so
        // a trailing card naturally becomes what the ending fade ramps.
        func insertBookend(_ bookend: Bookend, name: String) async throws {
            let url = try await writeImageSegment(
                image: bookend.image, seconds: bookend.seconds,
                renderSize: renderSize, in: tempDir, name: name
            )
            let asset = AVURLAsset(url: url)
            guard let srcVideo = try await asset.loadTracks(withMediaType: .video).first else {
                throw ExportError.noVideoTrack(name)
            }
            let range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
            guard range.duration > .zero else { return }
            try videoTrack.insertTimeRange(range, of: srcVideo, at: cursor)

            let naturalSize = try await srcVideo.load(.naturalSize)
            let preferred = try await srcVideo.load(.preferredTransform)
            let transform = Self.aspectFitTransform(
                naturalSize: naturalSize, preferred: preferred, renderSize: renderSize
            )
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
            layer.setTransform(transform, at: cursor)

            // Card fades to/from black (cards are silent, so no audio ramp).
            let (_, fadeOut) = Self.applyOpacityFades(
                bookend.transition, to: layer, start: cursor, duration: range.duration
            )

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: cursor, duration: range.duration)
            instruction.backgroundColor = Self.letterboxColor
            instruction.layerInstructions = [layer]
            instructions.append(instruction)
            lastLayer = layer
            lastSegment = instruction.timeRange
            lastSegmentFadedOut = fadeOut > 0
            cursor = cursor + range.duration
        }

        if let leading { try await insertBookend(leading, name: "cover") }

        for (index, (clip, url, cardImage)) in items.enumerated() {
            // Bail out between clips when the export was cancelled — photo
            // segments are rendered here, before the session even starts.
            try Task.checkCancellation()
            buildProgress(Double(index) / Double(items.count))

            // A card clip whose card was deleted has nothing to render — skip it
            // rather than fail the whole export.
            if clip.isCard && cardImage == nil { continue }

            if let bad = knownBad[clip.id] {
                skipped.append(bad)
                continue
            }

            // Everything that can fail on a bad file happens here, with the
            // insert last, so a skipped clip leaves no trace in the composition.
            let range: CMTimeRange
            let srcAudio: AVAssetTrack?
            let naturalSize: CGSize
            let preferred: CGAffineTransform
            do {
                let assetURL: URL
                if clip.kind == .photo {
                    assetURL = try await renderPhotoSegment(
                        clip: clip, photoURL: url, cardImage: cardImage,
                        renderSize: renderSize, in: tempDir, index: index
                    )
                } else {
                    assetURL = url
                }

                let asset = AVURLAsset(url: assetURL)
                guard let srcVideo = try await asset.loadTracks(withMediaType: .video).first else {
                    throw ExportError.noVideoTrack(clip.fileName)
                }
                if clip.kind == .photo {
                    // The rendered segment is exactly the chosen display duration.
                    range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
                } else {
                    let inTime = CMTime(seconds: clip.inSeconds, preferredTimescale: 600)
                    let outTime = CMTime(seconds: clip.outSeconds, preferredTimescale: 600)
                    range = CMTimeRange(start: inTime, end: outTime)
                }
                guard range.duration > .zero else { continue }

                srcAudio = try await asset.loadTracks(withMediaType: .audio).first
                naturalSize = try await srcVideo.load(.naturalSize)
                preferred = try await srcVideo.load(.preferredTransform)
                try videoTrack.insertTimeRange(range, of: srcVideo, at: cursor)
            } catch {
                try Task.checkCancellation()
                // A full disk (photo segments are written here) is no clip's fault.
                if ErrorDetails.isOutOfSpace(error) { throw error }
                skipped.append(await SkippedClip(clip: clip, url: url, error: error))
                continue
            }

            var clipHasAudio = false
            if let audioTrack, let srcAudio {
                try? audioTrack.insertTimeRange(range, of: srcAudio, at: cursor)
                insertedAudio = true
                clipHasAudio = true
            }

            // Aspect-fit transform for this segment. Videos can carry a crop
            // (zoom into a sub-rectangle); photos and cards already baked any
            // crop into their rendered image, so the segment is fit whole.
            let transform = Self.aspectFitTransform(
                naturalSize: naturalSize, preferred: preferred, renderSize: renderSize,
                crop: clip.kind == .video ? clip.crop : nil
            )

            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
            layer.setTransform(transform, at: cursor)
            // The transform only zooms the crop to fit the frame. Where the
            // crop's shape differs from the render's, the rest of the video
            // would show in the letterbox bars — so mask the layer to it too.
            if clip.kind == .video, let crop = clip.crop, !crop.isFull {
                layer.setCropRectangle(
                    Self.sourceCropRectangle(naturalSize: naturalSize,
                                             preferred: preferred, crop: crop),
                    at: cursor
                )
            }

            // Per-clip fade in/out: opacity on the picture, volume on its audio.
            let (fadeIn, fadeOut) = Self.applyOpacityFades(
                clip.transition, to: layer, start: cursor, duration: range.duration
            )
            let volume = Float(max(0, clip.volume))
            if clipHasAudio {
                audioSegments.append((start: cursor, duration: range.duration,
                                      volume: volume, fadeIn: fadeIn, fadeOut: fadeOut))
                // A non-default level (or any fade) needs the mix attached.
                if volume != 1 || fadeIn > 0 || fadeOut > 0 { audioMixUsed = true }
            }

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: cursor, duration: range.duration)
            instruction.backgroundColor = Self.letterboxColor
            instruction.layerInstructions = [layer]
            instructions.append(instruction)
            segmentByClipID[clip.id] = instruction.timeRange
            if firstClipLayer == nil {
                firstClipLayer = layer
                firstClipSegment = instruction.timeRange
                firstClipFadedIn = fadeIn > 0
            }
            lastLayer = layer
            lastSegment = instruction.timeRange
            lastSegmentFadedOut = fadeOut > 0

            if clip.showsDateOverlay || !clip.caption.isEmpty {
                overlays.append(DateOverlay(
                    timeRange: CMTimeRange(start: cursor, duration: range.duration),
                    text: clip.showsDateOverlay ? DateStamp.text(for: clip.date) : "",
                    caption: clip.caption,
                    fadeInSeconds: fadeIn,
                    fadeOutSeconds: fadeOut
                ))
            }

            cursor = cursor + range.duration
        }

        buildProgress(1)
        // Without this, a cover or ending card alone would pass for a video.
        if segmentByClipID.isEmpty, let first = skipped.first {
            throw ExportFailure(details: first.error, skipped: skipped)
        }
        if let trailing { try await insertBookend(trailing, name: "ending") }

        guard cursor > .zero else { throw ExportError.noClips }

        // An export session refuses a composition with an empty audio track
        // (-11838 "Operation Stopped"), so silent clips alone need it gone.
        if let audioTrack, audioTrack.segments.isEmpty { composition.removeTrack(audioTrack) }
        let totalDuration = cursor

        // The render's edge fades, recorded (in local seconds) when the fade
        // blocks below actually apply them, so the overlaid-music pass — which
        // runs after — can ramp the music together with the picture. Only the
        // render's own edges duck the music; a clip fading mid-video doesn't.
        var musicRampIn: (start: Double, end: Double)?
        var musicRampOut: (start: Double, end: Double)?

        // Soften every *internal* clip boundary with a short audio dip, the way
        // 1SE does: the picture still cuts hard, but each clip's audio ramps down
        // to silence over its last ~0.06s and up from silence over its first
        // ~0.06s wherever it abuts another segment, so the splice never clicks or
        // jumps in level. (Measured against a real 1SE export, whose audio dips
        // ~0.06s either side of each cut.) A segment that starts the whole
        // timeline gets no head dip and one that ends it gets no tail dip — those
        // edges belong to the per-period bookend fades. Folded in with `max` so a
        // longer explicit clip/bookend fade always wins.
        let boundaryAudioFade = 0.06
        for i in audioSegments.indices {
            let seg = audioSegments[i]
            let segEnd = (seg.start + seg.duration).seconds
            let perSide = min(boundaryAudioFade, seg.duration.seconds / 2)
            if seg.start.seconds > 0.001, perSide > audioSegments[i].fadeIn {
                audioSegments[i].fadeIn = perSide
                audioMixUsed = true
            }
            if segEnd < totalDuration.seconds - 0.001, perSide > audioSegments[i].fadeOut {
                audioSegments[i].fadeOut = perSide
                audioMixUsed = true
            }
        }

        // Optional first-clip fade-in from black (when there's no cover card):
        // ramp the opening clip's opacity up from zero (the composition behind
        // it is black) and fade its audio + date stamp in over the first stretch
        // — unless that clip already fades itself in (its own fade-in wins).
        if let fadeInSeconds, fadeInSeconds > 0,
           !firstClipFadedIn,
           let firstClipLayer, let firstClipSegment {
            let fadeSeconds = min(fadeInSeconds, firstClipSegment.duration.seconds)
            if fadeSeconds > 0 {
                let fadeDuration = CMTime(seconds: fadeSeconds, preferredTimescale: 600)
                let range = CMTimeRange(start: firstClipSegment.start, duration: fadeDuration)
                firstClipLayer.setOpacityRamp(fromStartOpacity: 0, toEndOpacity: 1, timeRange: range)
                musicRampIn = (firstClipSegment.start.seconds,
                               firstClipSegment.start.seconds + fadeSeconds)
                // Fold the audio fade into the opening audio clip's envelope, but
                // only when that clip actually starts the video (a leading silent
                // photo means there's no audio in the fade region to ramp).
                if insertedAudio, let first = audioSegments.indices.first {
                    let segStart = audioSegments[first].start.seconds
                    if abs(segStart - firstClipSegment.start.seconds) < 0.001 {
                        audioSegments[first].fadeIn = max(audioSegments[first].fadeIn, fadeSeconds)
                        audioMixUsed = true
                    }
                }
                // Fade the opening segment's date stamp in with it, if it has one.
                if let idx = overlays.firstIndex(where: { $0.timeRange.start == firstClipSegment.start }) {
                    overlays[idx].fadeInSeconds = max(overlays[idx].fadeInSeconds, fadeSeconds)
                }
            }
        }

        // Optional last-clip fade-out to black (when there's no ending card):
        // ramp the last segment's opacity (the composition behind it is black)
        // and its audio volume to zero over the final stretch — but only when
        // that segment didn't already fade itself (a clip/ending card with its
        // own fade-out wins).
        if let fadeOutSeconds, fadeOutSeconds > 0,
           !lastSegmentFadedOut,
           let lastLayer, let lastSegment {
            let fadeSeconds = min(fadeOutSeconds, lastSegment.duration.seconds)
            if fadeSeconds > 0 {
                let fadeDuration = CMTime(seconds: fadeSeconds, preferredTimescale: 600)
                let range = CMTimeRange(start: totalDuration - fadeDuration, duration: fadeDuration)
                lastLayer.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0, timeRange: range)
                musicRampOut = (totalDuration.seconds - fadeSeconds, totalDuration.seconds)
                // Fold the audio fade into the last audio clip's envelope (so it
                // ramps from that clip's own level to 0), but only when that clip
                // actually runs to the end — a trailing silent photo/card means
                // there's no audio in the fade region to ramp.
                if insertedAudio, let last = audioSegments.indices.last {
                    let segEnd = (audioSegments[last].start + audioSegments[last].duration).seconds
                    if abs(segEnd - totalDuration.seconds) < 0.001 {
                        audioSegments[last].fadeOut = max(audioSegments[last].fadeOut, fadeSeconds)
                        audioMixUsed = true
                    }
                }
                // Fade the last segment's date stamp with it, if it has one.
                if let idx = overlays.firstIndex(where: { $0.timeRange.start == lastSegment.start }) {
                    overlays[idx].fadeOutSeconds = fadeSeconds
                }
            }
        }

        // Overlaid audio tracks. Each song lays its file onto *its own*
        // composition audio track, so it mixes with the clips' own audio and
        // keeps playing over silent photo segments. Positions come from the
        // project-wide global timeline (the placements above): the rendered
        // clips are grouped into globally-contiguous **runs** — a plain range
        // render is one run; a clip that failed to insert leaves a gap that
        // splits it — and each run maps global→local time with its own
        // constant `k`. A song is inserted once per overlapping run, so a
        // track that started before the window is picked up mid-file, and one
        // spanning a skipped clip cuts out and resumes mid-file, exactly like
        // the picture skips it. Played once — a file shorter than its span
        // leaves a silent tail.
        struct MusicRun {
            var g0: Double      // global seconds spanned by the run's clips
            var g1: Double
            var local0: CMTime  // the run's actual placed range, exact
            var local1: CMTime
            var k: Double { local0.seconds - g0 }   // localTime ≈ globalTime + k
        }
        let renderedSegs = segmentByClipID
            .compactMap { id, seg in globalStartByID[id].map { (gs: $0, seg: seg) } }
            .sorted { $0.seg.start < $1.seg.start }
        var runs: [MusicRun] = []
        for e in renderedSegs {
            // Same order globally and locally (both date-then-createdAt), so a
            // run continues while each clip starts where the previous one ended
            // on the global timeline. The tolerance absorbs frame-level
            // rounding; photos floor at 0.5s so any dropped photo reads as a
            // gap, and only a filtered-out video trimmed under 0.2s would merge
            // two runs (shifting the music by that hair — harmless).
            if !runs.isEmpty, abs(e.gs - runs[runs.count - 1].g1) < 0.2 {
                runs[runs.count - 1].g1 = e.gs + e.seg.duration.seconds
                runs[runs.count - 1].local1 = e.seg.end
            } else {
                runs.append(MusicRun(g0: e.gs, g1: e.gs + e.seg.duration.seconds,
                                     local0: e.seg.start, local1: e.seg.end))
            }
        }

        // Each rendered clip's music level over its placed (local) range,
        // ascending — every song fragment is shaped by the clips it covers.
        let levelByID = Dictionary(clips.map { ($0.id, $0.musicLevel.gain) },
                                   uniquingKeysWith: { a, _ in a })
        let levelSegments = segmentByClipID
            .compactMap { id, seg in
                levelByID[id].map { MusicLevelCurve.Segment(start: seg.start.seconds,
                                                             end: seg.end.seconds, value: $0) }
            }
            .sorted { $0.start < $1.start }

        var musicParams: [AVMutableAudioMixInputParameters] = []
        func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        for p in audioPlacements {
            // Cheap span test before touching the file, so a render doesn't
            // open every song in the project just to find most play nowhere
            // near it. (The file-length cap below only ever *shortens* a span,
            // so this can't drop a track that would have played.)
            let overlapping = runs.filter { p.audibleStartGlobal < $0.g1 && p.spanEndGlobal > $0.g0 }
            guard !overlapping.isEmpty else { continue }

            // The trim-in point: the file is picked up mid-way at its audible
            // start (the Soundtrack trim bar, or a legacy negative offset — a
            // positive delay is already in the placement).
            let sourceStartBase = p.track.fileInPoint
            let asset = AVURLAsset(url: p.url)
            guard let srcAudio = try? await asset.loadTracks(withMediaType: .audio).first,
                  let fileDuration = try? await asset.load(.duration) else { continue }
            // Play once: cap the audible span to where the file runs out.
            let audibleGlobalEnd = min(p.spanEndGlobal,
                                       p.audibleStartGlobal + (fileDuration.seconds - sourceStartBase))

            // One composition track per song, created on its first fragment.
            // Fragments can't collide: each is clamped inside its own run's
            // local range, and those ranges never overlap.
            var musicTrack: AVMutableCompositionTrack?
            var params: AVMutableAudioMixInputParameters?
            for run in overlapping {
                let oStart = max(p.audibleStartGlobal, run.g0)
                let oEnd = min(audibleGlobalEnd, run.g1)
                guard oEnd > oStart else { continue }
                // File position at the fragment start (mid-file if the song
                // began before this run).
                let fileStart = sourceStartBase + (oStart - p.audibleStartGlobal)

                // Map to local time, then clamp to the run's *actual* placed
                // range: the global layout uses Double durations while the
                // video track is stitched from CMTime segments, so the two
                // drift by up to a frame per clip. Unclamped, a fragment could
                // land a few ms past the last video instruction, leaving the
                // composition's tail uncovered — an AVVideoComposition that
                // doesn't span the whole composition is invalid: the picture
                // goes black (audio still plays) in preview, and export fails.
                let startCM = max(run.local0, cm(oStart + run.k))
                guard startCM < run.local1 else { continue }
                let durationCM = min(cm(oEnd - oStart), run.local1 - startCM)
                guard durationCM > .zero else { continue }

                if musicTrack == nil {
                    guard let t = composition.addMutableTrack(
                        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
                    ) else { break }
                    musicTrack = t
                    params = AVMutableAudioMixInputParameters(track: t)
                }
                guard let musicTrack, let params else { continue }
                do {
                    try musicTrack.insertTimeRange(
                        CMTimeRange(start: cm(fileStart), duration: durationCM),
                        of: srcAudio, at: startCM)
                } catch { continue }

                // Volume envelope per fragment. The track's own fades apply
                // only at its true start/end (never at a mid-song cut), and the
                // render's edge fades — recorded above — ramp any fragment they
                // overlap so the music follows the picture in and out. On top,
                // each covered clip's music level ducks it.
                var fadeIn = p.track.transition.hasFadeIn && abs(oStart - p.audibleStartGlobal) < 0.001
                    ? p.track.transition.fadeInSeconds : 0
                var fadeOut = p.track.transition.hasFadeOut && abs(oEnd - audibleGlobalEnd) < 0.001
                    ? p.track.transition.fadeOutSeconds : 0
                let fragStart = startCM.seconds
                let fragEnd = (startCM + durationCM).seconds
                if let r = musicRampIn, fragStart < r.end { fadeIn = max(fadeIn, r.end - fragStart) }
                if let r = musicRampOut, fragEnd > r.start { fadeOut = max(fadeOut, fragEnd - r.start) }
                let levels = MusicLevelCurve(segments: levelSegments.filter {
                    $0.start < fragEnd && $0.end > fragStart
                })
                Self.applyMusicEnvelope(
                    volume: Float(max(0, p.track.volume)), fadeIn: fadeIn, fadeOut: fadeOut,
                    levels: levels, to: params, start: startCM, duration: durationCM
                )
            }
            if let params { musicParams.append(params) }
        }

        // Apply every audio clip's volume envelope as contiguous ramps. Done
        // here (not in the loop) so the ending fade above is already folded in.
        // Default-level clips get a flat 1→1 ramp too: that anchor is what stops
        // a neighbour's level from interpolating across the segment boundary.
        if audioMixUsed, let audioParams {
            for seg in audioSegments {
                Self.applyVolumeEnvelope(
                    volume: seg.volume, fadeIn: seg.fadeIn, fadeOut: seg.fadeOut,
                    to: audioParams, start: seg.start, duration: seg.duration
                )
            }
        }

        // The clips' own audio track (when its level/dips need a mix) plus an
        // envelope for every placed song (each fragment fully covered by ramps,
        // like the clip segments, so levels never interpolate across gaps).
        var mixParams: [AVMutableAudioMixInputParameters] = []
        if audioMixUsed, let audioParams { mixParams.append(audioParams) }
        mixParams.append(contentsOf: musicParams)
        var audioMix: AVMutableAudioMix?
        if !mixParams.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = mixParams
            audioMix = mix
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = instructions
        // Pin the output to Rec. 709. Without an explicit color space the
        // compositor's intermediate blending (during an opacity ramp) mishandles
        // the black background and tints the letterbox bars green.
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2

        succeeded = true
        return MonthComposition(
            composition: composition,
            videoComposition: videoComposition,
            audioMix: audioMix,
            dateOverlays: overlays,
            skippedClips: skipped,
            tempDir: tempDir
        )
    }

    // MARK: - Metadata

    /// Metadata items stamping `date` as the movie's creation date, written in
    /// both the cross-format common space and the QuickTime space (the latter
    /// is what Finder/Photos surface as "Date Created" for an .mp4).
    private static func creationMetadata(for date: Date) -> [AVMetadataItem] {
        let iso = ISO8601DateFormatter().string(from: date)
        func item(_ identifier: AVMetadataIdentifier) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = iso as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        return [
            item(.commonIdentifierCreationDate),
            item(.quickTimeMetadataCreationDate),
        ]
    }

    /// Rewrites the creation/modification timestamps in the `mvhd`, `tkhd` and
    /// `mdhd` header atoms (the ones reported as "Create Date") to `date`. The
    /// wall-clock components of `date` are stored verbatim (QuickTime's 1904
    /// epoch, no timezone shift) so a reader shows the same local time the user
    /// chose, matching camera conventions. Best-effort: failures are ignored.
    private static func stampHeaderDates(in url: URL, to date: Date) {
        guard var data = try? Data(contentsOf: url) else { return }
        // QuickTime counts seconds from 1904-01-01; store the wall clock as-is
        // (treat the local time as if it were the stored epoch).
        let epochOffset: TimeInterval = 2_082_844_800
        let tzOffset = TimeInterval(TimeZone.current.secondsFromGMT(for: date))
        let seconds = UInt64(date.timeIntervalSince1970 + tzOffset + epochOffset)
        patchAtoms(&data, range: data.startIndex..<data.endIndex, seconds: seconds)
        try? data.write(to: url, options: .atomic)
    }

    /// Recursively walks the QuickTime atom tree in `range`, descending into
    /// the container atoms that hold headers and patching each header's dates.
    private static func patchAtoms(_ data: inout Data, range: Range<Int>, seconds: UInt64) {
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            let size32 = readUInt32(data, at: offset)
            let type = atomType(data, at: offset + 4)
            var headerSize = 8
            var atomSize = Int(size32)
            if size32 == 1 {                       // 64-bit extended size
                atomSize = Int(readUInt64(data, at: offset + 8))
                headerSize = 16
            } else if size32 == 0 {                // extends to end of parent
                atomSize = range.upperBound - offset
            }
            guard atomSize >= headerSize, offset + atomSize <= range.upperBound else { break }
            let body = offset + headerSize
            switch type {
            case "moov", "trak", "mdia":
                patchAtoms(&data, range: body..<(offset + atomSize), seconds: seconds)
            case "mvhd", "tkhd", "mdhd":
                patchHeaderDates(&data, at: body, seconds: seconds)
            default:
                break
            }
            offset += atomSize
        }
    }

    /// Patches creation + modification times in a `*hd` atom body, which begins
    /// with a 1-byte version (0 → 32-bit times, 1 → 64-bit) + 3 flag bytes.
    private static func patchHeaderDates(_ data: inout Data, at body: Int, seconds: UInt64) {
        guard body + 4 <= data.endIndex else { return }
        if data[body] == 1 {
            guard body + 4 + 16 <= data.endIndex else { return }
            writeUInt64(&data, at: body + 4, value: seconds)
            writeUInt64(&data, at: body + 12, value: seconds)
        } else {
            guard body + 4 + 8 <= data.endIndex else { return }
            let secs32 = UInt32(truncatingIfNeeded: seconds)
            writeUInt32(&data, at: body + 4, value: secs32)
            writeUInt32(&data, at: body + 8, value: secs32)
        }
    }

    private static func readUInt32(_ data: Data, at i: Int) -> UInt32 {
        (UInt32(data[i]) << 24) | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8) | UInt32(data[i + 3])
    }

    private static func readUInt64(_ data: Data, at i: Int) -> UInt64 {
        var v: UInt64 = 0
        for k in 0..<8 { v = (v << 8) | UInt64(data[i + k]) }
        return v
    }

    private static func writeUInt32(_ data: inout Data, at i: Int, value: UInt32) {
        for k in 0..<4 { data[i + k] = UInt8((value >> (8 * (3 - k))) & 0xff) }
    }

    private static func writeUInt64(_ data: inout Data, at i: Int, value: UInt64) {
        for k in 0..<8 { data[i + k] = UInt8((value >> (8 * (7 - k))) & 0xff) }
    }

    private static func atomType(_ data: Data, at i: Int) -> String {
        String(bytes: data[i..<(i + 4)], encoding: .ascii) ?? ""
    }

    // MARK: - Date stamps

    /// Core Animation overlay that burns each clip's date stamp into the
    /// bottom-left corner during export, 1SE-style.
    private static func makeDateOverlayTool(
        overlays: [DateOverlay], renderSize: CGSize
    ) -> AVVideoCompositionCoreAnimationTool {
        let frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = frame
        let parentLayer = CALayer()
        parentLayer.frame = frame
        parentLayer.addSublayer(videoLayer)

        let base = min(renderSize.width, renderSize.height)
        let fontSize = base * DateStamp.fontFraction
        let leftMargin = base * DateStamp.leftMarginFraction
        let bottomMargin = base * DateStamp.bottomMarginFraction

        let lineHeight = fontSize * 1.4
        let lineGap = fontSize * 0.15

        for overlay in overlays {
            let beginTime = max(overlay.timeRange.start.seconds, AVCoreAnimationBeginTimeAtZero)
            let duration = overlay.timeRange.duration.seconds

            // Opacity keyframe for this clip's stamp: fade up from 0, hold at 1,
            // fade down to 0 — matching the clip's transition (and the project
            // ending fade for the last clip). No fades collapses to a constant 1.
            let fi = duration > 0 ? min(max(overlay.fadeInSeconds / duration, 0), 1) : 0
            let fo = duration > 0 ? min(max(overlay.fadeOutSeconds / duration, 0), 1) : 0
            var points: [(t: Double, v: Double)] = [(0, fi > 0 ? 0 : 1)]
            if fi > 0 { points.append((fi, 1)) }
            if fo > 0 {
                let foStart = 1 - fo
                if foStart > points.last!.t { points.append((foStart, 1)) }
                points.append((1, 0))
            } else {
                points.append((1, 1))
            }
            let opacityValues = points.map { NSNumber(value: $0.v) }
            let opacityKeyTimes = points.map { NSNumber(value: $0.t) }

            func makeTextLayer(text: String, y: CGFloat, size: CGFloat) -> CATextLayer {
                let layer = CATextLayer()
                layer.string = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .bold),
                    .kern: size * DateStamp.trackingFraction,
                    .foregroundColor: NSColor.white,
                ])
                layer.alignmentMode = .left
                layer.contentsScale = 2
                // The animation tool's coordinate space has a bottom-left origin.
                layer.frame = CGRect(
                    x: leftMargin, y: y,
                    width: renderSize.width - leftMargin, height: lineHeight
                )
                layer.shadowColor = CGColor(gray: 0, alpha: 1)
                layer.shadowOpacity = 0.6
                layer.shadowRadius = size * 0.06
                layer.shadowOffset = .zero

                // Visible only during the clip's segment, following the opacity
                // keyframe computed above (beginTime 0 means "now" to Core
                // Animation, hence AVCoreAnimationBeginTimeAtZero).
                layer.opacity = 0
                let anim = CAKeyframeAnimation(keyPath: "opacity")
                anim.values = opacityValues
                anim.keyTimes = opacityKeyTimes
                anim.calculationMode = .linear
                anim.beginTime = beginTime
                anim.duration = duration
                anim.fillMode = .removed
                anim.isRemovedOnCompletion = false
                layer.add(anim, forKey: "visible")
                return layer
            }

            if !overlay.text.isEmpty {
                parentLayer.addSublayer(makeTextLayer(text: overlay.text, y: bottomMargin, size: fontSize))
            }
            if !overlay.caption.isEmpty {
                let captionY = bottomMargin + lineHeight + lineGap
                parentLayer.addSublayer(makeTextLayer(
                    text: overlay.caption, y: captionY,
                    size: fontSize * DateStamp.captionFontScale))
            }
        }

        return AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parentLayer
        )
    }

    // MARK: - Aspect fit

    /// The transform that aspect-fits a source track (honoring its
    /// `preferredTransform`, e.g. rotated iPhone video) centered into
    /// `renderSize`, letterboxing as needed. Shared by every stitched segment.
    ///
    /// With a `crop` (oriented top-left unit coords), only that sub-rectangle of
    /// the frame is fit into the render — i.e. the clip is zoomed/panned to the
    /// crop. The video composition's transform space is top-left origin (y down),
    /// matching the crop coords, so the crop maps straight across. With no crop
    /// (or a full one) this reduces exactly to the whole-frame aspect fit.
    static func aspectFitTransform(
        naturalSize: CGSize, preferred: CGAffineTransform, renderSize: CGSize,
        crop: CropRect? = nil
    ) -> CGAffineTransform {
        let orientedRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let orientedSize = CGSize(width: abs(orientedRect.width), height: abs(orientedRect.height))
        let crop = crop ?? .full
        // The fit-and-center target is the crop sub-rectangle, expressed in the
        // oriented frame's own (top-left) coordinate space.
        let cropOriginX = orientedRect.minX + crop.x * orientedSize.width
        let cropOriginY = orientedRect.minY + crop.y * orientedSize.height
        let cropWidth = crop.width * orientedSize.width
        let cropHeight = crop.height * orientedSize.height
        let scale = min(renderSize.width / cropWidth,
                        renderSize.height / cropHeight)
        let scaledSize = CGSize(width: cropWidth * scale, height: cropHeight * scale)
        let tx = (renderSize.width - scaledSize.width) / 2 - cropOriginX * scale
        let ty = (renderSize.height - scaledSize.height) / 2 - cropOriginY * scale
        var transform = preferred
        transform = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        transform = transform.concatenating(CGAffineTransform(translationX: tx, y: ty))
        return transform
    }

    /// A video crop in the space `setCropRectangle` takes: the source track's
    /// own untransformed (before `preferredTransform`), top-left pixel grid.
    /// The crop's unit coords are relative to the *oriented* frame, so its
    /// rect there maps back through the inverse transform. Snapped outward to
    /// whole pixels — the compositor truncates a fractional rect, which leaves
    /// a black sliver along the edge the crop fills — and kept in the frame.
    static func sourceCropRectangle(
        naturalSize: CGSize, preferred: CGAffineTransform, crop: CropRect
    ) -> CGRect {
        let orientedRect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let oriented = CGRect(
            x: orientedRect.minX + crop.x * orientedRect.width,
            y: orientedRect.minY + crop.y * orientedRect.height,
            width: crop.width * orientedRect.width,
            height: crop.height * orientedRect.height
        )
        return oriented.applying(preferred.inverted()).integral
            .intersection(CGRect(origin: .zero, size: naturalSize))
    }

    // MARK: - Fades

    /// Applies a segment's fade in/out as opacity ramps on its layer (ramping
    /// from/to black, since the composition behind is black). Returns the fade
    /// lengths actually used (clamped so the two ramps can't overlap), so the
    /// audio and date stamp can fade over exactly the same spans.
    static func applyOpacityFades(
        _ transition: SegmentTransition,
        to layer: AVMutableVideoCompositionLayerInstruction,
        start: CMTime, duration: CMTime
    ) -> (fadeIn: Double, fadeOut: Double) {
        let dur = duration.seconds
        let fadeIn = transition.hasFadeIn ? min(transition.fadeInSeconds, dur) : 0
        if fadeIn > 0 {
            layer.setOpacityRamp(
                fromStartOpacity: 0, toEndOpacity: 1,
                timeRange: CMTimeRange(start: start,
                                       duration: CMTime(seconds: fadeIn, preferredTimescale: 600))
            )
        }
        let fadeOut = transition.hasFadeOut ? min(transition.fadeOutSeconds, dur - fadeIn) : 0
        if fadeOut > 0 {
            let s = start + CMTime(seconds: dur - fadeOut, preferredTimescale: 600)
            layer.setOpacityRamp(
                fromStartOpacity: 1, toEndOpacity: 0,
                timeRange: CMTimeRange(start: s,
                                       duration: CMTime(seconds: fadeOut, preferredTimescale: 600))
            )
        }
        return (fadeIn, fadeOut)
    }

    /// Writes a clip's whole volume envelope onto the shared audio-mix
    /// parameters as **contiguous** ramps: an optional fade-in (0→volume), a
    /// flat plateau (volume→volume) over the middle, and an optional fade-out
    /// (volume→0). Covering every instant with an explicit ramp is what keeps
    /// the level constant — a bare `setVolume` point gets linearly interpolated
    /// toward the next clip's point, so a 0% clip would only be quieter, not
    /// muted, and a 200% clip barely louder than 100%.
    static func applyVolumeEnvelope(
        volume: Float, fadeIn: Double, fadeOut: Double,
        to params: AVMutableAudioMixInputParameters,
        start: CMTime, duration: CMTime
    ) {
        let dur = duration.seconds
        func at(_ seconds: Double) -> CMTime {
            start + CMTime(seconds: seconds, preferredTimescale: 600)
        }
        // Clamp the two fades so they can't overlap within the segment.
        let fi = max(0, min(fadeIn, dur))
        let fo = max(0, min(fadeOut, dur - fi))
        if fi > 0 {
            params.setVolumeRamp(fromStartVolume: 0, toEndVolume: volume,
                                 timeRange: CMTimeRange(start: at(0), end: at(fi)))
        }
        let plateauEnd = dur - fo
        if plateauEnd > fi {
            params.setVolumeRamp(fromStartVolume: volume, toEndVolume: volume,
                                 timeRange: CMTimeRange(start: at(fi), end: at(plateauEnd)))
        }
        if fo > 0 {
            params.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0,
                                 timeRange: CMTimeRange(start: at(plateauEnd), end: at(dur)))
        }
    }

    /// A song fragment's envelope: `applyVolumeEnvelope`'s volume and fades,
    /// times the clips' music levels (`levels`, in the same local seconds).
    /// Written as contiguous ramps between every corner of the fades and the
    /// level curve (linear in between — close enough where a fade overlaps a
    /// level change), so the whole fragment is covered and no level
    /// interpolates across a gap.
    static func applyMusicEnvelope(
        volume: Float, fadeIn: Double, fadeOut: Double, levels: MusicLevelCurve,
        to params: AVMutableAudioMixInputParameters,
        start: CMTime, duration: CMTime
    ) {
        let s0 = start.seconds
        let dur = duration.seconds
        guard dur > 0 else { return }
        let fi = max(0, min(fadeIn, dur))
        let fo = max(0, min(fadeOut, dur - fi))
        func fade(_ x: Double) -> Double {
            if fi > 0, x < fi { return x / fi }
            if fo > 0, x > dur - fo { return (dur - x) / fo }
            return 1
        }
        func gain(_ x: Double) -> Float {
            volume * Float(fade(x) * levels.value(at: s0 + x))
        }
        func at(_ x: Double) -> CMTime {
            x >= dur ? start + duration : start + CMTime(seconds: x, preferredTimescale: 600)
        }
        // Corners in seconds from the fragment start, bracketed by its ends;
        // ones closer than ~a sample block apart collapse into one.
        let interior = ([fi, dur - fo] + levels.points.map { $0.t - s0 })
            .filter { $0 > 0.002 && $0 < dur - 0.002 }
            .sorted()
        var times = [0.0]
        for t in interior where t - times[times.count - 1] > 0.002 { times.append(t) }
        times.append(dur)
        for (a, b) in zip(times, times.dropFirst()) {
            params.setVolumeRamp(fromStartVolume: gain(a), toEndVolume: gain(b),
                                 timeRange: CMTimeRange(start: at(a), end: at(b)))
        }
    }

    // MARK: - Photo / image segments

    /// Renders a photo clip into a silent MP4 of the clip's display duration, at
    /// the full `renderSize` (letterboxed). A card clip passes its pre-rendered
    /// `cardImage` (already full-frame, no crop); a real photo is loaded from
    /// `photoURL` and cropped.
    private static func renderPhotoSegment(
        clip: Clip,
        photoURL: URL,
        cardImage: CGImage?,
        renderSize: CGSize,
        in directory: URL,
        index: Int
    ) async throws -> URL {
        let image: CGImage
        if let cardImage {
            image = cardImage
        } else {
            let maxPixel = Int(max(renderSize.width, renderSize.height)) * 2
            guard let oriented = loadOrientedCGImage(from: photoURL, maxPixel: maxPixel) else {
                throw ExportError.sessionFailed("The photo couldn’t be read.")
            }
            image = clip.crop.map { croppedImage(oriented, to: $0) } ?? oriented
        }
        return try await writeImageSegment(
            image: image, seconds: clip.trimmedDuration,
            renderSize: renderSize, in: directory, name: "photo-\(index)"
        )
    }

    /// Writes a still image into a silent MP4 of `seconds` (min 0.5), rendered
    /// at the full `renderSize` with the image aspect-fit and a black letterbox
    /// baked in. Shared by photo clips and Cover/Ending card segments.
    ///
    /// Filling the whole frame (rather than emitting a smaller segment the
    /// composition then letterboxes) matters for fades: the compositor would
    /// otherwise blend the partial-coverage segment against its background while
    /// the opacity ramps, tinting the bars green. A full-frame opaque segment
    /// fades cleanly to/from black.
    private static func writeImageSegment(
        image: CGImage,
        seconds: Double,
        renderSize: CGSize,
        in directory: URL,
        name: String
    ) async throws -> URL {
        // Even dimensions for H.264.
        let width = max(2, Int(renderSize.width / 2) * 2)
        let height = max(2, Int(renderSize.height / 2) * 2)

        let outputURL = directory.appendingPathComponent("\(name).mp4")
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            // Tag the segment Rec. 709 so it matches the composition's color
            // space; a mismatch is what tints the letterbox bars green on fade.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)

        guard writer.startWriting() else {
            throw ExportError.sessionFailed(
                writer.error?.localizedDescription ?? "Could not write image segment.",
                underlying: writer.error
            )
        }
        writer.startSession(atSourceTime: .zero)

        let duration = CMTime(seconds: max(0.5, seconds), preferredTimescale: 600)
        let frameDuration = CMTime(value: 1, timescale: 30)
        var times = [CMTime.zero]
        let lastFrame = duration - frameDuration
        if lastFrame > .zero { times.append(lastFrame) }

        for time in times {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard let pool = adaptor.pixelBufferPool,
                  let buffer = makePixelBuffer(from: image, pool: pool,
                                               width: width, height: height) else {
                throw ExportError.sessionFailed("Could not render image segment.")
            }
            adaptor.append(buffer, withPresentationTime: time)
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.sessionFailed(
                writer.error?.localizedDescription ?? "Could not write image segment.",
                underlying: writer.error
            )
        }
        return outputURL
    }

    private static func makePixelBuffer(
        from image: CGImage,
        pool: CVPixelBufferPool,
        width: Int,
        height: Int
    ) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        guard let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(Self.letterboxColor)
        context.fill(bounds)

        // Aspect-fit the image inside the frame, centered, leaving black bars.
        let scale = min(CGFloat(width) / CGFloat(image.width),
                        CGFloat(height) / CGFloat(image.height))
        let drawWidth = CGFloat(image.width) * scale
        let drawHeight = CGFloat(image.height) * scale
        let imageRect = CGRect(x: (CGFloat(width) - drawWidth) / 2,
                               y: (CGFloat(height) - drawHeight) / 2,
                               width: drawWidth, height: drawHeight)
        context.draw(image, in: imageRect)
        return buffer
    }
}
