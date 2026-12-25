import SwiftUI
import ImageIO

/// Editor for a photo clip: crop by dragging the yellow corners, choose how
/// long the photo is shown, change its date, or delete it. Like
/// `TrimEditor` it has a review mode: with `onAdd` set, the clip is a draft
/// for the source photo at `sourceURL` and "Add to Clips" hands it back.
struct PhotoEditor: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State var clip: Clip
    @State private var image: NSImage?
    @State private var editedDate: Date
    @State private var aspectLock: CropAspect = .free
    @State private var showTransition = false
    /// Card clips only: presents the card editor for the referenced card.
    @State private var editingCard = false
    @State private var showDeleteConfirm = false
    /// Library-mode info header: the photo's true pixel size and EXIF capture
    /// time, read from the file's metadata without decoding the image.
    @State private var pixelSize: CGSize?
    @State private var captureDate: Date?
    /// Width of the review metadata pane; shared with the video editor and
    /// remembered across items and launches.
    @AppStorage("reviewPaneWidth") private var paneWidth: Double = 280

    /// Snapshot as the editor opened, for Revert.
    private let original: Clip
    private let sourceURL: URL?
    private let onAdd: ((Clip) -> Void)?
    /// Reports the working copy (date applied) on every change, so the day
    /// editor can persist it before previewing. Library mode only.
    private let onLiveEdit: ((Clip) -> Void)?
    /// Called when the user deletes the clip. When set, the host owns the
    /// deletion (and decides what to show next); otherwise the editor deletes
    /// from the store and dismisses itself. Library mode only.
    private let onDelete: (() -> Void)?
    /// Day/file context shown atop the review pane. Review mode only.
    private let reviewInfo: ReviewItemInfo?
    /// Optional control shown above the media (the Live Photo still/motion
    /// picker), kept in the media column so it doesn't push the pane down.
    private let mediaAccessory: AnyView?

    private var isReview: Bool { onAdd != nil }

    /// A live card reference (no media file, no crop/date stamp): the image is
    /// rendered from the card document and only the duration is editable here.
    private var isCard: Bool { clip.cardID != nil }

    /// The working copy with the picked date applied — what would be saved.
    private var editedClip: Clip {
        var updated = clip
        updated.date = editedDate.dayKey
        return updated
    }

    private var hasChanges: Bool {
        clip != original || editedDate.dayKey != original.date
    }

    /// The shape lock matching `crop` (Free when uncropped), so the editor
    /// opens — and reverts — on the shape the saved crop was made with.
    private func aspectLock(matching crop: CropRect?) -> CropAspect {
        .matching(crop, contentSize: image?.size ?? .zero, uncropped: .free)
    }

    init(clip: Clip, sourceURL: URL? = nil, onAdd: ((Clip) -> Void)? = nil,
         onLiveEdit: ((Clip) -> Void)? = nil, onDelete: (() -> Void)? = nil,
         reviewInfo: ReviewItemInfo? = nil, mediaAccessory: AnyView? = nil) {
        original = clip
        self.sourceURL = sourceURL
        self.onAdd = onAdd
        self.onLiveEdit = onLiveEdit
        self.onDelete = onDelete
        self.reviewInfo = reviewInfo
        self.mediaAccessory = mediaAccessory
        _clip = State(initialValue: clip)
        _editedDate = State(initialValue: clip.date)
    }

    private var cropBinding: Binding<CropRect> {
        Binding(
            get: { clip.crop ?? .full },
            set: { clip.crop = $0.isFull ? nil : $0 }
        )
    }

    /// Allowed photo display durations and the +/- step.
    private let durationRange = 0.5...30.0
    private let durationStep = 0.5

    private var durationBinding: Binding<Double> {
        Binding(
            get: { clip.durationSeconds },
            set: { newValue in
                let clamped = min(max(newValue, durationRange.lowerBound),
                                  durationRange.upperBound)
                clip.durationSeconds = clamped
                clip.inSeconds = 0
                clip.outSeconds = clamped
            }
        )
    }

    private func adjustDuration(by delta: Double) {
        durationBinding.wrappedValue = clip.durationSeconds + delta
    }

    var body: some View {
        editorBody
        .onAppear { load(); onLiveEdit?(editedClip) }
        // Auto-save so switching clips or closing the sheet keeps edits.
        // No-op if the clip was just deleted. Review drafts aren't saved — but a
        // draft that picked up music and was never added leaves an orphan copy in
        // Audio/.
        .onDisappear {
            if !isReview {
                saveEdits()
            } else {
                store.discardDraftAudio(of: clip)
            }
        }
        .onChange(of: clip) { _, _ in onLiveEdit?(editedClip) }
        .onChange(of: editedDate) { _, _ in onLiveEdit?(editedClip) }
        .sheet(isPresented: $showTransition) {
            TransitionEditorSheet(transition: $clip.transition, maxSeconds: clip.trimmedDuration)
        }
        .sheet(isPresented: $editingCard) {
            if let card = store.cards.first(where: { $0.id == clip.cardID }) {
                // Edit the referenced card directly; on close, re-render the
                // preview so any change shows immediately (the rail thumbnail
                // refreshes too, via the store's thumbnail invalidation).
                CardEditorView(card: card, isNew: false) {
                    editingCard = false
                    load()
                }
                .environmentObject(store)
                .frame(minWidth: 900, idealWidth: 1040, minHeight: 620, idealHeight: 760)
            } else {
                VStack(spacing: 12) {
                    Text("This card no longer exists.")
                    Button("Close") { editingCard = false }
                }
                .padding(30)
            }
        }
        .confirmationDialog(isCard ? "Delete this card placement?" : "Delete this photo?",
                            isPresented: $showDeleteConfirm) {
            Button(isCard ? "Delete Card" : "Delete Photo", role: .destructive) {
                if let onDelete {
                    onDelete()
                } else {
                    store.delete(clip)
                    dismiss()
                }
            }
        } message: {
            Text(isCard
                 ? "The card is removed from this day — its design is kept and stays usable elsewhere. This can't be undone."
                 : "The photo and its crop settings are removed from this day. This can't be undone.")
        }
    }

    // MARK: - Layouts

    /// Two-column layout used in both modes: the photo and crop controls take the
    /// whole left side so the image is as big as possible; caption/
    /// transition/day and the add (review) or delete (library) action live in a
    /// resizable pane on the right.
    private var editorBody: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 14) {
                mediaAccessory
                photoView
                cropControls
                // A photo has no audio of its own, but a song can still play
                // over it — the same music bar the video editor shows.
                ClipMusicLane(clip: clip, isReview: isReview, draftAudio: $clip.audio,
                              draftLevel: $clip.musicLevel)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            ResizablePaneDivider(width: $paneWidth)
            sidePane
                // Leading, so content that's ever too wide can't spill left over
                // the divider.
                .frame(width: paneWidth, alignment: .leading)
        }
    }

    /// Right-hand metadata + actions pane, grouped Details / Playback /
    /// Placement so the flat control stack scans at a glance.
    private var sidePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let reviewInfo {
                ReviewItemHeader(info: reviewInfo)
                Divider()
            } else if !isCard {
                // Cards have no file — nothing to identify or reveal.
                ClipInfoHeader(title: displayFileName, detail: libraryInfoDetail,
                               revealURL: store.fileURL(for: clip))
                Divider()
            }
            PaneSectionLabel(title: "Details")
            // A card carries its own composed text, so the caption overlay and
            // date stamp don't apply to it.
            if !isCard { captionField }
            if isCard && !isReview { editCardButton }
            PaneSectionLabel(title: "Playback")
                .padding(.top, 6)
            TransitionRow(transition: clip.transition) { showTransition = true }
            MusicLevelRow(clipID: clip.id, isReview: isReview, draftLevel: $clip.musicLevel)
            if !isCard { dateStampToggle }
            PaneSectionLabel(title: "Placement")
                .padding(.top, 6)
            DayPickerField(selection: $editedDate)
            // Library mode only: post this picked clip/card to another project.
            if !isReview {
                CopyClipToProjectMenu(clip: editedClip)
            }
            Spacer(minLength: 0)
            HStack {
                revertButton
                Spacer()
                // Review adds a draft; library edits an existing clip.
                if isReview { addButton } else { deleteButton }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Original source file's name — the copy in `Clips/` is UUID-named, so
    /// `sourcePath` is what the user recognizes.
    private var displayFileName: String {
        if let path = clip.sourcePath {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return clip.fileName
    }

    /// "4032×3024 · 2:14 PM", each part appearing as it loads.
    private var libraryInfoDetail: String {
        var parts: [String] = []
        if let pixelSize {
            parts.append("\(Int(pixelSize.width))×\(Int(pixelSize.height))")
        }
        if let captureDate {
            parts.append(captureDate.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Shared pieces

    @ViewBuilder
    private var photoView: some View {
        if let image {
            if isCard {
                // Cards are full-frame compositions — show them as-is, no crop.
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(minHeight: 300, maxHeight: .infinity)
            } else {
                PhotoCropView(image: image, crop: cropBinding,
                              aspect: aspectLock.ratio(for: image.size))
                    .frame(minHeight: 300, maxHeight: .infinity)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
        }
    }

    private var cropControls: some View {
        HStack {
            Text("Show for")
            TextField("", value: durationBinding,
                      format: .number.precision(.fractionLength(1)))
                .labelsHidden()
                .frame(width: 48)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
            Text("s")
            Stepper(value: durationBinding, in: durationRange, step: durationStep) {}
                .labelsHidden()
                .help("Adjust how long this photo is shown (− / + also work)")
            // Hidden buttons so − and + adjust the duration via the keyboard.
            // "=" is the unshifted "+" key, accepted as a convenience.
            .background {
                HStack {
                    Button("Longer") { adjustDuration(by: durationStep) }
                        .keyboardShortcut("+", modifiers: [])
                    Button("Longer") { adjustDuration(by: durationStep) }
                        .keyboardShortcut("=", modifiers: [])
                    Button("Shorter") { adjustDuration(by: -durationStep) }
                        .keyboardShortcut("-", modifiers: [])
                }
                .hidden()
            }
            Spacer()
            // Crop controls don't apply to a card (it's already a full-frame
            // composition) — only its display duration is editable here.
            if !isCard {
                CropAspectPicker(aspect: $aspectLock, crop: cropBinding,
                                 contentSize: image?.size ?? .zero)
                    .disabled(image == nil)
                Button("Reset Crop") {
                    clip.crop = nil
                    aspectLock = .free
                }
                .disabled(clip.crop == nil)
            }
        }
        .font(.callout)
    }

    private var captionField: some View {
        HStack(spacing: 8) {
            Image(systemName: "captions.bubble")
                .foregroundStyle(.secondary)
            TextField("Caption (optional)", text: $clip.caption)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var dateStampToggle: some View {
        Toggle("Date stamp", isOn: $clip.showsDateOverlay)
            .toggleStyle(.checkbox)
            .help("Show this photo's date in the bottom-left corner of the month video. Turn off for cover photos.")
    }

    private var revertButton: some View {
        Button {
            // Reverting a review draft drops any music it picked up, so clean
            // up its orphan copy before the wholesale reset loses the ref.
            if isReview { store.discardDraftAudio(of: clip) }
            clip = original
            editedDate = original.date
            aspectLock = aspectLock(matching: original.crop)
        } label: {
            Label("Revert", systemImage: "arrow.uturn.backward")
        }
        .disabled(!hasChanges)
        .help("Discard this photo's unsaved changes")
    }

    /// Card clips only: opens the referenced card in the card editor.
    private var editCardButton: some View {
        Button { editingCard = true } label: {
            Label("Edit Card…", systemImage: "pencil")
        }
        .help("Open this card in the card editor — changes apply everywhere it's used")
    }

    @ViewBuilder
    private var addButton: some View {
        if let onAdd {
            Button {
                var added = clip
                added.date = editedDate.dayKey
                onAdd(added)
            } label: {
                Label("Add to Clips", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Add this cropped photo to the day's clips (⌘↩)")
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            showDeleteConfirm = true
        } label: {
            Label(isCard ? "Delete Card" : "Delete Photo", systemImage: "trash")
        }
    }

    private func saveEdits() {
        var updated = clip
        updated.date = editedDate.dayKey
        store.update(updated)
    }

    private func load() {
        loadInfo()
        // A card clip has no file — render its card document (on the main actor,
        // where the store lives) so it reflects the card's current design.
        if let cardID = clip.cardID {
            if let doc = store.cards.first(where: { $0.id == cardID }) {
                let s = doc.aspect.size
                let scale = 1200 / max(s.width, s.height)
                let size = CGSize(width: s.width * scale, height: s.height * scale)
                if let cg = store.renderCardImage(doc, size: size) {
                    image = NSImage(cgImage: cg, size: .zero)
                }
            }
            return
        }
        let url = sourceURL ?? store.fileURL(for: clip)
        Task.detached {
            let cg = loadOrientedCGImage(from: url, maxPixel: 2048)
            await MainActor.run {
                guard let cg else { return }
                image = NSImage(cgImage: cg, size: .zero)
                // The shape lock needs the image's size; the picker stays
                // disabled until now, so this can't override a user's pick.
                aspectLock = aspectLock(matching: clip.crop)
            }
        }
    }

    /// Library mode only — review mode's header shows the source's context,
    /// and cards have no file. Metadata-only read (file header, no image
    /// decode), so it's cheap enough to stay on the main actor.
    private func loadInfo() {
        guard !isReview, !isCard else { return }
        let url = store.fileURL(for: clip)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        captureDate = exifCreationDate(of: src)
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int {
            // EXIF orientations 5–8 are 90°-rotated: swap so the size
            // matches the oriented image shown (crop coords are too).
            let o = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
            pixelSize = o >= 5 ? CGSize(width: h, height: w)
                               : CGSize(width: w, height: h)
        }
    }
}

/// The crop box's shape lock, offered by both editors via `CropAspectPicker`.
/// Original keeps the media's own shape (the crop only zooms and pans); the
/// fixed ratios match the two render formats, so a crop in the project's own
/// shape fills the frame with no letterbox bars.
enum CropAspect: String, CaseIterable, Identifiable {
    case original = "Original"
    case free = "Free"
    case landscape = "16:9"
    case portrait = "9:16"

    var id: String { rawValue }

    /// Pixel width/height ratio the crop is held to on content of
    /// `contentSize`; nil = unconstrained (or the size isn't known yet).
    func ratio(for contentSize: CGSize) -> Double? {
        switch self {
        case .free: nil
        case .original:
            contentSize.width > 0 && contentSize.height > 0
                ? Double(contentSize.width / contentSize.height) : nil
        case .landscape: 16.0 / 9.0
        case .portrait: 9.0 / 16.0
        }
    }

    /// The lock an editor opens (and reverts) with: `uncropped` when there's
    /// no crop, else the lock the crop's shape already matches — so a corner
    /// drag keeps the shape the crop was made with rather than snapping it to
    /// another ratio — falling back to Free.
    static func matching(_ crop: CropRect?, contentSize: CGSize,
                         uncropped: CropAspect) -> CropAspect {
        guard let crop, !crop.isFull else { return uncropped }
        guard crop.height > 0, contentSize.height > 0 else { return .free }
        let shape = crop.width * contentSize.width / (crop.height * contentSize.height)
        return [CropAspect.original, .landscape, .portrait].first { lock in
            guard let ratio = lock.ratio(for: contentSize) else { return false }
            return abs(shape / ratio - 1) < 0.01
        } ?? .free
    }
}

extension CropRect {
    /// This crop re-fit to `aspect` (pixel width/height) on content of
    /// `contentSize`, keeping its center and width — shrinking to fit when
    /// the new shape would overflow the content.
    func fitted(toAspect aspect: Double, contentSize: CGSize) -> CropRect {
        guard contentSize.width > 0, contentSize.height > 0 else { return self }
        // Crop coords are fractions of the content, so its own ratio factors in.
        let ratio = aspect * Double(contentSize.height / contentSize.width)
        var w = width
        var h = w / ratio
        if h > 1 { h = 1; w = h * ratio }
        if w > 1 { w = 1; h = w / ratio }
        return CropRect(x: min(max(0, x + width / 2 - w / 2), 1 - w),
                        y: min(max(0, y + height / 2 - h / 2), 1 - h),
                        width: w, height: h)
    }
}

/// Segmented crop-shape picker shared by the photo and video editors. Picking
/// a shape re-fits the current crop to it (keeping its center); from then on
/// it's the ratio the crop box's corner drags hold.
struct CropAspectPicker: View {
    @Binding var aspect: CropAspect
    @Binding var crop: CropRect
    /// The media's oriented pixel size — what Original means, and what the
    /// crop's unit coords are fractions of.
    let contentSize: CGSize

    var body: some View {
        Picker("", selection: Binding(get: { aspect }, set: { pick($0) })) {
            ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Crop shape: Original zooms without reshaping, Free is any shape, and 16:9 / 9:16 fill a landscape / portrait video with no black bars")
    }

    private func pick(_ newValue: CropAspect) {
        // Re-clicking the current shape must not nudge a crop that only
        // matches it approximately (one reopened from disk).
        guard newValue != aspect else { return }
        aspect = newValue
        if let ratio = newValue.ratio(for: contentSize) {
            crop = crop.fitted(toAspect: ratio, contentSize: contentSize)
        }
    }
}

/// Aspect-fit photo with a crop rectangle: drag the corners to resize,
/// drag the inside to move. Crop is stored in unit image coordinates.
struct PhotoCropView: View {
    let image: NSImage
    @Binding var crop: CropRect
    /// Desired pixel width/height ratio of the crop, nil = unconstrained.
    var aspect: Double?

    var body: some View {
        CropOverlay(contentSize: image.size, crop: $crop, aspect: aspect) { fit in
            Image(nsImage: image)
                .resizable()
                .frame(width: fit.width, height: fit.height)
                .offset(x: fit.minX, y: fit.minY)
        }
    }
}

/// The interactive crop rectangle — dimming, a yellow border, draggable corner
/// handles and drag-inside-to-move — laid over a base layer that is aspect-fit
/// into the available space. Shared by the photo editor (base = the still
/// image) and the video editor (base = the live player), so both crop with the
/// same gestures. `contentSize` is the displayed content's pixel size, used to
/// fit the box and (with `aspect`) to lock its ratio; the base builder is given
/// the fitted rect (an image sizes itself to it, a player fills and letterboxes
/// to the same rect).
struct CropOverlay<Base: View>: View {
    let contentSize: CGSize
    @Binding var crop: CropRect
    /// Pixel width/height ratio the corner drags hold, nil = unconstrained.
    /// Changing it doesn't touch the crop — `CropAspectPicker` re-fits it on
    /// a pick, so an editor setting its opening lock never alters a crop.
    var aspect: Double?
    /// Video editor: keep the box/handle chrome faint until the pointer is
    /// over the media or a crop exists — always-on yellow otherwise competes
    /// with the trim handles below. The photo editor (where cropping is the
    /// main job) leaves this off.
    var subdueUntilHover = false
    @ViewBuilder var base: (CGRect) -> Base

    private let handleRadius: CGFloat = 8
    /// Minimum crop width/height as a fraction of the content.
    private let minCrop = 0.05
    /// Margin kept between the fitted content and the container edges. A corner
    /// handle's tap area extends ~16pt past the corner (`handleRadius` + the
    /// `contentShape` inset); without this room a handle sitting on the very
    /// edge gets its tap area clipped and can't be grabbed.
    private let edgeInset: CGFloat = 18

    /// `aspect` converted to unit-coordinate width/height (crop coords are
    /// fractions of the content, so its own ratio factors in).
    private var unitRatio: Double? {
        guard let aspect, contentSize.width > 0, contentSize.height > 0 else { return nil }
        return aspect * Double(contentSize.height / contentSize.width)
    }

    /// Crop at the start of an interior (move) drag.
    @State private var moveAnchor: CropRect?
    /// Whether the pointer is over the media, for `subdueUntilHover`.
    @State private var hovering = false

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        func point(in rect: CGRect) -> CGPoint {
            switch self {
            case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
            case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
            case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let fit = fittedRect(in: geo.size)
            let rect = viewRect(in: fit)

            // Faint while idle and uncropped (when asked to): the chrome only
            // announces itself on hover or once a crop actually exists.
            let chromeOpacity: Double =
                (!subdueUntilHover || hovering || !crop.isFull) ? 1 : 0.35

            ZStack(alignment: .topLeading) {
                base(fit)

                Group {
                    // Dim the cropped-away part of the content.
                    Path { path in
                        path.addRect(fit)
                        path.addRect(rect)
                    }
                    .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))

                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 2)
                        .contentShape(Rectangle())
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .gesture(moveGesture(fit: fit))

                    ForEach(Corner.allCases, id: \.self) { corner in
                        let p = corner.point(in: rect)
                        Circle()
                            .fill(Color.yellow)
                            .frame(width: handleRadius * 2, height: handleRadius * 2)
                            .contentShape(Circle().inset(by: -8))
                            .offset(x: p.x - handleRadius, y: p.y - handleRadius)
                            .gesture(cornerGesture(corner, fit: fit))
                    }
                }
                .opacity(chromeOpacity)
                .animation(.easeInOut(duration: 0.15), value: chromeOpacity)
            }
            .coordinateSpace(name: "crop")
        }
        .onHover { hovering = $0 }
    }

    // MARK: - Gestures

    private func cornerGesture(_ corner: Corner, fit: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("crop"))
            .onChanged { value in
                guard fit.width > 0, fit.height > 0 else { return }
                let ux = Double((value.location.x - fit.minX) / fit.width)
                let uy = Double((value.location.y - fit.minY) / fit.height)

                var c = crop
                let right = c.x + c.width
                let bottom = c.y + c.height

                if let ratio = unitRatio {
                    // Ratio-locked: the opposite corner stays fixed, width
                    // follows the pointer, height is derived.
                    let isLeft = corner == .topLeft || corner == .bottomLeft
                    let isTop = corner == .topLeft || corner == .topRight
                    let anchorX = isLeft ? right : c.x
                    let anchorY = isTop ? bottom : c.y
                    let maxW = isLeft ? anchorX : 1 - anchorX
                    let maxH = isTop ? anchorY : 1 - anchorY
                    var w = min(max(minCrop, isLeft ? anchorX - ux : ux - anchorX), maxW)
                    var h = w / ratio
                    if h > maxH {
                        h = maxH
                        w = h * ratio
                    }
                    c.x = isLeft ? anchorX - w : anchorX
                    c.y = isTop ? anchorY - h : anchorY
                    c.width = w
                    c.height = h
                } else {
                    switch corner {
                    case .topLeft, .bottomLeft:
                        let newX = min(max(0, ux), right - minCrop)
                        c.width = right - newX
                        c.x = newX
                    case .topRight, .bottomRight:
                        c.width = min(max(minCrop, ux - c.x), 1 - c.x)
                    }
                    switch corner {
                    case .topLeft, .topRight:
                        let newY = min(max(0, uy), bottom - minCrop)
                        c.height = bottom - newY
                        c.y = newY
                    case .bottomLeft, .bottomRight:
                        c.height = min(max(minCrop, uy - c.y), 1 - c.y)
                    }
                }
                crop = c
            }
    }

    private func moveGesture(fit: CGRect) -> some Gesture {
        DragGesture(coordinateSpace: .named("crop"))
            .onChanged { value in
                guard fit.width > 0, fit.height > 0 else { return }
                if moveAnchor == nil { moveAnchor = crop }
                guard let anchor = moveAnchor else { return }
                var c = anchor
                c.x = min(max(0, anchor.x + Double(value.translation.width / fit.width)),
                          1 - c.width)
                c.y = min(max(0, anchor.y + Double(value.translation.height / fit.height)),
                          1 - c.height)
                crop = c
            }
            .onEnded { _ in moveAnchor = nil }
    }

    // MARK: - Geometry

    private func fittedRect(in size: CGSize) -> CGRect {
        let imageSize = contentSize
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        // Fit within an inset area (leaving room for the edge handles), but
        // center within the full size.
        let available = CGSize(width: max(1, size.width - 2 * edgeInset),
                               height: max(1, size.height - 2 * edgeInset))
        let scale = min(available.width / imageSize.width, available.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func viewRect(in fit: CGRect) -> CGRect {
        CGRect(
            x: fit.minX + crop.x * fit.width,
            y: fit.minY + crop.y * fit.height,
            width: crop.width * fit.width,
            height: crop.height * fit.height
        )
    }
}
