import SwiftUI
import UniformTypeIdentifiers
import AVKit

/// How the main window browses the project: the month `calendar` grid or the
/// continuous `timeline` of days. Stored in `@AppStorage` so the choice sticks.
enum MainViewMode: String { case calendar, timeline }

struct ContentView: View {
    @EnvironmentObject var store: LibraryStore

    @State private var displayedMonth = Date().dayKey
    @AppStorage("mainViewMode") private var viewMode: MainViewMode = .calendar
    private enum ImportKind { case media, mash, dataExport }
    @State private var showImporter = false
    @State private var importKind: ImportKind = .media
    @State private var mashSource: MashSource?
    @State private var dataExportSource: DataExportSource?
    @State private var showRenderSheet = false
    @State private var showSourcesSheet = false
    @State private var showSettingsSheet = false
    @Environment(\.openWindow) private var openWindow
    /// The timeline's topmost visible day, tracked while in timeline mode so the
    /// Soundtrack opens on the same stretch of time the timeline is scrolled to.
    /// Not persisted (unlike `displayedMonth`); nil until the timeline reports.
    @State private var timelineTopDay: Date?
    @State private var showMonthPicker = false
    @State private var pickerYear = Calendar.current.component(.year, from: Date())
    /// Keyboard selection on the calendar grid: arrow keys move it, Return
    /// opens it. nil until the first arrow press (or a cell click) anchors it.
    @State private var selectedDay: Date?
    @FocusState private var calendarFocused: Bool

    private var calendar: Calendar { Calendar.current }

    /// File types the Import file panel accepts for the chosen kind: media
    /// files, a single 1SE mashup video, or a 1SE data-export folder.
    private var importContentTypes: [UTType] {
        switch importKind {
        case .media: return [.movie, .video, .mpeg4Movie, .quickTimeMovie, .image]
        case .mash: return [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        case .dataExport: return [.folder]
        }
    }

    var body: some View {
        Group {
            if store.hasProject {
                calendarBody
            } else {
                WelcomeView()
            }
        }
        .frame(minWidth: 760, minHeight: 620)
        .navigationTitle(AppEnvironment.current.windowTitle(projectName: store.currentProjectName))
        // Restore the last-viewed month for the open project, and follow along
        // when the project changes. Saving happens on every navigation below.
        .onAppear { restoreDisplayedMonth() }
        // Usage statistics (opt-in): the one-time question, then "used today",
        // re-checked on every return to the app since it can stay open for days.
        .onAppear { Telemetry.shared.askIfNeeded { recordActiveDay() } }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in recordActiveDay() }
        .onChange(of: store.currentProjectURL) { _, _ in restoreDisplayedMonth() }
        .onChange(of: displayedMonth) { _, newValue in
            guard store.hasProject, store.settings.lastViewedMonth != newValue else { return }
            store.updateSettings { $0.lastViewedMonth = newValue }
        }
        // Returning from the timeline, land the calendar on the month the
        // timeline was scrolled to, so the view toggle keeps your place.
        .onChange(of: viewMode) { oldMode, _ in
            if viewMode == .timeline { Telemetry.shared.record(.timelineOpened) }
            if oldMode == .timeline, let top = timelineTopDay {
                displayedMonth = top.dayKey
            }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { store.lastError != nil },
                set: { if !$0 { store.lastError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.lastError ?? "")
        }
    }

    private func recordActiveDay() {
        Telemetry.shared.record(.dayActive(store.telemetrySummary))
    }

    private var calendarBody: some View {
        VStack(spacing: 0) {
            switch viewMode {
            case .calendar:
                monthHeader
                weekdayHeader
                calendarGrid
                    .focusable()
                    .focusEffectDisabled()
                    .focused($calendarFocused)
                    .onMoveCommand(perform: moveSelection)
                    .onKeyPress(.return) { openSelectedDay() }
                    .onKeyPress(.escape) {
                        guard selectedDay != nil else { return .ignored }
                        selectedDay = nil
                        return .handled
                    }
                    .onAppear {
                        // Focus the grid once it exists so arrow keys work
                        // right away (also on return from timeline mode).
                        DispatchQueue.main.async { calendarFocused = true }
                    }
            case .timeline:
                TimelineBody(displayedMonth: displayedMonth,
                             topVisibleDay: $timelineTopDay) { clip in
                    openWindow(value: ReviewRequest(day: clip.date, startClipID: clip.id))
                }
                // The timeline scrolls under the toolbar; keep the toolbar
                // opaque so thumbnails don't bleed into the window title.
                .toolbarBackground(.visible, for: .windowToolbar)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("View", selection: $viewMode) {
                    Image(systemName: "calendar").tag(MainViewMode.calendar)
                    Image(systemName: "list.bullet.rectangle").tag(MainViewMode.timeline)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Switch between the month calendar and the timeline")
            }
            ToolbarItem(placement: .primaryAction) {
                let undated = store.sourceItems.filter(\.isUndated).count
                if undated > 0 {
                    Button {
                        openWindow(value: ReviewRequest(day: displayedMonth, startUndated: true))
                    } label: {
                        Label("\(undated) undated", systemImage: "calendar.badge.exclamationmark")
                    }
                    .help("Review the photos and videos without a capture date (they have no embedded day, often stripped by chat apps)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showSettingsSheet = true } label: {
                    Label("Project Settings", systemImage: "gearshape")
                }
                .help("Project settings: video format and source folders (⌘,)")
                .keyboardShortcut(",", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Import Media…") { importKind = .media; showImporter = true }
                    Button("Import 1SE Video…") { importKind = .mash; showImporter = true }
                    Button("Import 1SE Data Export…") { importKind = .dataExport; showImporter = true }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { openWindow(id: "cards") } label: {
                    Label("Cards", systemImage: "rectangle.on.rectangle.angled")
                }
                .help("Design and manage title cards (covers, endings, captioned slides)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    // Timeline mode → the day it's scrolled to; calendar mode
                    // (or the timeline before it's reported) → the start of the
                    // displayed month. Either way the soundtrack opens on the
                    // same stretch of time the main window is showing.
                    let monthStart = calendar.dateInterval(of: .month, for: displayedMonth)?.start
                        ?? displayedMonth
                    let anchor = viewMode == .timeline ? (timelineTopDay ?? monthStart) : monthStart
                    openWindow(value: SoundtrackRequest(anchorDate: anchor))
                } label: {
                    Label("Soundtrack", systemImage: "waveform")
                }
                .help("Lay background music over the clips on a timeline")
                .disabled(!store.hasClips())
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showRenderSheet = true } label: {
                    Label("Create Video…", systemImage: "film.stack")
                }
                .help("Pick a time range, then preview it or save the video")
                .disabled(!store.hasClips())
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importContentTypes,
            allowsMultipleSelection: importKind == .media
        ) { result in
            guard case .success(let urls) = result else { return }
            switch importKind {
            case .media:
                Task {
                    for url in urls { await store.importMedia(from: url) }
                    Telemetry.shared.record(.clipsAdded(.importedFiles))
                }
            case .mash:
                if let url = urls.first {
                    mashSource = MashSource(url: url)
                }
            case .dataExport:
                if let url = urls.first {
                    dataExportSource = DataExportSource(url: url)
                }
            }
        }
        .sheet(item: $mashSource) { source in
            MashImportSheet(sourceURL: source.url).environmentObject(store)
        }
        .sheet(item: $dataExportSource) { source in
            DataExportImportSheet(exportURL: source.url).environmentObject(store)
        }
        .sheet(isPresented: $showRenderSheet) {
            let initialRange = store.settings.renderRange ?? .month(Date())
            RenderSheet(initialRange: initialRange,
                        initialBookends: store.settings.bookends(for: initialRange))
                .environmentObject(store)
        }
        .sheet(isPresented: $showSourcesSheet) {
            SourceFoldersSheet().environmentObject(store)
        }
        .sheet(isPresented: $showSettingsSheet) {
            ProjectSettingsSheet().environmentObject(store)
        }
        // A freshly created project has neither clips nor sources — offer the
        // source-folder setup right away. onAppear covers arriving from the
        // welcome screen (where onChange can't fire: the calendar wasn't
        // installed yet); onChange covers switching projects in-place.
        .onAppear { offerSourcesSetupIfFresh() }
        .onChange(of: store.currentProjectURL) { _, _ in offerSourcesSetupIfFresh() }
    }

    private func offerSourcesSetupIfFresh() {
        if store.hasProject && store.clips.isEmpty && store.sourceFolders.isEmpty {
            showSourcesSheet = true
        }
    }

    // MARK: - Header

    private var monthHeader: some View {
        HStack {
            Button { shiftMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .help("Previous month (⌘←)")
            Button {
                pickerYear = calendar.component(.year, from: displayedMonth)
                showMonthPicker = true
            } label: {
                Text(displayedMonth.formatted(.dateTime.month(.wide).year()))
                    .font(.title2.bold())
                    .frame(minWidth: 220)
            }
            .buttonStyle(.plain)
            .help("Jump to any month or year")
            .popover(isPresented: $showMonthPicker, arrowEdge: .bottom) { monthYearPicker }
            Button { shiftMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .help("Next month (⌘→)")
            Spacer()
            let monthClips = store.clips(inMonthOf: displayedMonth)
            if !monthClips.isEmpty {
                let total = monthClips.reduce(0) { $0 + $1.trimmedDuration }
                statChip("Picked") {
                    Label("\(monthClips.count) clips · \(formatDurationShort(total))",
                          systemImage: "film")
                        .monospacedDigit()
                }
                .help("Clips picked this month and their total running time")
            }

            let avail = store.availability(inMonthOf: displayedMonth)
            if !avail.isEmpty {
                statChip("To review") {
                    if avail.videoCount > 0 {
                        Label("\(avail.videoCount) · \(formatDurationShort(avail.videoDuration))",
                              systemImage: "video.fill")
                            .monospacedDigit()
                    }
                    if avail.photoCount > 0 {
                        Label("\(avail.photoCount)", systemImage: "photo.fill")
                    }
                }
                .help("Photos and videos available to review this month, from your source folders")
            }
        }
        .padding()
    }

    /// A labeled capsule for the month header's stats, so the number clusters
    /// read at a glance instead of needing the tooltip to tell them apart.
    private func statChip(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) { content() }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary.opacity(0.5)))
    }

    /// Popover for jumping straight to any month/year: ‹ year › arrows over a
    /// 3×4 grid of months, plus a "This month" shortcut. Keeps the common
    /// prev/next-month chevrons untouched for one-step stepping.
    private var monthYearPicker: some View {
        let selectedYear = calendar.component(.year, from: displayedMonth)
        let selectedMonth = calendar.component(.month, from: displayedMonth)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        return VStack(spacing: 12) {
            HStack {
                Button { pickerYear -= 1 } label: { Image(systemName: "chevron.left") }
                Spacer()
                Text(verbatim: String(pickerYear)).font(.headline.monospacedDigit())
                Spacer()
                Button { pickerYear += 1 } label: { Image(systemName: "chevron.right") }
            }
            .buttonStyle(.borderless)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(1...12, id: \.self) { month in
                    let isSelected = month == selectedMonth && pickerYear == selectedYear
                    Button {
                        jumpTo(year: pickerYear, month: month)
                        showMonthPicker = false
                    } label: {
                        Text(calendar.shortMonthSymbols[month - 1])
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(isSelected ? Color.accentColor : Color.clear)
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
            Button("This month") {
                displayedMonth = Date().dayKey
                showMonthPicker = false
            }
        }
        .padding()
        .frame(width: 260)
    }

    private var weekdayHeader: some View {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        return HStack {
            ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal)
    }

    /// A bordered month grid that fills the available height: each week row
    /// (and each day within it) divides the space equally, so making the
    /// window taller makes the cells taller. Hairline separators between cells
    /// give it the look of a wall calendar.
    private var calendarGrid: some View {
        let weeks = weeksForDisplayedMonth()
        return VStack(spacing: 0) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        Group {
                            if let day {
                                DayCell(
                                    day: day,
                                    isSelected: selectedDay.map { day.isSameDay(as: $0) } ?? false,
                                    onReview: { openWindow(value: ReviewRequest(day: day, focusSources: true)) },
                                    onEdit: {
                                        selectedDay = day
                                        openWindow(value: ReviewRequest(day: day))
                                    }
                                )
                                .environmentObject(store)
                            } else {
                                // Out-of-month padding: a faint gray wash over
                                // the cell background so these read as grayed
                                // out, not as empty days.
                                Color(nsColor: .controlBackgroundColor)
                                    .overlay(.quaternary)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(
                            Rectangle()
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        )
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: - Helpers

    private func shiftMonth(by delta: Int) {
        if let newMonth = calendar.date(byAdding: .month, value: delta, to: displayedMonth) {
            displayedMonth = newMonth
        }
    }

    /// Arrow-key navigation: ←/→ step a day, ↑/↓ a week, following across
    /// month edges. The first press only anchors the selection (today when
    /// its month is shown, else the 1st) without moving it.
    private func moveSelection(_ direction: MoveCommandDirection) {
        guard let current = selectedDay else {
            let today = Date().dayKey
            selectedDay = today.isSameMonth(as: displayedMonth)
                ? today
                : calendar.dateInterval(of: .month, for: displayedMonth)?.start
            return
        }
        let step: Int
        switch direction {
        case .left: step = -1
        case .right: step = 1
        case .up: step = -7
        case .down: step = 7
        @unknown default: return
        }
        guard let next = calendar.date(byAdding: .day, value: step, to: current) else { return }
        selectedDay = next
        if !next.isSameMonth(as: displayedMonth) { displayedMonth = next.dayKey }
    }

    private func openSelectedDay() -> KeyPress.Result {
        guard let selectedDay else { return .ignored }
        openWindow(value: ReviewRequest(day: selectedDay))
        return .handled
    }

    /// Jump to the first day of the given year/month (used by the picker popover).
    private func jumpTo(year: Int, month: Int) {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        if let date = calendar.date(from: comps) {
            displayedMonth = date.dayKey
        }
    }

    /// Shows the open project's last-viewed month (falling back to the current
    /// month). The `lastViewedMonth != displayedMonth` guard on the save side
    /// keeps this from looping with the persistence onChange.
    private func restoreDisplayedMonth() {
        guard store.hasProject, let month = store.settings.lastViewedMonth else { return }
        displayedMonth = month
    }

    /// The month laid out as week rows of 7 cells each; nil = padding cell
    /// before the 1st / after the last day.
    private func weeksForDisplayedMonth() -> [[Date?]] {
        guard let interval = calendar.dateInterval(of: .month, for: displayedMonth),
              let dayRange = calendar.range(of: .day, in: .month, for: displayedMonth)
        else { return [] }

        let firstDay = interval.start
        let firstWeekdayOfMonth = calendar.component(.weekday, from: firstDay)
        let leading = (firstWeekdayOfMonth - calendar.firstWeekday + 7) % 7

        var cells: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<dayRange.count {
            cells.append(calendar.date(byAdding: .day, value: offset, to: firstDay))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }
}

// MARK: - Welcome screen

/// Shown when no project is open: create a new project or open an existing one.
struct WelcomeView: View {
    @EnvironmentObject var store: LibraryStore

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "film.stack")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text(AppEnvironment.current.appName)
                .font(.largeTitle.bold())
            Text("Open a project to start, or create a new one. A project is a folder that holds your clips and their trim settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                Button { presentNewProjectPanel(store: store) } label: {
                    Label("New Project…", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button { presentOpenProjectPanel(store: store) } label: {
                    Label("Open Project…", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
            }
            .controlSize(.large)
            .frame(width: 360)

            if !store.recentProjects.isEmpty {
                VStack(spacing: 4) {
                    Text("Recent")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    ForEach(store.recentProjects) { recent in
                        Button(recent.name) { store.openFromBookmark(recent.bookmark) }
                            .buttonStyle(.link)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Wraps the picked 1SE file URL so it can drive `.sheet(item:)`.
struct MashSource: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Day cell

struct DayCell: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    let day: Date
    /// Keyboard selection: the calendar grid's arrow keys land here.
    var isSelected = false
    /// Context-menu "Review Sources…": open the day window focused on its source
    /// media to add clips.
    var onReview: () -> Void
    /// Clicking the cell: open the day window focused on the day's already-picked
    /// clips (also the way in to add a card and to review sources).
    var onEdit: () -> Void

    @State private var thumbnail: NSImage?
    @State private var hovering = false
    @State private var showClipsPopover = false

    private var dayClips: [Clip] { store.clips(on: day) }
    private var hasThumbnail: Bool { thumbnail != nil }

    // A tap gesture rather than a whole-cell Button, so the badge and the
    // hover ▶ can be real buttons inside the cell (child gestures win).
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Spacer(minLength: 2)
            availabilityFooter
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The thumbnail goes in the background so a scaledToFill image
        // can't stretch the cell — every cell sizes purely from its
        // content, letting the grid split height evenly.
        .background {
            ZStack {
                Color(nsColor: .controlBackgroundColor)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
        }
        .clipped()
        .overlay {
            if day.isSameDay(as: Date()) {
                Rectangle().stroke(Color.accentColor, lineWidth: 2)
            }
            if isSelected {
                Rectangle().fill(Color.accentColor.opacity(0.1))
                Rectangle().stroke(Color.accentColor, lineWidth: 3)
            } else if hovering {
                Rectangle().stroke(Color.accentColor.opacity(0.5), lineWidth: 2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if hovering, !dayClips.isEmpty {
                Button {
                    openWindow(value: PreviewRequest(
                        range: .custom(start: day, end: day),
                        includeBookends: false))
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
                .buttonStyle(.plain)
                .padding(5)
                .help("Preview this day's clips, stitched like the final video")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .onHover { hovering = $0 }
        .contextMenu {
            // Both open the same day window, focused on picks vs. sources.
            Button(dayClips.isEmpty ? "Open Day…" : "Edit This Day…", action: onEdit)
            Button("Review Sources…", action: onReview)
        }
        .task(id: dayClips.first.map { store.thumbnailKey(for: $0) }) {
            if let first = dayClips.first {
                let image = await store.thumbnail(for: first)
                // The load suspends; if the day's first clip changed meanwhile
                // (e.g. the project was switched, clearing this day's clips),
                // this task was cancelled and a fresh one set the new value —
                // don't clobber it with the now-stale image.
                guard !Task.isCancelled else { return }
                thumbnail = image
            } else {
                thumbnail = nil
            }
        }
    }


    /// Day number plus a `count · length` badge for clips already picked on
    /// this day. Scrim pills (rather than a full-width gradient over the
    /// thumbnail) keep both legible on any photo.
    private var header: some View {
        HStack(alignment: .top) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.callout.bold())
                .foregroundStyle(hasThumbnail ? .white : Color.primary)
                .padding(.horizontal, hasThumbnail ? 6 : 0)
                .padding(.vertical, hasThumbnail ? 1 : 0)
                .background {
                    if hasThumbnail { Capsule().fill(.black.opacity(0.55)) }
                }
            Spacer()
            if !dayClips.isEmpty {
                let total = dayClips.reduce(0) { $0 + $1.trimmedDuration }
                Button { showClipsPopover = true } label: {
                    Text("\(dayClips.count) · \(formatDurationShort(total))")
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(.blue))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("See this day's clips")
                .popover(isPresented: $showClipsPopover, arrowEdge: .bottom) {
                    clipsPopover
                }
            }
        }
    }

    /// The badge popover: the day's picked clips as a filmstrip, a peek
    /// without opening the day window. Clicking a thumbnail jumps straight
    /// to editing that clip.
    private var clipsPopover: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(dayClips) { clip in
                    Button {
                        showClipsPopover = false
                        openWindow(value: ReviewRequest(day: day, startClipID: clip.id))
                    } label: {
                        TimelineClipThumb(clip: clip)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .frame(width: min(CGFloat(dayClips.count) * 132 + 12, 566), height: 90)
        .environmentObject(store)
    }

    /// What's still available to review for this day, from the source folders:
    /// video count + combined length and photo count. Shown regardless of
    /// whether any clip has been picked.
    @ViewBuilder
    private var availabilityFooter: some View {
        let avail = store.availability(on: day)
        if !avail.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                if avail.videoCount > 0 {
                    Label {
                        Text("\(avail.videoCount) · \(formatDurationShort(avail.videoDuration))")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "video.fill")
                    }
                }
                if avail.photoCount > 0 {
                    Label("\(avail.photoCount)", systemImage: "photo.fill")
                }
            }
            .font(.caption2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(hasThumbnail ? .white : .secondary)
            .padding(.horizontal, hasThumbnail ? 5 : 0)
            .padding(.vertical, hasThumbnail ? 2 : 0)
            .background {
                if hasThumbnail {
                    RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.45))
                }
            }
        }
    }
}

// MARK: - Timeline

/// A run of consecutive clip-less days that still have source footage waiting —
/// the timeline's "to-do" rows. `availability` is the whole run's tally.
private struct GapRun {
    let start: Date
    let end: Date
    let dayCount: Int
    let availability: DayAvailability
}

/// One row of a timeline month section: a day that has clips, or the gap run
/// between them.
private enum TimelineRow {
    case day(Date)
    case gap(GapRun)
}

/// One month's section in the Timeline: its first moment + its rows (ascending
/// day rows with gap runs folded in).
private struct TimelineMonth {
    let start: Date
    let rows: [TimelineRow]
}

/// Where everything in the Timeline sits, in scroll-content points. Every
/// element has a fixed height (month header, day row, gap row), so this is
/// computed from the data alone — nothing is measured at runtime and the
/// content height is exact.
///
/// This replaced a `LazyVStack` (pinned month headers, rows reporting their
/// positions through a preference). With thousands of rows of very different
/// heights, the lazy stack's size *estimates* kept changing as it realized
/// rows near the end of the content, which moved the clamped scroll offset,
/// which realized other rows… — its placement/prefetch pass never settled and
/// the app hung (beach ball) when scrolling into the last weeks of a large
/// project. Here the scroll view only ever renders the handful of elements
/// that intersect the viewport, at positions known up front.
private struct TimelineGeometry {
    enum Kind {
        case header(month: Int)
        case day(Date)
        case gap(GapRun)
    }
    struct Item: Identifiable {
        let id: String
        let kind: Kind
        let month: Int
        let y: CGFloat
        let height: CGFloat
        var maxY: CGFloat { y + height }
    }

    let items: [Item]
    /// Index into `items` of each month's header.
    let headerIndex: [Int]
    let totalHeight: CGFloat
    /// Changes whenever the layout does (rows added/removed/resized).
    var signature: [CGFloat] { [totalHeight, CGFloat(items.count)] }

    init(months: [TimelineMonth], dayHeight: CGFloat) {
        var items: [Item] = []
        var headerIndex: [Int] = []
        var y: CGFloat = 0
        for (m, month) in months.enumerated() {
            headerIndex.append(items.count)
            items.append(Item(id: TimelineBody.monthID(month.start), kind: .header(month: m),
                              month: m, y: y, height: TimelineBody.headerHeight))
            y += TimelineBody.headerHeight
            for row in month.rows {
                switch row {
                case .day(let day):
                    items.append(Item(id: TimelineBody.dayRowID(day), kind: .day(day),
                                      month: m, y: y, height: dayHeight))
                    y += dayHeight
                case .gap(let run):
                    items.append(Item(id: "gap-\(run.start.timeIntervalSinceReferenceDate)",
                                      kind: .gap(run), month: m, y: y,
                                      height: TimelineBody.gapHeight))
                    y += TimelineBody.gapHeight
                }
            }
        }
        self.items = items
        self.headerIndex = headerIndex
        self.totalHeight = y
    }

    /// Index of the first item whose bottom edge is below `y` (the item at `y`),
    /// clamped to the last item.
    func index(at y: CGFloat) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].maxY <= y { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, items.count - 1)
    }

    /// The day row sitting at `y` (the line just under the sticky month
    /// header): the last day whose top is at or above it, else the next one.
    func day(at y: CGFloat) -> Date? {
        guard !items.isEmpty else { return nil }
        let start = index(at: y)
        for i in stride(from: start, through: 0, by: -1) {
            if case .day(let day) = items[i].kind, items[i].y <= y + 0.5 { return day }
        }
        for i in start..<items.count {
            if case .day(let day) = items[i].kind { return day }
        }
        return nil
    }

    func item(forDay day: Date) -> Item? {
        let id = TimelineBody.dayRowID(day)
        return items.first { $0.id == id }
    }
}

/// What the timeline needs from the scroll position, kept in a class so a
/// frame of scrolling doesn't re-render anything unless one of the *derived*
/// values changes (which rows to render, the sticky header). Only `rendered`
/// and `sticky` are observed.
@Observable @MainActor
private final class TimelineViewport {
    /// Content y at the top of the visible area (below any toolbar inset), the
    /// visible height, and the top content inset (for converting a content y
    /// into a `ScrollPosition` offset).
    @ObservationIgnored var top: CGFloat = 0
    @ObservationIgnored var height: CGFloat = 0
    /// The element at the top of the view and how far into it the top edge
    /// is. When the content changes above the viewport (the source scan
    /// finishing adds gap rows, a picked clip turns a gap into a day, the
    /// zoom changes), the view is re-scrolled to keep this in place. `layout`
    /// is the `TimelineGeometry.signature` it was taken against.
    @ObservationIgnored var anchor: (id: String, delta: CGFloat, layout: [CGFloat])?
    /// Where a scroll this view issued (to restore the anchor) should land.
    /// Until it does, position reports are from before it applied and must
    /// not re-anchor (a few reports at most — a user scroll wins after that).
    @ObservationIgnored var expectedTop: (y: CGFloat, reports: Int)?
    /// Indices of the items to render (those near the viewport).
    var rendered: Range<Int> = 0..<0
    /// The month pinned at the top, and how far the next month's header has
    /// pushed it up (≤ 0).
    var sticky = Sticky()

    struct Sticky: Equatable {
        var month: Int?
        var push: CGFloat = 0
    }
}

/// Recomputes the Timeline's month sections (and their geometry) only when the
/// library's clips or sources change, the day rolls over, or the thumbnail
/// zoom changes — not on every render (scrolling re-renders as rows come and
/// go).
@MainActor
private final class TimelineLayoutCache {
    struct MonthsKey: Equatable {
        let revision: Int
        let today: Date
    }
    var monthsKey: MonthsKey?
    var months: [TimelineMonth] = []
    var geometryKey: (months: MonthsKey, dayHeight: CGFloat)?
    var geometry: TimelineGeometry?
}

/// The Timeline: the calendar's sibling browsing view (toggled in the toolbar).
/// One continuous scroll across the whole project — every day that has clips is
/// a row of that day's clip thumbnails plus its captions, grouped
/// under sticky month headers, with gap rows marking days that still have
/// unreviewed footage. Clicking a clip opens the day editor on it; arrow keys
/// move a selection like the calendar grid's (Return opens, Space previews).
///
/// The scroll content is laid out by hand (`TimelineGeometry`): fixed-height
/// rows at precomputed positions, only the ones near the viewport rendered.
struct TimelineBody: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    /// The month the calendar is on, so the timeline opens scrolled there.
    let displayedMonth: Date
    /// Reports the topmost day currently scrolled into view (so the Soundtrack
    /// can open on the same stretch of time). Updated only when the day changes.
    @Binding var topVisibleDay: Date?
    /// Clicking a clip — opens the day window on it.
    var onOpenClip: (Clip) -> Void

    /// Thumbnail zoom (1 = the 124×70 base size), shared across projects.
    @AppStorage("timelineThumbScale") private var thumbScale = 1.0
    /// Keyboard selection: a content day + a clip index within it. ↑/↓ step
    /// across days, ←/→ within a day. nil until the first arrow press (or a
    /// clip click) anchors it.
    @State private var selectedDay: Date?
    @State private var selectedClipIndex = 0
    @FocusState private var focused: Bool
    @State private var position = ScrollPosition(edge: .top)
    @State private var viewport = TimelineViewport()
    @State private var layoutCache = TimelineLayoutCache()
    /// The width the rows are laid out in: measured from a full-width spacer
    /// in the scroll content (so it excludes a legacy scroller), which doesn't
    /// depend on the rows — rows never measure themselves.
    @State private var rowWidth: CGFloat = 0

    private var calendar: Calendar { Calendar.current }

    /// Fixed element heights (see `TimelineGeometry`). A day row's height
    /// follows the thumbnail zoom: the filmstrip (thumb + 4) + 20 padding + 1
    /// divider — its date column and up-to-3 caption lines fit within that
    /// even at the smallest zoom.
    static let headerHeight: CGFloat = 40
    static let gapHeight: CGFloat = 38
    private var dayRowHeight: CGFloat {
        (TimelineClipThumb.baseSize.height * thumbScale).rounded(.up) + 25
    }
    /// How far beyond the viewport rows are rendered, so thumbnails are
    /// already loading when they scroll in.
    private static let renderMargin: CGFloat = 500

    /// The identity of a day's row.
    static func dayRowID(_ day: Date) -> String {
        "day-\(day.timeIntervalSinceReferenceDate)"
    }

    /// The identity of a month section (its header). A distinct prefix keeps it
    /// from colliding with the section's first day row, whose startOfDay is
    /// the same instant.
    static func monthID(_ start: Date) -> String {
        "month-\(start.timeIntervalSinceReferenceDate)"
    }

    /// Days with content (oldest first) grouped into consecutive month
    /// sections, each month's clip-less-but-reviewable days folded in as gaps,
    /// plus where each element sits. Cached (see `TimelineLayoutCache`).
    private func layout() -> (months: [TimelineMonth], geometry: TimelineGeometry) {
        let key = TimelineLayoutCache.MonthsKey(revision: store.contentRevision,
                                                today: Date().dayKey)
        if layoutCache.monthsKey != key {
            layoutCache.months = computeMonths(today: key.today)
            layoutCache.monthsKey = key
        }
        let dayHeight = dayRowHeight
        if let cached = layoutCache.geometry, let gk = layoutCache.geometryKey,
           gk.months == key, gk.dayHeight == dayHeight {
            return (layoutCache.months, cached)
        }
        let geometry = TimelineGeometry(months: layoutCache.months, dayHeight: dayHeight)
        layoutCache.geometry = geometry
        layoutCache.geometryKey = (key, dayHeight)
        return (layoutCache.months, geometry)
    }

    private func computeMonths(today: Date) -> [TimelineMonth] {
        let contentDays = store.contentDays()
        guard !contentDays.isEmpty else { return [] }
        var grouped: [(start: Date, days: [Date])] = []
        for day in contentDays {
            let month = calendar.dateInterval(of: .month, for: day)?.start ?? day
            if grouped.last?.start == month {
                grouped[grouped.count - 1].days.append(day)
            } else {
                grouped.append((month, [day]))
            }
        }
        return grouped.map { group in
            TimelineMonth(start: group.start,
                          rows: rows(inMonthStarting: group.start,
                                     contentDays: Set(group.days), today: today))
        }
    }

    /// One month's row list: its content days in order, with runs of
    /// consecutive clip-less days that have source footage folded in as gap
    /// rows — the "still to review" prompts. Gaps never reach past today; a
    /// day with neither clips nor sources splits a run and simply doesn't
    /// appear.
    private func rows(inMonthStarting monthStart: Date, contentDays: Set<Date>,
                      today: Date) -> [TimelineRow] {
        guard let interval = calendar.dateInterval(of: .month, for: monthStart) else {
            return contentDays.sorted().map(TimelineRow.day)
        }
        var rows: [TimelineRow] = []
        var runStart: Date?
        var runEnd: Date?
        var runDays = 0
        var runAvailability = DayAvailability()
        func flushRun() {
            if let runStart, let runEnd {
                rows.append(.gap(GapRun(start: runStart, end: runEnd,
                                        dayCount: runDays, availability: runAvailability)))
            }
            runStart = nil; runEnd = nil; runDays = 0; runAvailability = DayAvailability()
        }
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            if contentDays.contains(day) {
                flushRun()
                rows.append(.day(day))
            } else if day <= today {
                let avail = store.availability(on: day)
                if avail.isEmpty {
                    flushRun()
                } else {
                    if runStart == nil { runStart = day }
                    runEnd = day
                    runDays += 1
                    runAvailability.videoCount += avail.videoCount
                    runAvailability.videoDuration += avail.videoDuration
                    runAvailability.photoCount += avail.photoCount
                }
            } else {
                flushRun()
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        flushRun()
        return rows
    }

    /// The scroll position, as the content y at the top of the visible area
    /// (below the toolbar) and the visible height.
    private struct ScrollSnapshot: Equatable {
        var top: CGFloat
        var height: CGFloat
    }

    var body: some View {
        let layout = self.layout()
        let months = layout.months
        let geometry = layout.geometry
        if months.isEmpty {
            emptyState
        } else {
            let jumpTargets = months.map { (id: Self.monthID($0.start), start: $0.start) }
            ScrollView {
                ZStack(alignment: .topLeading) {
                    // Sizes the content (exact height) and measures the row
                    // width — independent of the rows themselves.
                    Color.clear
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .frame(height: geometry.totalHeight)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            rowWidth = width
                        }
                    ForEach(renderedItems(geometry)) { item in
                        itemView(item, months: months, geometry: geometry,
                                 jumpTargets: jumpTargets)
                            // Exactly the offered width: min 0 so a row sized
                            // from `rowWidth` never props the scroll view
                            // wider than its window (a legacy scroller would
                            // otherwise be added on top of it).
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .frame(height: item.height)
                            .offset(y: item.y)
                    }
                }
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: ScrollSnapshot.self) { geo in
                ScrollSnapshot(top: geo.contentOffset.y + geo.contentInsets.top,
                               height: geo.containerSize.height
                                   - geo.contentInsets.top - geo.contentInsets.bottom)
            } action: { _, snapshot in
                viewport.height = snapshot.height
                if let expected = viewport.expectedTop {
                    if abs(snapshot.top - expected.y) <= 1 || expected.reports >= 3 {
                        viewport.expectedTop = nil
                    } else {
                        viewport.expectedTop = (expected.y, expected.reports + 1)
                        return
                    }
                }
                viewport.top = snapshot.top
                if let anchor = viewport.anchor, anchor.layout != geometry.signature {
                    // The layout changed under the scroll position: keep the
                    // anchor in view rather than re-anchoring on whatever
                    // moved into its place.
                    restoreAnchor(geometry)
                } else {
                    updateViewport(geometry)
                    viewport.anchor = anchor(at: snapshot.top, geometry)
                }
            }
            // New rows, a zoom change…: everything below the change moves, so
            // keep what was at the top of the view there.
            .onChange(of: geometry.signature) { _, _ in
                restoreAnchor(geometry)
            }
            .overlay(alignment: .top) {
                if let m = viewport.sticky.month, months.indices.contains(m) {
                    TimelineMonthHeader(month: months[m].start,
                                        jumpTargets: jumpTargets,
                                        onJump: { jump(to: $0, geometry) })
                        .frame(height: Self.headerHeight)
                        .offset(y: viewport.sticky.push)
                        .clipped()
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onMoveCommand(perform: moveSelection)
            .onKeyPress(.return) { openSelectedClip() }
            .onKeyPress(.space) { previewSelectedDay() }
            .onKeyPress(.escape) {
                guard selectedDay != nil else { return .ignored }
                selectedDay = nil
                return .handled
            }
            .onChange(of: selectedDay) { _, day in
                if let day { reveal(day, geometry) }
            }
            .overlay(alignment: .bottomTrailing) { zoomControl }
            .onAppear {
                // Land on the month the calendar was on. Seed what's rendered
                // from there right away; the scroll geometry refines it. Focus
                // so arrow keys work right away, like the calendar grid.
                let target = targetMonthIndex(in: months)
                let y = geometry.items[geometry.headerIndex[target]].y
                viewport.top = y
                if viewport.height == 0 { viewport.height = 1200 }
                viewport.anchor = (Self.monthID(months[target].start), 0, geometry.signature)
                updateViewport(geometry)
                scroll(toContentY: y)
                DispatchQueue.main.async {
                    focused = true
                    scroll(toContentY: y)
                }
            }
        }
    }

    /// The items to render: those within `renderMargin` of the viewport.
    private func renderedItems(_ geometry: TimelineGeometry) -> [TimelineGeometry.Item] {
        let range = viewport.rendered.clamped(to: geometry.items.indices)
        return Array(geometry.items[range])
    }

    /// Re-derives, from the current scroll position, which items to render,
    /// the sticky month header (and its push-up as the next header arrives),
    /// and the topmost visible day. Each is written only when it changes.
    private func updateViewport(_ geometry: TimelineGeometry) {
        guard !geometry.items.isEmpty else { return }
        let top = viewport.top
        let first = geometry.index(at: max(0, top - Self.renderMargin))
        let last = geometry.index(at: top + viewport.height + Self.renderMargin)
        let rendered = first..<(last + 1)
        if viewport.rendered != rendered { viewport.rendered = rendered }

        // The sticky header: the month whose section spans the top edge, pushed
        // up by the next month's header as it arrives.
        let month = geometry.items[geometry.index(at: max(0, top))].month
        var push: CGFloat = 0
        if month + 1 < geometry.headerIndex.count {
            let nextHeaderY = geometry.items[geometry.headerIndex[month + 1]].y
            push = min(0, (nextHeaderY - top - Self.headerHeight).rounded())
        }
        let sticky = TimelineViewport.Sticky(month: month, push: push)
        if viewport.sticky != sticky { viewport.sticky = sticky }

        // The day under the sticky header (for the Soundtrack's anchor and
        // the keyboard selection's starting point).
        if let day = geometry.day(at: top + Self.headerHeight), day != topVisibleDay {
            topVisibleDay = day
        }
    }

    /// Scrolls so content y `y` sits at the top of the visible area (below
    /// the toolbar — `ScrollPosition` already accounts for the inset).
    private func scroll(toContentY y: CGFloat) {
        position.scrollTo(y: max(0, y))
    }

    /// The element at content y `top`, and how far into it `top` is.
    private func anchor(at top: CGFloat, _ geometry: TimelineGeometry)
        -> (id: String, delta: CGFloat, layout: [CGFloat])? {
        guard !geometry.items.isEmpty else { return nil }
        let item = geometry.items[geometry.index(at: max(0, top))]
        return (item.id, top - item.y, geometry.signature)
    }

    /// After the layout changed, scrolls so the element that was at the top
    /// of the view is again (see `TimelineViewport.anchor`).
    private func restoreAnchor(_ geometry: TimelineGeometry) {
        if let anchor = viewport.anchor,
           let item = geometry.items.first(where: { $0.id == anchor.id }) {
            viewport.anchor = (anchor.id, anchor.delta, geometry.signature)
            let top = item.y + anchor.delta
            if abs(top - viewport.top) > 0.5 {
                viewport.top = top
                viewport.expectedTop = (top, 0)
                scroll(toContentY: top)
            }
        } else {
            viewport.anchor = anchor(at: viewport.top, geometry)
        }
        updateViewport(geometry)
    }

    private func jump(to monthID: String, _ geometry: TimelineGeometry) {
        guard let index = geometry.headerIndex.first(where: { geometry.items[$0].id == monthID })
        else { return }
        withAnimation { scroll(toContentY: geometry.items[index].y) }
    }

    /// Scrolls just enough to bring a day's row fully into view (below the
    /// sticky header) — what `ScrollViewReader.scrollTo` did with no anchor.
    private func reveal(_ day: Date, _ geometry: TimelineGeometry) {
        guard let item = geometry.item(forDay: day) else { return }
        let visibleTop = viewport.top + Self.headerHeight
        let visibleBottom = viewport.top + viewport.height
        if item.y < visibleTop {
            scroll(toContentY: item.y - Self.headerHeight)
        } else if item.maxY > visibleBottom {
            scroll(toContentY: item.maxY - viewport.height)
        }
    }

    /// One timeline element: a month header, a day's strip or a gap run.
    @ViewBuilder
    private func itemView(_ item: TimelineGeometry.Item, months: [TimelineMonth],
                          geometry: TimelineGeometry,
                          jumpTargets: [(id: String, start: Date)]) -> some View {
        switch item.kind {
        case .header(let m):
            TimelineMonthHeader(month: months[m].start,
                                jumpTargets: jumpTargets,
                                onJump: { jump(to: $0, geometry) })
        case .day(let day):
            TimelineDayRow(day: day,
                           rowWidth: rowWidth,
                           thumbScale: thumbScale,
                           selectedClipID: selectedClipID(on: day)) { clip in
                select(clip, on: day)
                onOpenClip(clip)
            }
        case .gap(let run):
            TimelineGapRow(run: run)
        }
    }

    // MARK: Keyboard selection

    /// Arrow keys: ↑/↓ step across content days, ←/→ across a day's clips.
    /// The first press only anchors the selection at the day scrolled to the
    /// top (or the first), without moving it — the calendar grid's behavior.
    private func moveSelection(_ direction: MoveCommandDirection) {
        let days = store.contentDays()
        guard !days.isEmpty else { return }
        guard let current = selectedDay, let index = days.firstIndex(of: current) else {
            selectedDay = topVisibleDay.flatMap { top in days.first { $0 >= top } } ?? days.first
            selectedClipIndex = 0
            return
        }
        switch direction {
        case .up: if index > 0 { selectedDay = days[index - 1] }
        case .down: if index + 1 < days.count { selectedDay = days[index + 1] }
        case .left: selectedClipIndex -= 1
        case .right: selectedClipIndex += 1
        @unknown default: return
        }
        clampClipIndex()
    }

    private func clampClipIndex() {
        guard let selectedDay else { return }
        let count = store.clips(on: selectedDay).count
        selectedClipIndex = min(max(0, selectedClipIndex), max(0, count - 1))
    }

    /// The keyboard-selected clip if it sits on this day (drives the ring).
    private func selectedClipID(on day: Date) -> UUID? {
        guard selectedDay == day else { return nil }
        let clips = store.clips(on: day)
        guard clips.indices.contains(selectedClipIndex) else { return nil }
        return clips[selectedClipIndex].id
    }

    /// A clicked clip also anchors the keyboard selection on it.
    private func select(_ clip: Clip, on day: Date) {
        selectedDay = day
        selectedClipIndex = store.clips(on: day)
            .firstIndex { $0.id == clip.id } ?? 0
    }

    private func openSelectedClip() -> KeyPress.Result {
        guard let selectedDay else { return .ignored }
        let clips = store.clips(on: selectedDay)
        guard !clips.isEmpty else { return .ignored }
        onOpenClip(clips[min(selectedClipIndex, clips.count - 1)])
        return .handled
    }

    private func previewSelectedDay() -> KeyPress.Result {
        guard let selectedDay else { return .ignored }
        openWindow(value: PreviewRequest(range: .custom(start: selectedDay, end: selectedDay),
                                         includeBookends: false))
        return .handled
    }

    /// Floating thumbnail-size slider, bottom-right over the scroll.
    private var zoomControl: some View {
        HStack(spacing: 8) {
            Text("S").font(.caption2)
            Slider(value: $thumbScale, in: 0.75...2)
                .frame(width: 90)
                .controlSize(.mini)
            Text("L").font(.callout)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .padding(12)
        .help("Thumbnail size")
    }

    /// The month section to open on: the one containing `displayedMonth`, else
    /// the nearest earlier month with content, else the first. (`months` is
    /// non-empty here — the empty case returns early.)
    private func targetMonthIndex(in months: [TimelineMonth]) -> Int {
        let wanted = calendar.dateInterval(of: .month, for: displayedMonth)?.start ?? displayedMonth
        if let exact = months.firstIndex(where: { $0.start == wanted }) { return exact }
        return months.lastIndex(where: { $0.start <= wanted }) ?? 0
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No clips yet")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Section header for a month in the Timeline (also drawn pinned at the top
/// while scrolling through that month): the month + year (a menu
/// jumping to any other month, or today's), a Preview button rendering the
/// month, and the month's picked-clip tally (count + total length).
private struct TimelineMonthHeader: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    let month: Date
    /// Every month section in the timeline (id + start), oldest first — the
    /// jump menu's entries; `onJump` scrolls to the chosen section id.
    var jumpTargets: [(id: String, start: Date)] = []
    var onJump: (String) -> Void = { _ in }

    var body: some View {
        let clips = store.clips(inMonthOf: month)
        let total = clips.reduce(0) { $0 + $1.trimmedDuration }
        HStack(spacing: 12) {
            Menu {
                if let todayID = todayTargetID {
                    Button("Today") { onJump(todayID) }
                    Divider()
                }
                ForEach(jumpTargets, id: \.id) { target in
                    Button(target.start.formatted(.dateTime.month(.wide).year())) {
                        onJump(target.id)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(month.formatted(.dateTime.month(.wide).year()))
                        .font(.title3.bold())
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Jump to another month")

            Button {
                openWindow(value: PreviewRequest(range: .month(month)))
            } label: {
                Label("Preview", systemImage: "play.fill")
            }
            .controlSize(.small)
            .help("Preview this month's video — clips, cover and ending, like the export")

            Spacer()
            Text("\(clips.count) clips · \(formatDurationShort(total))")
                .foregroundStyle(.secondary)
                .font(.callout.monospacedDigit())
        }
        .padding(.horizontal)
        // Fills the fixed height the timeline lays it out in.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.bar)
    }

    /// The section holding today's month, or the nearest earlier one.
    private var todayTargetID: String? {
        guard let todayMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start
        else { return nil }
        return (jumpTargets.last { $0.start <= todayMonth } ?? jumpTargets.first)?.id
    }
}

/// One day in the Timeline: a date column (weekday + day number + a picked
/// tally), a horizontally scrolling strip of the day's clip thumbnails, and
/// the day's captions filling the space beside it. Hovering offers the
/// calendar cell's ▶ day preview; right-click gets its context menu.
private struct TimelineDayRow: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    let day: Date
    /// The width the row is laid out in (the timeline's content width), used
    /// to split space between the filmstrip and the caption block
    /// deterministically (a greedy ScrollView would otherwise squeeze the text
    /// out entirely). Passed in rather than measured here: a row measuring its
    /// own width would feed that width back into its own layout.
    let rowWidth: CGFloat
    var thumbScale: Double = 1
    /// The keyboard-selected clip on this day (accent ring), if any.
    var selectedClipID: UUID?
    var onOpenClip: (Clip) -> Void

    @State private var hovering = false

    private var calendar: Calendar { Calendar.current }
    private var thumbWidth: CGFloat { TimelineClipThumb.baseSize.width * thumbScale }
    private var thumbHeight: CGFloat { TimelineClipThumb.baseSize.height * thumbScale }
    private static let thumbSpacing: CGFloat = 8
    /// The row's fixed leading chrome: horizontal padding + date column + one
    /// HStack spacing. Mirrors the layout constants below.
    private static let fixedLeading: CGFloat = 32 + 56 + 14
    /// The "+n" chip's fixed width (fits "+999"), so the space reserved for it
    /// is exactly what it takes — it's never squeezed into wrapping.
    private static let chipWidth: CGFloat = 44

    var body: some View {
        let clips = store.clips(on: day)
        let isToday = day.isSameDay(as: Date())
        let captions = clips.map(\.caption).filter { !$0.isEmpty }
        let hasText = !captions.isEmpty
        let layout = stripLayout(clipCount: clips.count, hasText: hasText)
        HStack(alignment: .center, spacing: 14) {
            dateColumn(clips: clips, isToday: isToday)
            strip(clips: clips, layout: layout)
            if layout.hidden > 0 {
                moreChip(layout.hidden)
            }
            if hasText {
                dayText(captions: captions)
            }
        }
        // Leading-aligned in the full row width (instead of a trailing Spacer,
        // whose stack spacing the width budget below would also have to
        // account for), vertically centered in the fixed row height the
        // timeline lays it out in.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal)
        .overlay(alignment: .bottom) { Divider() }
        .background(Color.accentColor.opacity((isToday ? 0.06 : 0) + (hovering ? 0.04 : 0)))
        .overlay(alignment: .trailing) {
            if hovering, !clips.isEmpty {
                previewButton.padding(.trailing, 10)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit This Day…") { openWindow(value: ReviewRequest(day: day)) }
            Button("Review Sources…") { openWindow(value: ReviewRequest(day: day, focusSources: true)) }
            Divider()
            Button("Preview Day") { previewDay() }
        }
    }

    private func dateColumn(clips: [Clip], isToday: Bool) -> some View {
        VStack(spacing: 0) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption)
                .foregroundStyle(calendar.isDateInWeekend(day)
                                 ? AnyShapeStyle(Color.accentColor.opacity(0.85))
                                 : AnyShapeStyle(.secondary))
            Text("\(calendar.component(.day, from: day))")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(isToday ? Color.accentColor : .primary)
            let total = clips.reduce(0) { $0 + $1.trimmedDuration }
            Text("\(clips.count) · \(formatDurationShort(total))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(width: 56)
    }

    private func strip(clips: [Clip],
                       layout: (width: CGFloat?, hidden: Int, contentWidth: CGFloat)) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Self.thumbSpacing) {
                ForEach(clips) { clip in
                    Button { onOpenClip(clip) } label: {
                        TimelineClipThumb(clip: clip, width: thumbWidth, height: thumbHeight,
                                          isSelected: clip.id == selectedClipID)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(width: layout.width, alignment: .leading)
        .frame(maxWidth: layout.width == nil ? layout.contentWidth : nil, alignment: .leading)
        .mask {
            // Fade the strip's cut edge so hidden clips read as "more",
            // not a hard crop.
            if layout.hidden > 0 {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 40)
                }
            } else {
                Rectangle()
            }
        }
    }

    /// How wide the filmstrip may be and how many clips that hides. The strip
    /// is width-capped (rather than left greedy) so the caption block keeps a
    /// readable minimum; when clips overflow the cap, room for the "+n" chip
    /// is carved out too. Before the row width is measured (width nil), the
    /// strip just hugs its content.
    private func stripLayout(clipCount: Int, hasText: Bool)
        -> (width: CGFloat?, hidden: Int, contentWidth: CGFloat) {
        let contentWidth = CGFloat(clipCount) * thumbWidth
            + CGFloat(max(0, clipCount - 1)) * Self.thumbSpacing
        guard rowWidth > 0, clipCount > 0 else { return (nil, 0, contentWidth) }
        let available = rowWidth - Self.fixedLeading
        let textMinimum: CGFloat = hasText ? min(320, max(200, available * 0.35)) + 14 : 0
        var cap = available - textMinimum
        if contentWidth > cap { cap -= Self.chipWidth + 14 }  // the "+n" chip + its spacing
        let width = max(thumbWidth, min(contentWidth, cap))
        let perThumb = thumbWidth + Self.thumbSpacing
        let visible = max(1, Int(((width + Self.thumbSpacing) / perThumb).rounded(.down)))
        return (width, max(0, clipCount - visible), contentWidth)
    }

    /// "+n" for clips past the strip's cap; clicking opens the day window.
    private func moreChip(_ hidden: Int) -> some View {
        Button { openWindow(value: ReviewRequest(day: day)) } label: {
            Text("+\(hidden)")
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.quaternary.opacity(0.6)))
                .frame(width: Self.chipWidth)
        }
        .buttonStyle(.plain)
        .help("\(hidden) more clip\(hidden == 1 ? "" : "s") — open the day to see them all")
    }

    /// The day's captions, laid beside the filmstrip — so the timeline reads
    /// like a diary instead of leaving the row's right empty.
    private func dayText(captions: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(captions.prefix(3).enumerated()), id: \.offset) { _, caption in
                Text(caption)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private var previewButton: some View {
        Button(action: previewDay) {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.white, .black.opacity(0.55))
        }
        .buttonStyle(.plain)
        .help("Preview this day's clips, stitched like the final video")
    }

    private func previewDay() {
        openWindow(value: PreviewRequest(range: .custom(start: day, end: day),
                                         includeBookends: false))
    }
}

/// A gap row in the Timeline: a run of days with no clips but with source
/// footage waiting — a compact prompt with the run's availability tally and a
/// jump into reviewing it.
private struct TimelineGapRow: View {
    @Environment(\.openWindow) private var openWindow
    let run: GapRun

    private var calendar: Calendar { Calendar.current }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 0) {
                if run.dayCount == 1 {
                    Text(run.start.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(dayLabel)
                    .font(.callout.bold().monospacedDigit())
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: 56)

            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Button("Review Sources…") {
                openWindow(value: ReviewRequest(day: run.start, focusSources: true))
            }
            .controlSize(.small)
            .help("Open the day window on this footage")
        }
        .padding(.horizontal)
        // Fills the fixed height the timeline lays it out in.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { Divider() }
        .background(Color.orange.opacity(0.05))
    }

    private var dayLabel: String {
        let start = calendar.component(.day, from: run.start)
        guard run.dayCount > 1 else { return "\(start)" }
        return "\(start)–\(calendar.component(.day, from: run.end))"
    }

    private var message: String {
        var parts: [String] = []
        if run.availability.videoCount > 0 {
            parts.append("\(run.availability.videoCount) video\(run.availability.videoCount == 1 ? "" : "s") · \(formatDurationShort(run.availability.videoDuration))")
        }
        if run.availability.photoCount > 0 {
            parts.append("\(run.availability.photoCount) photo\(run.availability.photoCount == 1 ? "" : "s")")
        }
        let what = parts.joined(separator: ", ")
        return run.dayCount == 1
            ? "No clip yet — \(what) available"
            : "\(run.dayCount) days without clips — \(what) available"
    }
}

/// A clip thumbnail in the Timeline strip: a 16:9 box (the timeline's zoom
/// scales it) with the clip's kind + trimmed length, mirroring the day
/// window's rail thumb. `isSelected` is the timeline's keyboard selection.
private struct TimelineClipThumb: View {
    @EnvironmentObject var store: LibraryStore
    let clip: Clip
    var width: CGFloat = TimelineClipThumb.baseSize.width
    var height: CGFloat = TimelineClipThumb.baseSize.height
    var isSelected = false

    static let baseSize = CGSize(width: 124, height: 70)

    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Color.black.opacity(0.15)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            HStack(spacing: 2) {
                Image(systemName: clip.isCard ? "rectangle.on.rectangle.angled"
                                              : (clip.kind == .photo ? "photo" : "video"))
                Text(formatDurationShort(clip.trimmedDuration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 2)
            .padding(5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isSelected || hovering ? Color.accentColor : Color.black.opacity(0.12),
                        lineWidth: isSelected ? 2.5 : (hovering ? 2 : 0.5))
        )
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .help(tooltip)
        .task(id: store.thumbnailKey(for: clip)) { image = await store.thumbnail(for: clip) }
    }

    private var tooltip: String {
        var parts: [String] = []
        if !clip.caption.isEmpty { parts.append(clip.caption) }
        parts.append("Click to edit")
        return parts.joined(separator: "\n")
    }
}

// MARK: - Create Video (range + preview + export)

/// How the Create Video window scopes which clips go into the video. Mirrors
/// `RenderRange`'s cases as a flat, selectable value for the mode picker.
enum RenderMode: String, CaseIterable, Identifiable {
    case month, year, all, custom
    var id: String { rawValue }

    var label: String {
        switch self {
        case .month: return "Month"
        case .year: return "Year"
        case .all: return "All"
        case .custom: return "Custom"
        }
    }

    init(_ range: RenderRange) {
        switch range {
        case .month: self = .month
        case .year: self = .year
        case .all: self = .all
        case .custom: self = .custom
        }
    }

    /// A range for this mode seeded from whatever the user had selected, so
    /// switching Month↔Year keeps the year and Custom starts on that month.
    func seededRange(from current: RenderRange) -> RenderRange {
        let cal = Calendar.current
        let anchor = current.anchorDate
        switch self {
        case .month: return .month(anchor)
        case .year: return .year(anchor)
        case .all: return .all
        case .custom:
            let interval = cal.dateInterval(of: .month, for: anchor)
            let start = interval?.start ?? anchor.dayKey
            let end = interval.flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) } ?? start
            return .custom(start: start, end: end)
        }
    }
}

/// Single entry point for turning the project's clips into a video: pick a time
/// range, then Preview it in a window or Save it to a file. Orientation and the
/// ending fade come from Project Settings (shown read-only here). The chosen
/// range is remembered per project via `store.settings.renderRange`.
struct RenderSheet: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    /// The active range, edited locally and persisted back to the project in
    /// `onChange` (below). The controls deliberately touch only this `@State`:
    /// writing to the store *during* a view update — which a Picker's setter
    /// does — is what trips SwiftUI's "Publishing changes from within view
    /// updates" warning, so the save is deferred to `onChange` instead.
    @State private var range: RenderRange

    /// Cover/Ending card selections + their fades for the **current period**,
    /// mirrored locally and persisted back to the project in `onChange` (same
    /// deferred-save reason as `range` above). Reloaded whenever `range` changes
    /// to whatever was saved for the new period (or empty when never set).
    @State private var bookends: BookendSettings
    @State private var editingBookendFade: BookendFade?

    /// Which bookend's fade sheet is open.
    private enum BookendFade: String, Identifiable { case cover, ending; var id: String { rawValue } }

    @State private var isExporting = false
    @State private var progress = ExportProgress.saving(0)
    @State private var errorMessage: String?
    /// Details behind `errorMessage`, opened with its Details… button.
    @State private var failureReport: ExportReport?
    /// The report on screen: a failed export's, or a saved video's skipped clips.
    @State private var shownReport: ExportReport?
    /// The saved video, revealed in Finder once its report is closed.
    @State private var savedURL: URL?
    /// The running export, kept so the Cancel Export button can abort it.
    @State private var exportTask: Task<Void, Never>?
    @State private var showingProjectSettings = false

    /// Seeded from the project's remembered range (or the current month when it
    /// was never changed). Seeding in `init` rather than a `@State` default
    /// means `onChange` fires only on real edits, so an untouched window leaves
    /// `settings.renderRange` nil and keeps defaulting to the current month.
    init(initialRange: RenderRange,
         initialBookends: BookendSettings = BookendSettings()) {
        _range = State(initialValue: initialRange)
        _bookends = State(initialValue: initialBookends)
    }

    private var calendar: Calendar { Calendar.current }

    /// The clips the current range would render, in play order — also what
    /// the bookend fades cap themselves to (first/last clip length).
    private var clips: [Clip] { store.clips(in: range) }

    private func setRange(_ new: RenderRange) {
        range = new
    }

    var body: some View {
        let clips = self.clips
        let total = clips.reduce(0) { $0 + $1.trimmedDuration }
        let videoCount = clips.filter { $0.kind == .video }.count
        let photoCount = clips.count - videoCount

        VStack(alignment: .leading, spacing: 14) {
            Text("Render Video")
                .font(.title3.bold())

            rangePicker

            Divider()

            bookendPicker

            Divider()

            HStack(spacing: 12) {
                if clips.isEmpty {
                    // Explains why Preview/Save are disabled — otherwise the
                    // sheet just grays out silently on an empty range.
                    Label(emptyRangeMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Label(countLabel(videoCount, "video"), systemImage: "video.fill")
                    Label(countLabel(photoCount, "photo"), systemImage: "photo.fill")
                    Label(formatDurationShort(total), systemImage: "clock")
                }
                Spacer()
                // Orientation is applied from Project Settings; surface it here
                // so a wrong-orientation render doesn't come as a surprise.
                // fixedSize so wide stats (an all-clips render) push into the
                // spacer instead of wrapping this caption — a second line here
                // is what made the window quietly grow taller.
                Button {
                    showingProjectSettings = true
                } label: {
                    Text("\(store.settings.orientation.shortLabel) · Project Settings")
                        .font(.caption)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Videos render in \(store.settings.orientation.label). Click to change.")
            }
            .lineLimit(1)
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.secondary)

            if isExporting {
                switch progress {
                case .saving(let value):
                    ProgressView(value: value) { Text("Saving… \(Int(value * 100))%") }
                case .checkingClips(let value):
                    ProgressView(value: value) {
                        Text("Something went wrong. Looking for the clip that caused it… \(Int(value * 100))%")
                    }
                }
            }

            if let errorMessage {
                HStack(alignment: .firstTextBaseline) {
                    Text(errorMessage).foregroundStyle(.red).font(.callout)
                    if let failureReport {
                        Button("Details…") { shownReport = failureReport }
                    }
                }
            }

            // Pin the buttons to the bottom of the fixed-height sheet; the
            // occasional rows above (progress, error) eat into this
            // gap instead of resizing the window.
            Spacer(minLength: 0)

            HStack {
                Button(isExporting ? "Cancel Export" : "Cancel") {
                    if isExporting {
                        exportTask?.cancel()
                    } else {
                        dismiss()
                    }
                }
                Spacer()
                Button {
                    openWindow(value: PreviewRequest(range: range))
                } label: {
                    Label("Preview", systemImage: "play.rectangle")
                }
                .disabled(isExporting || clips.isEmpty)
                Button("Save…") { chooseDestinationAndExport(clips: clips) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isExporting || clips.isEmpty)
            }
        }
        .padding(24)
        // One constant size: minHeight is sized past the tallest content, so
        // neither the mode switch nor transient rows change the window.
        .frame(width: 480)
        .frame(minHeight: 380)
        // Esc would otherwise close the sheet mid-export (the Cancel button
        // is already disabled while exporting).
        .interactiveDismissDisabled(isExporting)
        // Persist the choice as a side effect, safely outside the view update.
        .onChange(of: range) { _, newRange in
            store.updateSettings { $0.renderRange = newRange }
            // Load the bookends saved for the new period (empty when never set),
            // so the cover/ending controls track the period the user picked.
            bookends = store.settings.bookends(for: newRange)
        }
        .onChange(of: bookends) { _, new in
            store.updateSettings { $0.setBookends(new, for: range) }
        }
        .sheet(item: $shownReport, onDismiss: {
            if let savedURL { finish(savedURL) }
        }) { ExportReportView(report: $0) }
        .sheet(isPresented: $showingProjectSettings) {
            ProjectSettingsSheet()
        }
        .sheet(item: $editingBookendFade) { which in
            switch which {
            case .cover:
                if bookends.coverCardID != nil {
                    TransitionEditorSheet(transition: $bookends.coverTransition,
                                          maxSeconds: bookends.coverDurationSeconds)
                } else {
                    ClipFadeSheet(
                        seconds: $bookends.firstClipFadeInSeconds,
                        title: "Fade In First Clip", fadeLabel: "Fade in",
                        message: "With no cover card, fade the first clip in from black at the very start of the video.",
                        maxSeconds: clips.first?.trimmedDuration ?? 0)
                }
            case .ending:
                if bookends.endingCardID != nil {
                    TransitionEditorSheet(transition: $bookends.endingTransition,
                                          maxSeconds: bookends.endingDurationSeconds)
                } else {
                    ClipFadeSheet(
                        seconds: $bookends.lastClipFadeOutSeconds,
                        title: "Fade Out Last Clip", fadeLabel: "Fade out",
                        message: "With no ending card, fade the last clip out to black at the very end of the video.",
                        maxSeconds: clips.last?.trimmedDuration ?? 0)
                }
            }
        }
    }

    // MARK: Cover / ending cards

    /// Cover and Ending selectors, each with a fade control. With a card chosen
    /// the fade applies to the card; with **None** it instead fades the first
    /// clip in / the last clip out (the video's own opening/closing fade).
    /// Persisted per period (via `onChange`) and applied by Preview/Export.
    ///
    /// Laid out as a Grid with a fixed slot per column (label / card / duration
    /// / fade) so both rows stay aligned: controls disable instead of
    /// disappearing, and the fade button has a constant width, so nothing
    /// reflows when a selection changes.
    @ViewBuilder
    private var bookendPicker: some View {
        let hasClips = !clips.isEmpty
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Cover & Ending")
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Cover")
                    cardMenu(selection: $bookends.coverCardID)
                    durationStepper($bookends.coverDurationSeconds,
                                    enabled: bookends.coverCardID != nil)
                    fadeButton(label: coverFadeLabel,
                               enabled: bookends.coverCardID != nil || hasClips,
                               help: bookends.coverCardID != nil
                                   ? "Fade this card in and/or out"
                                   : "Fade the first clip in from black") {
                        editingBookendFade = .cover
                    }
                }
                GridRow {
                    Text("Ending")
                    cardMenu(selection: $bookends.endingCardID)
                    durationStepper($bookends.endingDurationSeconds,
                                    enabled: bookends.endingCardID != nil)
                    fadeButton(label: endingFadeLabel,
                               enabled: bookends.endingCardID != nil || hasClips,
                               help: bookends.endingCardID != nil
                                   ? "Fade this card in and/or out"
                                   : "Fade the last clip out to black") {
                        editingBookendFade = .ending
                    }
                }
            }
            if store.cards.isEmpty {
                Text("No cards yet — design a cover or ending with the Cards button in the toolbar. With None, the fade still works on the first/last clip.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Fade-button label for the Cover row: the card's transition when a card is
    /// chosen, otherwise the first-clip fade-in state.
    private var coverFadeLabel: String {
        if bookends.coverCardID != nil {
            return bookends.coverTransition.isEmpty ? "Fade…" : bookends.coverTransition.summary
        }
        return bookends.firstClipFadeInSeconds > 0
            ? String(format: "Fade in %.1fs", bookends.firstClipFadeInSeconds)
            : "Fade in…"
    }

    /// Fade-button label for the Ending row (mirrors `coverFadeLabel`).
    private var endingFadeLabel: String {
        if bookends.endingCardID != nil {
            return bookends.endingTransition.isEmpty ? "Fade…" : bookends.endingTransition.summary
        }
        return bookends.lastClipFadeOutSeconds > 0
            ? String(format: "Fade out %.1fs", bookends.lastClipFadeOutSeconds)
            : "Fade out…"
    }

    private func cardMenu(selection: Binding<UUID?>) -> some View {
        Picker("", selection: selection) {
            Text("None").tag(UUID?.none)
            ForEach(store.cards) { card in
                Text(card.name).tag(UUID?.some(card.id))
            }
        }
        .labelsHidden()
        .disabled(store.cards.isEmpty)
    }

    /// Constant-width so the Cover and Ending rows stay aligned no matter what
    /// the label says ("Fade in…", "Fade out 2.0s", a transition summary, …).
    private func fadeButton(label: String, enabled: Bool, help: String,
                            _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: "circle.lefthalf.filled")
                .lineLimit(1)
                .frame(width: 110)
        }
        .disabled(!enabled)
        .help(help)
    }

    /// Compact "show for N.Ns" stepper for a Cover/Ending card's duration. The
    /// slot is always present so the row never reflows — it's disabled (value
    /// blanked) while that side is None.
    private func durationStepper(_ binding: Binding<Double>, enabled: Bool) -> some View {
        Stepper(value: binding, in: 0.5...30, step: 0.5) {
            Text(enabled ? String(format: "%.1fs", binding.wrappedValue) : "—")
                .monospacedDigit()
                .foregroundStyle(enabled ? .primary : .tertiary)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .fixedSize()
        .disabled(!enabled)
        .help("How long this card is shown")
    }

    // MARK: Range controls

    @ViewBuilder
    private var rangePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Range", selection: Binding(
                get: { RenderMode(range) },
                set: { setRange($0.seededRange(from: range)) }
            )) {
                ForEach(RenderMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // One constant-height slot for every mode's controls, so switching
            // Month/Year/All/Custom never resizes the sheet.
            ZStack(alignment: .leading) {
                switch RenderMode(range) {
                case .month:
                    let monthCounts = self.monthClipCounts
                    HStack {
                        Picker("Month", selection: monthBinding) {
                            ForEach(1...12, id: \.self) { month in
                                Text(calendar.monthSymbols[month - 1])
                                    .tag(month)
                                    .selectionDisabled(monthCounts[month - 1] == 0)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        yearPicker
                    }
                case .year:
                    yearPicker
                case .all:
                    Text("Every clip in the project, oldest first.")
                        .font(.callout).foregroundStyle(.secondary)
                case .custom:
                    HStack(spacing: 12) {
                        DatePicker("From", selection: customStartBinding,
                                   displayedComponents: .date)
                        DatePicker("To", selection: customEndBinding,
                                   in: customStart..., displayedComponents: .date)
                    }
                }
            }
            .frame(height: 28, alignment: .leading)
        }
    }

    private var yearPicker: some View {
        let yearCounts = self.yearClipCounts
        return Picker("Year", selection: yearBinding) {
            ForEach(availableYears, id: \.self) { year in
                Text(verbatim: String(year))
                    .tag(year)
                    .selectionDisabled(yearCounts[year, default: 0] == 0)
            }
        }
        .labelsHidden()
        .frame(width: 90)
    }

    /// Years offered in the month/year pickers: every year that has a clip, plus
    /// the current year and the selected range's year, ascending.
    private var availableYears: [Int] {
        var years = Set(store.clips.map { calendar.component(.year, from: $0.date) })
        years.insert(calendar.component(.year, from: Date()))
        years.insert(calendar.component(.year, from: range.anchorDate))
        return years.sorted()
    }

    /// Clip counts per month of the selected year (index 0 = January) —
    /// months with nothing to render are grayed out (unselectable) in the menu.
    private var monthClipCounts: [Int] {
        let year = calendar.component(.year, from: range.anchorDate)
        var counts = [Int](repeating: 0, count: 12)
        for clip in store.clips {
            let comps = calendar.dateComponents([.year, .month], from: clip.date)
            if comps.year == year, let month = comps.month { counts[month - 1] += 1 }
        }
        return counts
    }

    /// Clip counts per year, same idea as `monthClipCounts`.
    private var yearClipCounts: [Int: Int] {
        var counts: [Int: Int] = [:]
        for clip in store.clips {
            counts[calendar.component(.year, from: clip.date), default: 0] += 1
        }
        return counts
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func countLabel(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// Why the sheet is inert: names the empty scope ("No clips in July 2026").
    private var emptyRangeMessage: String {
        let scope: String
        switch range {
        case .all: scope = "the project"
        case .custom: scope = "this range"
        default: scope = range.label
        }
        return "No clips in \(scope)"
    }

    // MARK: Bindings into the range (writes persist via setRange)

    private var monthBinding: Binding<Int> {
        Binding(
            get: { calendar.component(.month, from: range.anchorDate) },
            set: { setRange(range.withMonth($0)) }
        )
    }

    private var yearBinding: Binding<Int> {
        Binding(
            get: { calendar.component(.year, from: range.anchorDate) },
            set: { setRange(range.withYear($0)) }
        )
    }

    private var customStart: Date {
        if case .custom(let start, _) = range { return start }
        return range.anchorDate
    }

    private var customStartBinding: Binding<Date> {
        Binding(
            get: { customStart },
            set: { newStart in
                if case .custom(_, let end) = range {
                    setRange(.custom(start: newStart, end: max(newStart, end)))
                }
            }
        )
    }

    private var customEndBinding: Binding<Date> {
        Binding(
            get: { if case .custom(_, let end) = range { return end } else { return customStart } },
            set: { newEnd in
                if case .custom(let start, _) = range {
                    setRange(.custom(start: start, end: max(start, newEnd)))
                }
            }
        )
    }

    // MARK: Export

    private func chooseDestinationAndExport(clips: [Clip]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "ClipDiary \(range.fileNameLabel).mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isExporting = true
        errorMessage = nil
        failureReport = nil
        progress = .saving(0)
        let renderSize = store.settings.orientation.size
        let (fadeInSeconds, fadeOutSeconds) = bookendClipFades(bookends)
        let creationDate = range.exportCreationDate(clips: clips)
        // Render the Cover/Ending cards now (on the main actor) so the export
        // task just splices the finished images on.
        let leading = bookend(for: bookends.coverCardID, transition: bookends.coverTransition,
                              seconds: bookends.coverDurationSeconds, renderSize: renderSize)
        let trailing = bookend(for: bookends.endingCardID, transition: bookends.endingTransition,
                               seconds: bookends.endingDurationSeconds, renderSize: renderSize)

        exportTask = Task {
            do {
                let skipped = try await Exporter.exportMovie(
                    clips: clips, store: store, outputURL: url,
                    renderSize: renderSize,
                    fadeInSeconds: fadeInSeconds, fadeOutSeconds: fadeOutSeconds,
                    creationDate: creationDate, leading: leading, trailing: trailing
                ) { value in
                    Task { @MainActor in progress = value }
                }
                isExporting = false
                Telemetry.shared.record(.videoExported(
                    range: range.kindName, clips: clips.count,
                    usesCards: leading != nil || trailing != nil))
                if skipped.isEmpty {
                    finish(url)
                } else {
                    // Finder would cover the warning, so it waits.
                    savedURL = url
                    shownReport = ExportReport(skipped: skipped, rangeLabel: range.label,
                                               clipCount: clips.count)
                }
            } catch is CancellationError {
                // User hit Cancel Export: clean up the partial file, no error.
                try? FileManager.default.removeItem(at: url)
                isExporting = false
            } catch {
                isExporting = false
                Telemetry.shared.record(.exportFailed)
                errorMessage = error.localizedDescription
                if let failure = error as? ExportFailure {
                    failureReport = ExportReport(failure: failure, skipped: failure.skipped,
                                                 rangeLabel: range.label, clipCount: clips.count)
                }
            }
        }
    }

    private func finish(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        dismiss()
    }

    private func bookend(for id: UUID?, transition: SegmentTransition,
                         seconds: Double, renderSize: CGSize) -> Bookend? {
        cardBookend(id, transition: transition, seconds: seconds, store: store, renderSize: renderSize)
    }
}

/// The render-level fades a period's bookends imply: a first-clip fade-in when
/// there's no cover card, a last-clip fade-out when there's no ending card (nil
/// = none). A chosen card supplies the opening/closing instead, so its side is
/// nil. Shared by Export and Preview so they stay in sync.
func bookendClipFades(_ b: BookendSettings) -> (fadeIn: Double?, fadeOut: Double?) {
    let fadeIn = (b.coverCardID == nil && b.firstClipFadeInSeconds > 0) ? b.firstClipFadeInSeconds : nil
    let fadeOut = (b.endingCardID == nil && b.lastClipFadeOutSeconds > 0) ? b.lastClipFadeOutSeconds : nil
    return (fadeIn, fadeOut)
}

/// Resolves a settings card id to a rendered Cover/Ending segment (nil for
/// "None" or a card that's since been deleted), shown for `seconds`. The card is
/// rendered fresh from its current document, so edits flow through. Shared by
/// Export and Preview.
@MainActor
func cardBookend(_ id: UUID?, transition: SegmentTransition, seconds: Double,
                 store: LibraryStore, renderSize: CGSize) -> Bookend? {
    guard let id, let doc = store.cards.first(where: { $0.id == id }),
          let cg = store.renderCardImage(doc, size: renderSize) else { return nil }
    return Bookend(image: cg, seconds: seconds, transition: transition)
}

// MARK: - Project settings

/// Per-project preferences: video format, ending fade, and source folders.
/// Orientation and fade here drive both Preview and Export, so neither asks
/// for a format anymore. Changes persist immediately via `store.updateSettings`.
struct ProjectSettingsSheet: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Project Settings")
                .font(.title2.bold())

            GroupBox("Video Format") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Orientation", selection: binding(\.orientation)) {
                        ForEach(ProjectSettings.Orientation.allCases) { orientation in
                            Text(orientation.label).tag(orientation)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    Text("Used for both Preview and Export.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("Source Folders") {
                SourceFoldersSection()
                    .padding(6)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 580)
    }

    /// A two-way binding into the open project's settings that persists on
    /// every write (the store exposes `settings` read-only otherwise).
    private func binding<V>(_ keyPath: WritableKeyPath<ProjectSettings, V>) -> Binding<V> {
        Binding(
            get: { store.settings[keyPath: keyPath] },
            set: { newValue in store.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }
}

// MARK: - Preview window

/// Identifies which time range a preview window shows.
struct PreviewRequest: Codable, Hashable {
    var range: RenderRange
    /// Whether to splice in the period's Cover/Ending cards and their fades (the
    /// first-clip fade-in / last-clip fade-out included). Off for the day
    /// editor's single-day preview — those bookend a whole video, not one day.
    var includeBookends: Bool = true
}

/// Identity that drives a preview rebuild: the render settings plus the clips
/// being rendered, so a preview refreshes when either changes.
private struct PreviewBuildKey: Equatable {
    let settings: ProjectSettings
    let clips: [Clip]
}

/// Plays the month's stitched composition in-app — same trims, ordering and
/// letterboxing as the export, without writing a file.
struct PreviewWindow: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let range: RenderRange
    var includeBookends: Bool = true

    @State private var built: MonthComposition?
    @State private var player: AVPlayer?
    @State private var errorMessage: String?
    /// Fraction of the composition build done (photo segments render in that
    /// pass, so big months take a while) — drives the placeholder progress bar.
    @State private var buildProgress: Double = 0
    @State private var stampText: String?
    @State private var captionText: String?
    @State private var stampObserver: Any?
    /// The date stamp's current opacity, dimmed in step with the ending fade.
    @State private var stampOpacity: Double = 1
    @State private var shownReport: ExportReport?

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.black)
                if let player {
                    PlayerView(player: player)
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.callout)
                } else {
                    // Explicit white on the black canvas — a default-colored
                    // ProgressView is black-on-black in light mode, which made
                    // the build phase look like a blank, frozen window.
                    ProgressView(value: buildProgress) {
                        Text("Preparing preview…")
                            .foregroundStyle(.white)
                    } currentValueLabel: {
                        Text("\(Int(buildProgress * 100))%")
                            .foregroundStyle(.white.opacity(0.7))
                            .monospacedDigit()
                    }
                    .tint(.white)
                    .frame(maxWidth: 240)
                }
            }
            .aspectRatio(store.settings.orientation.size, contentMode: .fit)
            // Same date stamp and caption the export burns in (the export's
            // Core Animation overlay doesn't render through AVPlayer, so the
            // preview draws them itself at matching proportions).
            .overlay {
                if stampText != nil || captionText != nil {
                    GeometryReader { geo in
                        let base = min(geo.size.width, geo.size.height)
                        let fontSize = base * DateStamp.fontFraction
                        VStack(alignment: .leading, spacing: fontSize * 0.15) {
                            if let captionText {
                                let captionSize = fontSize * DateStamp.captionFontScale
                                Text(captionText)
                                    .font(.system(size: captionSize, weight: .bold))
                                    .kerning(captionSize * DateStamp.trackingFraction)
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.6), radius: 2)
                            }
                            if let stampText {
                                Text(stampText)
                                    .font(.system(size: fontSize, weight: .bold))
                                    .kerning(fontSize * DateStamp.trackingFraction)
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.6), radius: 2)
                            }
                        }
                        .padding(.leading, base * DateStamp.leftMarginFraction)
                        .padding(.bottom, base * DateStamp.bottomMarginFraction)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .bottomLeading)
                    }
                    .opacity(stampOpacity)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let skipped = built?.skippedClips, !skipped.isEmpty {
                HStack {
                    Label(skipped.count == 1 ? "1 clip can’t be read and is left out"
                                             : "\(skipped.count) clips can’t be read and are left out",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Details…") {
                        shownReport = ExportReport(skipped: skipped, rangeLabel: range.label,
                                                   clipCount: store.clips(in: range).count,
                                                   isPreview: true)
                    }
                }
            }
        }
        .sheet(item: $shownReport) { ExportReportView(report: $0) }
        .padding(16)
        .frame(minWidth: 480, idealWidth: store.settings.orientation == .portrait ? 520 : 860,
               maxWidth: .infinity,
               minHeight: 480, idealHeight: 720, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        // Esc closes the window, matching the app's other windows. Hidden, but
        // still wired up for the keyboard shortcut.
        .background {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .hidden()
        }
        .navigationTitle("Preview \(range.label)")
        // Rebuild when the settings or the clips in range change — the latter
        // so edits made (and saved) while a preview window stays open, e.g. via
        // the day editor's "Preview Day", are reflected on the next preview.
        .task(id: PreviewBuildKey(settings: store.settings,
                                  clips: store.clips(in: range))) {
            await rebuild()
        }
        .onDisappear {
            tearDownPlayer()
            built?.cleanUp()
            built = nil
        }
    }

    private func rebuild() async {
        tearDownPlayer()
        built?.cleanUp()
        built = nil
        errorMessage = nil
        buildProgress = 0

        let clips = store.clips(in: range)
        let renderSize = store.settings.orientation.size
        let bookends = store.settings.bookends(for: range)
        let (fadeIn, fadeOut) = includeBookends ? bookendClipFades(bookends) : (nil, nil)
        let leading = includeBookends ? cardBookend(bookends.coverCardID, transition: bookends.coverTransition, seconds: bookends.coverDurationSeconds, store: store, renderSize: renderSize) : nil
        let trailing = includeBookends ? cardBookend(bookends.endingCardID, transition: bookends.endingTransition, seconds: bookends.endingDurationSeconds, store: store, renderSize: renderSize) : nil
        do {
            let built = try await Exporter.buildComposition(
                clips: clips, store: store,
                renderSize: renderSize,
                fadeInSeconds: fadeIn, fadeOutSeconds: fadeOut,
                leading: leading, trailing: trailing,
                buildProgress: { value in
                    Task { @MainActor in buildProgress = value }
                }
            )
            // A settings change cancels and restarts this task; a stale build
            // finishing late must not overwrite the newer one.
            guard !Task.isCancelled else {
                built.cleanUp()
                return
            }
            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.videoComposition
            item.audioMix = built.audioMix
            let player = AVPlayer(playerItem: item)
            self.built = built
            self.player = player
            Telemetry.shared.record(.previewWatched)

            // Track which clip is playing so the date stamp and caption follow
            // along, fading the stamp in step with that clip's transition (the
            // export's Core Animation overlay does the same to the burned-in one).
            let overlays = built.dateOverlays
            func updateOverlay(at time: CMTime) {
                let o = overlays.first { $0.timeRange.containsTime(time) }
                stampText = o.flatMap { $0.text.isEmpty ? nil : $0.text }
                captionText = o.flatMap { $0.caption.isEmpty ? nil : $0.caption }
                if let o {
                    let t = (time - o.timeRange.start).seconds
                    let dur = o.timeRange.duration.seconds
                    var opacity = 1.0
                    if o.fadeInSeconds > 0, t < o.fadeInSeconds {
                        opacity = min(opacity, t / o.fadeInSeconds)
                    }
                    if o.fadeOutSeconds > 0, t > dur - o.fadeOutSeconds {
                        opacity = min(opacity, (dur - t) / o.fadeOutSeconds)
                    }
                    stampOpacity = min(max(opacity, 0), 1)
                } else {
                    stampOpacity = 1
                }
            }
            updateOverlay(at: .zero)
            stampObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 10), queue: .main
            ) { time in
                updateOverlay(at: time)
            }

            player.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func tearDownPlayer() {
        if let stampObserver, let player {
            player.removeTimeObserver(stampObserver)
        }
        stampObserver = nil
        stampText = nil
        captionText = nil
        stampOpacity = 1
        player?.pause()
        player = nil
    }
}
