import XCTest
import AVFoundation
@testable import ClipDiary

/// A clip that can't be read is left out of the video and reported, instead of
/// failing the whole export.
@MainActor
final class ExportSkippingTests: XCTestCase {
    private var project: URL!
    private let size = CGSize(width: 320, height: 180)

    override func setUp() async throws {
        project = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportSkippingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: project.appendingPathComponent("Clips"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: project)
    }

    func testAllGoodClipsSkipNothing() async throws {
        let clips = [try await video("a.mp4"), try await video("b.mp4")]
        let (skipped, seconds) = try await export(clips)
        XCTAssertEqual(skipped, [])
        XCTAssertEqual(seconds, 2, accuracy: 0.2)
    }

    /// Not a video at all: fails while the composition is built.
    func testUnopenableClipIsSkipped() async throws {
        let bad = clip("bad.mp4")
        try Data("not a video".utf8).write(to: url("bad.mp4"))
        let clips = [try await video("a.mp4"), bad, try await video("b.mp4")]
        let (skipped, seconds) = try await export(clips)
        XCTAssertEqual(skipped.map(\.clip), [bad])
        XCTAssertEqual(seconds, 2, accuracy: 0.2)
    }

    /// Opens fine, but its frames can't be decoded: only the render fails.
    func testUndecodableClipIsFoundAndSkipped() async throws {
        let bad = try await video("bad.mp4")
        try corruptFrames(of: url("bad.mp4"))
        let tracks = try await AVURLAsset(url: url("bad.mp4")).loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1, "the file must still open for this test to mean anything")

        let clips = [try await video("a.mp4"), bad, try await video("b.mp4")]
        let (skipped, seconds) = try await export(clips)
        XCTAssertEqual(skipped.map(\.clip), [bad])
        XCTAssertEqual(seconds, 2, accuracy: 0.2)

        let text = ExportReport(skipped: skipped, rangeLabel: "Test", clipCount: 3).text
        print("REPORT\n\(text)")
        XCTAssertTrue(text.contains("bad.mp4"))
        XCTAssertTrue(text.contains("AVFoundationErrorDomain"))
    }

    func testNothingLeftIsAFailure() async throws {
        try Data("not a video".utf8).write(to: url("bad.mp4"))
        do {
            _ = try await export([clip("bad.mp4")])
            XCTFail("expected a failure")
        } catch let failure as ExportFailure {
            XCTAssertEqual(failure.skipped.count, 1)
        }
    }

    func testFullDiskIsNotAClipsFault() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800,
                              userInfo: [NSUnderlyingErrorKey: posix])
        XCTAssertTrue(ErrorDetails.isOutOfSpace(ExportError.sessionFailed("x", underlying: wrapped)))
        XCTAssertFalse(ErrorDetails.isOutOfSpace(NSError(domain: AVFoundationErrorDomain, code: -11829)))
    }

    func testDetailsKeepReasonAndUnderlyingError() {
        let error = NSError(domain: AVFoundationErrorDomain, code: -11829, userInfo: [
            NSLocalizedDescriptionKey: "Cannot Open",
            NSLocalizedFailureReasonErrorKey: "This media may be damaged.",
            NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -12848),
        ])
        let details = ErrorDetails(ExportError.sessionFailed("Cannot Open", underlying: error))
        XCTAssertEqual(details.reason, "This media may be damaged.")
        XCTAssertEqual(details.technical.count, 2)
        XCTAssertTrue(details.technical[0].contains("-11829"))
        XCTAssertTrue(details.technical[1].contains("-12848"))
    }

    // MARK: - Helpers

    private func url(_ name: String) -> URL {
        project.appendingPathComponent("Clips").appendingPathComponent(name)
    }

    private func clip(_ name: String) -> Clip {
        Clip(fileName: name, date: Date(), outSeconds: 1, durationSeconds: 1)
    }

    private func export(_ clips: [Clip]) async throws -> (skipped: [SkippedClip], seconds: Double) {
        let store = LibraryStore(unsavedProjectAt: project, clips: clips)
        let output = project.appendingPathComponent("out.mp4")
        let skipped = try await Exporter.exportMovie(
            clips: clips, store: store, outputURL: output, renderSize: size) { _ in }
        return (skipped, try await AVURLAsset(url: output).load(.duration).seconds)
    }

    /// Writes a one-second video (30 noisy frames) into the project.
    private func video(_ name: String) async throws -> Clip {
        let writer = try AVAssetWriter(outputURL: url(name), fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height),
                                kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            arc4random_buf(CVPixelBufferGetBaseAddress(pixels),
                           CVPixelBufferGetBytesPerRow(pixels) * Int(size.height))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 30, timescale: 30))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return clip(name)
    }

    /// Zeroes the media data but leaves the headers alone.
    private func corruptFrames(of url: URL) throws {
        var data = try Data(contentsOf: url)
        func integer(at start: Int, bytes: Int) -> Int {
            data[start..<start + bytes].reduce(0) { $0 << 8 | Int($1) }
        }
        var offset = 0
        while offset + 16 <= data.count {
            // A length of 1 means the real one is 64-bit, after the type.
            var length = integer(at: offset, bytes: 4)
            if length == 1 { length = integer(at: offset + 8, bytes: 8) }
            let end = length == 0 ? data.count : offset + length
            guard length == 0 || length >= 8, end <= data.count else { break }
            if data[offset + 4..<offset + 8] == Data("mdat".utf8) {
                data.replaceSubrange(offset + 16..<end, with: Data(count: end - offset - 16))
                try data.write(to: url)
                return
            }
            offset = end
        }
        XCTFail("no mdat atom found")
    }
}
