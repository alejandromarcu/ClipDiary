import SwiftUI
import AVFoundation

/// What went wrong, in two readings: a short `reason` for the user and the
/// `technical` lines worth sending to the developer. Apple's own
/// `localizedDescription` ("Cannot Open") says next to nothing; the failure
/// reason, the code and the chain of underlying errors are what identify it.
struct ErrorDetails: Equatable {
    let reason: String
    let technical: [String]

    init(_ error: Error) {
        var error = error
        if case .sessionFailed(let message, let underlying) = error as? ExportError {
            guard let underlying else {
                reason = message
                technical = [message]
                return
            }
            error = underlying
        }
        let chain = Self.chain(of: error)
        reason = chain[0].localizedFailureReason ?? chain[0].localizedDescription
        technical = chain.map { e in
            var line = "\(e.domain) \(e.code): \(e.localizedDescription)"
            if let why = e.localizedFailureReason, !line.contains(why) { line += " — \(why)" }
            return line
        }
    }

    /// Whether the disk filled up: nothing to do with any one clip, so it must
    /// stop the export rather than get clips skipped.
    static func isOutOfSpace(_ error: Error) -> Bool {
        if case .sessionFailed(_, let underlying) = error as? ExportError {
            return underlying.map(isOutOfSpace) ?? false
        }
        return chain(of: error).contains { e in
            switch e.domain {
            case AVFoundationErrorDomain: return e.code == AVError.Code.diskFull.rawValue
            case NSCocoaErrorDomain: return e.code == NSFileWriteOutOfSpaceError
            case NSPOSIXErrorDomain: return e.code == Int(ENOSPC)
            default: return false
            }
        }
    }

    /// The error and its underlying errors, outermost first (capped, in case
    /// of a cycle).
    private static func chain(of error: Error) -> [NSError] {
        var chain = [error as NSError]
        while chain.count < 6,
              let next = chain[chain.count - 1].userInfo[NSUnderlyingErrorKey] as? NSError {
            chain.append(next)
        }
        return chain
    }
}

/// A clip left out of a render because its media couldn't be read.
struct SkippedClip: Identifiable, Equatable {
    let clip: Clip
    let error: ErrorDetails
    /// Format, size and trim of the clip's file, for the report.
    let media: String

    var id: UUID { clip.id }

    /// The file name the user knows, falling back to the project's copy.
    var name: String {
        clip.sourcePath.map { ($0 as NSString).lastPathComponent } ?? clip.fileName
    }

    init(clip: Clip, error: ErrorDetails, media: String) {
        self.clip = clip
        self.error = error
        self.media = media
    }

    init(clip: Clip, url: URL, error: Error) async {
        self.init(clip: clip, error: ErrorDetails(error),
                  media: await Self.describeMedia(of: clip, at: url))
    }

    /// e.g. "mov, 48213377 bytes, video hvc1 1920×1080 30.0 fps, audio aac,
    /// using 1.20–3.40s of 12.00s". Whatever can't be read is left out.
    private static func describeMedia(of clip: Clip, at url: URL) async -> String {
        guard !clip.isCard else { return "card" }
        var parts = [url.pathExtension.lowercased()]
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return (parts + ["file is missing or unreadable"]).joined(separator: ", ")
        }
        let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        parts.append("\(bytes) bytes")
        if let original = clip.sourceBytes, original != bytes {
            parts.append("was \(original) bytes when added")
        }
        if clip.kind == .video {
            let asset = AVURLAsset(url: url)
            for track in (try? await asset.load(.tracks)) ?? [] {
                guard track.mediaType == .video || track.mediaType == .audio else { continue }
                var line = track.mediaType == .video ? "video" : "audio"
                if let format = try? await track.load(.formatDescriptions).first {
                    line += " " + fourCC(CMFormatDescriptionGetMediaSubType(format))
                }
                if track.mediaType == .video,
                   let (size, fps) = try? await track.load(.naturalSize, .nominalFrameRate) {
                    line += String(format: " %.0f×%.0f %.1f fps", size.width, size.height, fps)
                }
                parts.append(line)
            }
            parts.append(String(format: "using %.2f–%.2fs of %.2fs",
                                clip.inSeconds, clip.outSeconds, clip.durationSeconds))
        }
        return parts.joined(separator: ", ")
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xff) }
        guard bytes.allSatisfy({ (32..<127).contains($0) }) else { return String(code) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

/// An export that produced no video, with everything learned about why.
struct ExportFailure: LocalizedError {
    let details: ErrorDetails
    /// Clips that couldn't be read (all of them, or the export would have
    /// gone ahead without them).
    var skipped: [SkippedClip] = []
    /// True when the final render failed and every clip was then tested alone.
    var testedClips = false

    var errorDescription: String? { "Export failed: \(details.reason)" }
}

/// A finished or failed render's problems, as shown to the user and as text
/// they can send to the developer.
struct ExportReport: Identifiable {
    static let supportAddress = "support@clipdiary.app"

    let id = UUID()
    /// nil when the video was made (without the skipped clips).
    var failure: ExportFailure?
    var skipped: [SkippedClip]
    let rangeLabel: String
    let clipCount: Int
    var isPreview = false

    var title: String {
        if failure != nil { return "The video couldn’t be exported" }
        let clips = skipped.count == 1 ? "1 clip was" : "\(skipped.count) clips were"
        return isPreview ? "\(clips) left out of this preview"
                         : "Video saved, but \(clips) skipped"
    }

    var explanation: String {
        if let failure, skipped.isEmpty {
            return failure.testedClips
                ? "Each clip works on its own, so the cause may be a music file, the disk you’re saving to, or something in ClipDiary itself."
                : failure.details.reason
        }
        return "ClipDiary couldn’t read the clips below. They’re still in your project, unchanged. "
            + "Try opening the originals in QuickTime Player: if they don’t play there either, the files are probably damaged."
    }

    /// Plain text: versions, then each problem with Apple's error codes.
    var text: String {
        let info = Bundle.main.infoDictionary
        var lines = [
            "\(AppEnvironment.current.appName) \(info?["CFBundleShortVersionString"] as? String ?? "?")",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "\(isPreview ? "Preview" : "Export") of \(rangeLabel), \(clipCount) clips, \(skipped.count) skipped",
        ]
        if let failure {
            lines += ["", "Export failed\(failure.testedClips ? " (clips tested one by one)" : ""):"]
            lines += failure.details.technical.map { "  \($0)" }
        }
        for item in skipped {
            lines += ["", "\(DateStamp.text(for: item.clip.date)) — \(item.name) (\(item.clip.kind.rawValue))",
                      "  \(item.media)"]
            lines += item.error.technical.map { "  \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    /// A draft in the user's mail app; nothing is sent until they send it.
    var mailURL: URL? {
        // Mail apps cut off or refuse very long links.
        let limit = 6000
        let body = text.count <= limit ? text : text.prefix(limit) + "\n… (shortened)"
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.supportAddress
        components.queryItems = [URLQueryItem(name: "subject", value: "ClipDiary export problem"),
                                 URLQueryItem(name: "body", value: "\n\n" + body)]
        return components.url
    }
}

/// The warning shown when a render skipped clips or failed: which clips, why,
/// and the details to copy or email.
struct ExportReportView: View {
    let report: ExportReport
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(report.title)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.title3.bold())

            Text(report.explanation)
                .fixedSize(horizontal: false, vertical: true)

            if !report.skipped.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(report.skipped) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.clip.date.formatted(date: .abbreviated, time: .omitted)) · \(item.name)")
                                    .fontWeight(.medium)
                                Text(item.error.reason)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }

            Text("To get help, send these details to the developer:")
            ScrollView {
                Text(report.text)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 150)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Button(copied ? "Copied" : "Copy Details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text, forType: .string)
                    copied = true
                }
                Button("Email Details…") {
                    if let url = report.mailURL { NSWorkspace.shared.open(url) }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}
