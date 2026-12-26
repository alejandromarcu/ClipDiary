# ClipDiary

## What this app is

A native macOS app (SwiftUI + AVFoundation) for making "1 second a day" style
monthly memory videos — inspired by the 1 Second Everyday (1SE) mobile app,
which has no desktop version. Built for personal use on a big screen.

Deliberate improvements over 1SE:
- Clips can be **any length** (1SE caps snippets at ~10 seconds).
- Trimming uses **in/out points dragged on a filmstrip** (cut the beginning
  AND the end), not "pick a start time + fixed duration".
- Simpler overall: no accounts, no cloud, everything local.

## Architecture (one file each)

- `ClipDiaryApp.swift` — app entry, injects `LibraryStore` as environment
  object. Owns the Sparkle updater (`SPUStandardUpdaterController`, started at
  launch) and the app-menu "Check for Updates…" item — **production builds
  only** (`AppEnvironment.updatesEnabled`); see "Distribution / auto-updates"
  and "Development vs. production builds" below. File-menu commands (replacing `.newItem`): New Project… (⌘N), Open
  Project… (⇧⌘O — plain O is the trim editor's Set Out key), Open Recent ▸ submenu
  + Clear Menu. Declares the windows: the main calendar, plus value-keyed
  WindowGroups for Preview (`PreviewRequest`), the day window (`ReviewRequest`),
  and the **Soundtrack** timeline (`SoundtrackRequest`), and id-keyed Cards /
  Keyboard Shortcuts windows.
- `AppEnvironment.swift` — which build is running: `production` (Release →
  **ClipDiary**) or `development` (Debug → **ClipDiary Dev**), read from the
  `ClipDiaryEnvironment` Info.plist key (set by the `CLIPDIARY_ENVIRONMENT`
  build setting; missing/unknown fails safe to development). The one home of
  environment-specific behaviour — app name, `updatesEnabled`, the main
  window's "— Dev" title marker, the Dev projects folder
  (`~/Movies/ClipDiary-Dev/`) the New/Open panels start in, and the
  **project-location guard** (`needsConfirmation(toUse:)`/`confirmUse`): in
  ClipDiary Dev, creating, opening (launch restore and Open Recent included)
  or copying a clip into a project outside that folder asks first, Cancel by
  default. Production never asks. Also `isRunningTests` (the store opens no
  project in a test host). Avoid `#if DEBUG` elsewhere; add a property here.
- `Telemetry.swift` — opt-in usage statistics (`Telemetry.shared.record(.event)`),
  sent to TelemetryDeck's HTTP API, no SDK. **Nothing is sent and no install ID
  exists until the user says yes** to the one-time question (Apple's developer
  agreement 3.3.3 requires prior consent); the app menu's "Share Anonymous
  Usage Data" toggles it, and off deletes the ID. Most events are sent at most
  once a day; counts leave only as ranges (`bucket`). Never add names, paths,
  dates or typed text. **A new event or field must also go in
  `docs/privacy/index.html`**, and `TelemetryTests` pins the field list. The
  `CLIPDIARY_TELEMETRY_APP_ID`/`_NAMESPACE` build settings hold the (public)
  IDs; an empty app ID turns all of it off, question included. ClipDiary Dev
  sends with `isTestMode`; unit tests never send.
- `Models.swift` — `Clip` struct (id, fileName, date, inSeconds, outSeconds,
  durationSeconds, createdAt, kind, crop, cardID, sourcePath, sourceHash,
  sourceBytes, audio, musicLevel) + date/time helpers. (`id` is a random `UUID`, not a content
  hash.) A clip is a video or a photo (`ClipKind`); either kind may carry an
  optional `CropRect` (unit coords, top-left origin, relative to the oriented
  image/frame — photos crop in `PhotoCropView`, videos via the trim editor's
  `CropOverlay`); photos store their
  display duration in durationSeconds/outSeconds. A clip with `cardID` set is a **live
  reference to a designed card** (`isCard`): a `.photo` clip with no media file
  in `Clips/` — the card is rendered fresh from its current document for
  thumbnails/preview/export, so editing the card updates the placement (its
  display duration stays per-placement). Trim/crop are metadata only; media
  files are never modified (non-destructive). `sourcePath` records which source-folder file a
  clip was picked from: clips picked twice from one source (two segments of a
  long video) **share one copied media file**, so `delete` only removes the
  file when the last clip referencing it goes. A clip may also carry an optional
  `AudioTrack` (`audio`): a music/audio file (copied into the project's `Audio/`
  folder, keeping its original name in `displayName` for the editor) laid over
  the video — with an `offsetSeconds` (± relative to the clip
  start), a `fileStartSeconds` **trim into the file** (where in the song
  playback starts; read via `fileInPoint`, which folds in the legacy
  negative-offset skip), its own `volume`/`transition`, the file's measured
  length (`fileDurationSeconds`, recorded when the file is copied in — nil on
  older tracks), and an `endClipID`
  marking how far it
  spans in render order (`==` the start clip = this clip only; `nil` =
  open-ended; another clip id = ends after that clip — a stale reference from a
  later delete/re-date collapses the span to the start clip via
  `TimelineLayout.audibleSpan`). It mixes with the clip's
  own audio and plays alone over silent photos. `ActiveAudioRef` pairs a
  spanning track with its start clip for the editors' music bar. Each clip
  also has a **`musicLevel`** (`MusicLevel`: off/low/medium/full, gains 0 /
  0.15 / 0.4 / 1): how loud *any* track playing over it is, on top of the
  track's own volume — so a song spanning many clips can duck under a video
  whose own sound matters. Decodes as `.full` when absent (old clips sound
  unchanged); creation sites pass `.off` for **new videos** (pick drafts,
  Import Media, both 1SE imports), photos/cards keep `.full`.
  `MusicLevelCurve` turns a run of clips' levels into a piecewise-linear
  curve with a ≤0.4s ramp at each change, placed inside the **louder** clip
  (the music is already down when a quieter clip starts) — shared by the
  exporter and the Soundtrack lane so both shape it identically.
  `sourceHash` (lowercase-hex
  SHA-256 of the copied media bytes) + `sourceBytes` (file size) are recorded at
  pick/import time so the project can be rebuilt by content if `Clips/` is lost
  — see "Backup / reconstruction" below. Also `ProjectSettings`
  (orientation + the remembered Create Video `renderRange` + `bookendsByPeriod`):
  a small per-project Codable blob, every
  field defaulted via `decodeIfPresent` so old projects and future options need
  no migration. `bookendsByPeriod` maps a `RenderRange.periodKey` (a canonical
  month/year/custom/all string) to a `BookendSettings` (cover + ending card ids,
  their fades, and their display durations `coverDurationSeconds`/
  `endingDurationSeconds` — cards no longer carry a duration, so the cover/ending
  one is set here per period — **plus**
  `firstClipFadeInSeconds`/`lastClipFadeOutSeconds` —
  applied when the respective card is None to fade the first clip in / last clip
  out), so the Create Video window remembers a distinct Cover/Ending per time
  range; `bookends(for:)`/`setBookends(_:for:)` read/write it (an empty value
  drops the entry). `bookendClipFades(_:)` turns those into the render-level
  fade-in/out. (There is no longer a project-wide ending fade — it moved here,
  per period.) And
  `RenderRange` (month / year / all / custom start–end): the time span a video
  covers, with `contains`/`label`/`fileNameLabel` helpers, used by both Preview
  and Export and persisted in `settings.json`.
- `LibraryStore.swift` — `@MainActor ObservableObject`. Owns the **currently
  open project**: a user-chosen directory (e.g. `~/MyClips/Amelie's life/`)
  holding `clips.json` (ISO-8601 dates) + a `Clips/` subfolder of copied media.
  Per-project `ProjectSettings` persist in `settings.json` (loaded on project
  open, defaults when absent); `updateSettings { … }` is the only mutator and
  saves immediately.
  `currentProjectURL` is nil when no project is open (→ welcome screen).
  `createProject(at:)` / `openProject(at:)` switch projects; the last-used one
  reopens on launch via a **security-scoped bookmark** in UserDefaults
  (`lastProjectBookmark`) — required because the sandbox only grants persistent
  folder access via bookmarks. A capped recents list (`recentProjectBookmarks`)
  feeds Open Recent (`recentProjects`/`openFromBookmark`). `presentNew/Open
  ProjectPanel(store:)` are the shared NSSavePanel/NSOpenPanel flows used by both
  the File menu and the welcome screen. Copies imported media into the project's
  `Clips/`, generates thumbnails via `AVAssetImageGenerator` (videos) or ImageIO
  (photos), cached both in memory (`NSCache`) and on disk as JPEGs in
  `Thumbnails/` (one per clip id, `thumbnailDiskURL(for:)`) — a disposable cache,
  not needed for backup, that saves re-decoding every video frame on each
  launch; it's kept in sync with the memory cache at the same invalidation
  sites (`update`, `delete`, card saves). A parallel `Audio/` subfolder holds copied audio-track files
  (`audioURL(for:)`); `copyAudioFile(from:)` copies a user-picked file in (the
  editor then sets the `AudioTrack` on its clip draft), `pruneUnusedAudioFile`
  deletes it when no clip references it (also from `delete`, which additionally
  re-anchors any track *ending* on the deleted clip to the clip before it),
  `setMusicLevel` sets a clip's music level (saved at once; `update` keeps
  the stored level and audio, so an editor's stale snapshot can't clobber
  them), `setAudioTrack`/`moveAudioTrack`
  set/clear/relocate a block (the Soundtrack timeline; a move refuses to land
  on a clip that already starts another song), and `activeAudio(over:)`
  lists the tracks playing over a clip (by global render order, capped by each
  track's recorded file length so a song isn't claimed past where it runs out)
  for the editors' music bar. `timelineLayout()` (+ `orderedClips`) is the
  **shared source of truth**
  for where each clip sits on the rendered timeline (seconds), used by both the
  exporter's audio positioning and the Soundtrack view so the lane is WYSIWYG;
  its `audibleSpan(of:startingOn:)` resolves a track's placed span (offset +
  end reference, stale references repaired), and its `tracks` lists every
  placement so resolved — clamped so no span overlaps the next (the safety net
  for degenerate data left by later clip edits) — the one placement list the
  exporter, the lane, and `activeAudio` all consume. Decoded song waveforms +
  durations are memoized per file (`audioWaveform(for:buckets:)` — the files in
  `Audio/` are immutable), and `discardDraftAudio(of:)` is the one cleanup the
  editors call when a review draft that picked up music is discarded.
  `importMedia` routes by UTType. Imported clips default to the recording
  date (video creationDate / photo EXIF DateTimeOriginal, fallback file
  creation date). Also home of `loadOrientedCGImage` (EXIF orientation baked
  in — crop coords are always relative to the oriented image). Owns the
  project's **source folders** too: `sources.json` in the project root stores
  security-scoped bookmarks (`SourceFolderRecord`), resolved/accessed on
  project open and released on switch; `addSourceFolder`/`removeSourceFolder`/
  `rescanSources` maintain `sourceFolders` + the scanned `sourceItems` index
  (async `scanTask`, cancelled on changes). `pick(_:draft:from:)` copies a
  reviewed source file into `Clips/` (reusing the copy if that source was
  picked before) and registers the draft clip; `from:` chooses the still or a
  Live Photo's motion video. `availability(on:)`/`availability(inMonthOf:)`
  tally a day's/month's source videos (count + length) and photos for the
  calendar, counting Live Photos as photos.
- `SourceScanner.swift` — `SourceItem` (url, kind, optional `captureDate`)
  and the recursive directory walk: sync enumeration by UTType (image/movie),
  then an async pass loading capture times (EXIF DateTimeOriginal via the
  shared `exifCreationDate`, video creationDate). **No filesystem-date
  fallback**: files with no embedded date (chat apps strip metadata; FS dates
  would equal the album's download day) get `captureDate == nil` and sort
  into an "undated" bucket after all dated items. Skips hidden files,
  duplicates from overlapping folders, and anything inside the project
  folder itself. **Live Photos** (a still + a same-folder, same-basename
  video, e.g. `IMG_1234.JPG` + `IMG_1234.MOV/.MP4` from iPhone/Google
  exports) are paired into one photo `SourceItem` carrying the motion clip in
  `motionURL` (+ its `duration`); the motion file is not surfaced as its own
  video, so a Live Photo counts as one photo, not a phantom extra video.
- `ReviewView.swift` — `ReviewWindow`, the **day window** (one window does both
  reviewing source media *and* editing the day's picked clips; its title
  carries the weekday). A left
  **thumbnail rail** lists the day's content in two sections: *Picked* (the
  clips already added — click to edit, drag to reorder via `reorderClips`) and
  *Available* (`store.sourceItems(on:)`, each with an "Added ✓×n" badge via
  `usageCount(of:)` and a capture-time badge). Section headers tally count +
  total length (Picked = trimmed total, Available = source footage). A `Selection` is `.clip(UUID)` or `.source(path)`:
  selecting a clip shows `TrimEditor`/`PhotoEditor` in library mode, a source in
  review mode on a per-item draft. ↑/↓ navigate within the active section (the
  rail auto-scrolls to keep the selection visible); the source flow runs into
  following days and finally the undated bucket. "Add to Clips" (⌘↩) calls
  `store.pick` and auto-advances. Undated items show an orange "No capture date"
  badge above the media and default their drafts to the window's day. A **Live
  Photo** shows a "Photo / Video" segmented picker (`useMotion`): Photo embeds
  `PhotoEditor` on the still, Video embeds `TrimEditor` on the motion clip; ⌘↩
  picks whichever (copying the still or the motion file). Layout splits by scope:
  the **toolbar** holds navigation (Previous/Next **Day** `<`/`>`, then item
  ↑/↓); the **rail footer** holds the day-scoped **Add Card…** and **Preview
  Day**; the editor's side pane holds the item-scoped Add/Delete/Revert. Opened
  via `ReviewRequest` (`focusSources` chooses the initial section — the + circle
  vs. a cell click; `startUndated` opens straight on the bucket; `startClipID`
  pre-selects a specific picked clip — the Timeline view clicking a clip — by
  seeding the window's `selection`, which `ensurePosition` keeps when valid).
  Also `SourceFoldersSheet` (a thin wrapper around
  the reusable `SourceFoldersSection`: add/remove/rescan source folders;
  auto-presented when a project has no clips and no sources) and
  `presentAddSourceFolderPanel`.
- `ContentView.swift` — month calendar grid (week-row `VStack`/`HStack`s, 7
  columns, respects `calendar.firstWeekday`) that fills the window height with
  hairline cell borders so cells grow when the window does. Day cells show a
  thumbnail + picked-clip badge and a source-availability footer (video count
  + length, photo count from `store.availability(on:)`); the month header
  carries the same month-wide tally. A toolbar segmented switch (`MainViewMode`,
  remembered in `@AppStorage("mainViewMode")`) flips the body between this
  calendar and **`TimelineBody`** — a continuous scroll of every day that has
  clips (`store.contentDays()`), grouped under sticky month headers,
  each day a horizontal strip of `TimelineClipThumb`s; it opens scrolled to the
  calendar's current month. It is **not** a `LazyVStack`: every element (month
  header, day row, gap row) has a fixed height, so `TimelineGeometry` computes
  each one's y up front and the scroll content is exactly that tall; only the
  elements near the viewport are rendered (offset into a `ZStack`), the month
  header is pinned by hand (an overlay, pushed up by the next one), and the
  top visible day comes from the scroll offset — no preferences or row
  self-measurement. (A lazy stack of thousands of mixed-height rows kept
  re-estimating near the end of the content and never settled — a hard hang
  when scrolling into the last weeks of a big project, fixed in 1.35.1.) When
  the layout changes under the viewport (source scan finishing, a gap turning
  into a day, the thumbnail zoom) it re-scrolls to keep the top element in
  place. Clicking a timeline clip
  opens the day window with that clip pre-selected (`ReviewRequest(day:startClipID:)`).
  **Clicking a day cell opens the day window** on the day's picked clips
  (`ReviewRequest(day:)` via openWindow); the cell's **context menu** also offers
  "Review Sources…" (`ReviewRequest(focusSources: true)`, opening the same window
  on the day's source media). Toolbar: a **Project Settings** gear
  (⌘,), an Import menu (Import Media… fileImporter multi-select, Import 1SE
  Video…, Import 1SE Data Export…) and a single **Create Video…** button. Also contains
  `ProjectSettingsSheet` (orientation radio group + a `SourceFoldersSection`) and
  `RenderSheet` — the unified
  Preview/Export window: a time-range picker (`RenderMode` month/year/all/custom,
  remembered in `settings.renderRange`, defaulting to the current month), a
  **Cover/Ending** picker (per-period `BookendSettings`; with a card a "show
  for N.Ns" duration stepper appears and the fade edits the card's transition,
  with **None** the fade edits the first-clip fade-in / last-clip fade-out via
  `ClipFadeSheet`), and
  **Preview** (opens `PreviewWindow`) and **Save…** (NSSavePanel + progress bar)
  buttons, plus a video/photo count (calendar `video.fill`/`photo.fill` icons)
  and total length for the chosen range; orientation still comes from Project
  Settings (not surfaced in this window).
- `TrimView.swift` — `TrimEditor` (the video editor), plus the shared pieces:
  `LiveEditBuffer` (lets the day window flush an editor's in-flight edit before
  Preview Day, since editors only persist on disappear), `ClipMusicLane` (the **music bar** both editors
  draw under the clip's own waveform / the photo: empty it's a dashed "＋ Add
  Track" button — pick a file and a this-clip-only track is laid over the clip,
  via the store for a picked clip or onto the draft's `audio` in review; filled
  it shows the track's waveform **read-only** — clicking opens the Soundtrack
  window, where all fine-tuning lives — and a track spanning in from an earlier
  clip (`store.activeAudio(over:)`) shows read-only too. A review draft gets a
  ✕ to drop its track instead, and its orphaned `Audio/` copy is pruned on
  revert/skip; `TrimEditor` also previews the song over Play/Preview Trim with
  a synced `AVAudioPlayer`, ducked by the clip's music level; the bar badges
  the level when it isn't Full, and adding a track from it raises an Off clip
  to Full), `MusicLevelRow` (the four-step **Music** segmented row under
  Playback in both editors, shrinking to small segments and then a menu when
  the pane is too narrow for it — live through the store for a picked clip, on
  the draft in review), `DayPickerField`, `ReviewItemInfo`/
  `ReviewItemHeader`, `ClipInfoHeader` (library mode's pane header: original
  source file name, resolution/length/capture time, Reveal in Finder),
  `PaneSectionLabel`, `ResizablePaneDivider` (drag-resizes the side pane),
  `TrimRuler` (tick ruler under the filmstrip; the "Trim x of y" summary
  overlays its right end), and
  `TrimSlider` (filmstrip of 10 thumbnails with draggable yellow in/out handles,
  min gap 0.1s; clicking or dragging anywhere else on the strip scrubs the
  playhead there). Set In/Set Out buttons (plain I/O) mark trim points at the
  current playback time — shown in a monospaced readout beside the play button —
  and ⌥←/→ (in point) / ⌥⇧←/→ (out point) nudge a trim point by 0.1s. "Preview
  Trim" plays exactly the in→out segment using a periodic
  time observer to pause at the out point. `TrimEditor` has two modes — library
  (auto-saves on disappear, can delete) and **review** (`sourceURL:` plays the
  original source file, `onAdd:` shows an "Add to Clips" ⌘↩ button handing back
  the configured draft) — both drawn in **one two-column layout**: media + trim
  controls on the left, metadata/actions in the right side pane, grouped
  Details / Playback / Placement (the action is
  Add in review, Delete in library — Delete asks for confirmation, in both
  editors). The video's crop chrome stays faint until hovered
  (`CropOverlay.subdueUntilHover`), and a cropped video wears a "Cropped ✕"
  badge over the player that clears the crop when clicked (there is no
  separate Reset Crop button). A **Crop shape** row under the player
  (`CropAspectPicker`, shared with the photo editor) locks the box to
  Original — the video's own shape, zoom/pan only, the default — Free, 16:9
  or 9:16. The day's reorder (drag clips) lives in the
  day window's rail, calling `LibraryStore.reorderClips`.
- `PhotoView.swift` — `PhotoEditor` (crop, display-duration stepper, crop
  shape picker, date, delete) and `PhotoCropView`
  (aspect-fit photo, draggable yellow corner handles + move-inside gesture,
  min crop 5%). Also the crop pieces both editors share: `CropOverlay` (the
  box + gestures, drawn over the still or the live player), `CropAspect`
  (Original/Free/16:9/9:16 shape lock) and `CropAspectPicker` — picking a
  shape re-fits the crop (`CropRect.fitted`), then corner drags hold it. An
  editor opens (and reverts) on the lock the saved crop already matches
  (`CropAspect.matching`; uncropped = Original for video, Free for photos),
  so a corner drag never snaps an existing crop to another shape.
  Same library/review modes as `TrimEditor`. For a **card clip** (`isCard`) the
  editor renders the card document instead of a file, hides the crop/date-stamp
  controls (only the display duration is editable), and offers an **"Edit Card…"**
  button that presents `CardEditorView` for the referenced card (re-rendering the
  preview on close).
- `SoundtrackView.swift` — `SoundtrackView` (+ `SoundtrackRequest`), the
  background-audio **timeline** window opened from the calendar's Soundtrack
  toolbar button. Lays the project's clips on a horizontal time axis (widths ∝
  `LibraryStore.TimelineLayout.duration`, scrolled to the anchor month, zoomable)
  with an audio lane beneath. The timeline zooms around the pointer (trackpad
  pinch, `MagnifyGesture`) or the viewport centre (the −/+ buttons), via
  `setZoom`'s anchor math; day headers show the weekday ("Sun 7") when a day is
  wide enough. Each `clip.audio` is a draggable block, tinted from a palette
  cycled in play order so neighbours differ (positions
  come from `store.timelineLayout()`, identical to what the exporter renders):
  click an empty lane spot to add a file (`store.copyAudioFile` +
  `setAudioTrack`; hovering free lane space shows a ghost "＋ Add Track" block
  as the affordance), drag the body to reposition (`moveAudioTrack` reassigns the
  start clip + offset), drag the right edge to set the stop, the
  left edge to set the start. Edge-resize drags clamp to the immediate neighbour
  (`neighborBounds`) so a track can't overlap the next, but a **body drag can leap
  over neighbours** into any free gap big enough to hold it (`freeGaps` picks the
  gap whose nearest fitting start is closest to the drag, flipping to the far
  side past the midpoint) — so dragging one track past another **reorders** it.
  **⌘Z undoes** the metadata edits (moves, resizes, trims, volume/name/fades):
  `registerAudioUndo` snapshots every clip's track and restores it wholesale
  (Add/Remove are excluded — they change which files exist in `Audio/`, which a
  snapshot can't bring back; Remove — the inspector button or **⌫** — confirms
  instead, since it deletes the copied file).
  Each block also draws a **level line** (the clips' `MusicLevelCurve` under
  it, shaded above, like the fade ramps) wherever clips duck it, and
  right-clicking a clip in the strip sets its music level (⌘Z-undoable).
  Below the timeline a **track list** (`Table`, `TrackInspector`, stripes off)
  lists every track in play order with the day range it **Plays**
  ("Jun 7 – 9, 2026" via `endDay`), **Used** length (its span here) and
  **Total** length (the audio file's full duration), plus a ⚠️ when its file is
  missing/unreadable (`fileIssue`); selecting a row is the same
  `selected` the lane highlights (and `revealTrack` scrolls it into view if
  off-screen), so the table is a jump-between-tracks navigator. The selected
  track's side inspector (tinted to match its block) renames it (a committed
  `displayName` draft), shows the same Plays range,
  sets its volume (0–400%, with a tick + snap detent at 100% and double-click
  on the readout to reset), **fades it in/out** (`AudioTrack.transition`,
  checkbox + duration rows; the fades draw as shaded corner ramps on the lane
  block and cap at the span's length — the exporter has always rendered them),
  removes it, **trims it** — a
  full-file waveform with a draggable yellow window (`AudioTrimBar`, the video
  trim slider's idiom): the left edge trims where the song starts (its
  timeline start moves with it, so kept content stays put against the
  picture), the right edge where it stops, and dragging the window's body
  slides *which part* of the file plays without moving the block
  (`applyTrim`, writing `fileStartSeconds` via `moveAudioTrack`; edge drags
  clamp to the neighbour slacks). The bar **zooms** (−/+ buttons, ×2 steps to
  64×) into a horizontal scroll that re-centers on the window each step, since
  a short window on a long song is otherwise only a few pixels wide; narrow
  windows also move the yellow handles *outside* the square so its whole body
  stays a slide target. A **Listen** button plays just the windowed
  part (`AVAudioPlayer` + a stop-at-end timer, with a playhead in the bar).
  The inspector also offers **Restore Full
  Length** (`restoreFullLength`: extends the track's end back to its whole file
  *and resets the trim-in point*,
  clamped to the next track / timeline end, returning a warning when a following
  track cut it short). A Preview button renders **the days scrolled into view**
  (`visibleDayRange`: viewport metrics → grid days → a `.custom` day span, edge
  days included whole) in `PreviewWindow`, its label naming the span live — so
  scrolling picks where and zoom picks how much gets previewed.
  A track whose file is missing/unreadable still draws (uncapped) so it stays
  selectable and removable; errors from interactions here alert over this
  window, not the calendar. Waveforms come from the store's memoized
  `audioWaveform(for:buckets:)`; thumbnails reuse `store.thumbnail(for:)`.
- `MashImport.swift` — "Import 1SE Video": splits a mashed 1 Second Everyday
  export into per-day clips by OCR'ing (Vision) the date stamp burned into
  the bottom-left corner ("MAR 03 2026"). Coarse 0.3s sampling pass, then
  bisection refines each day boundary to ~1 frame; each day's range is
  re-encoded to its own MP4 (`AVAssetExportSession`, frame-accurate) and
  registered via `LibraryStore.adoptVideo(at:date:)`. Because a busy
  background can make the stamp misread (a wrong day, or even a wrong year),
  `resolveDates` then repairs the day list using the invariant that a 1SE
  mashup plays its days strictly in order: a longest **non-decreasing**
  subsequence of the dates is the trusted spine, and each out-of-order run is
  snapped onto the day it belongs to (`snapTarget`: bracketed by the same
  trusted day → that day; bracketed by different days but only the year
  misread → the neighbour sharing the month/day, e.g. a boundary "FEB 08 2045"
  sliver; at an edge → its one neighbour; otherwise left flagged), then
  same-day pieces are merged into one clip (`MashDateFlag` .ok/.corrected/
  .needsReview + `originalDates` drive the review UI). `MashImportSheet`
  drives scan → review → import phases (reached from the Import toolbar
  menu in `ContentView`); review shows a frame per day and highlights the
  auto-corrected/flagged dates for inline editing.
- `DataExportImport.swift` — "Import 1SE Data Export": the cleaner alternative
  to the mashup OCR. Reads a 1SE **"Download Your Data"** export folder (the
  GDPR zip, unzipped), whose `files/snapshots/manifest-*.json` already lists
  every project and per-snippet `date` (the timeline day) + `video_id`, with the
  actual clip at `files/snippets/<video_id>/video.mov` — so dates are read, not
  guessed. `DataExportReader.read` picks the newest non-partial manifest,
  resolves each project's snippets whose `video.mov` exists, and returns
  `DataExportProject`s biggest-first. `DataExportImportSheet` lets the user pick
  one project to import into the **current** ClipDiary project;
  `LibraryStore.importDataExportProject` copies each `video.mov` in untrimmed
  (full length, matching what 1SE plays) with the date stamp **on** (raw
  snippets aren't pre-stamped, unlike a mashup), preserving 1SE's within-day play
  order via `createdAt`. Captions are carried over too: 1SE stores them in
  `backups.json` (not the manifest) under `location_text` — a legacy field name,
  with `diary_text` an empty fallback — keyed by `video_uid`; `captionMap` builds
  that lookup (newest non-empty wins) and each clip gets its `caption`. The copy+hash runs off the main actor in a single read
  pass (`LibraryStore.copyComputingDigest`) and clips are saved in batches.
  Because the copies are the original bytes (not re-encoded), their `sourceHash`
  matches the export, so these clips are reconstructable from it.
- `Exporter.swift` — builds an `AVMutableComposition` from the month's clips
  in date order (then createdAt), inserting each clip's in→out range. Photos
  are first rendered (cropped, via AVAssetWriter) into silent temp MP4
  segments of their display duration, then inserted like videos. **Card clips**
  (`cardID` set) have no file: the card is rendered fresh from its current
  document (on the main actor, in the same pass that collects clip URLs) and the
  resulting image is written into a segment the same way (a card whose card was
  since deleted is skipped). Per-
  segment `AVMutableVideoCompositionInstruction` aspect-fits each clip into
  the render size (handles preferredTransform / rotated iPhone video,
  letterboxes mixed orientations); a video's `crop` folds into the same
  transform — only the crop sub-rectangle is fit — and the layer is masked
  to it (`setCropRectangle` with `sourceCropRectangle`: the crop in the
  source's untransformed pixel grid, snapped outward to whole pixels), so a
  crop whose shape differs from the render's letterboxes instead of showing
  the rest of the frame in the bars. Photos bake theirs
  in when rendered to a segment. Exports MP4 via `AVAssetExportSession`,
  highest quality, 30fps frameDuration. `buildComposition` also takes an
  optional `fadeInSeconds`/`fadeOutSeconds` (the per-period bookend fades, when
  no cover/ending card): the **fade-in** ramps the first clip's opacity up from
  black (+ its audio + date stamp), the **fade-out** ramps the last segment's
  opacity to black, the audio volume to 0 (`AVMutableAudioMix`) and the date
  stamp to 0 — each skipped if that clip already fades itself. The `audioMix`
  and the date `dateOverlays`' fade fields carry the same spans so preview and
  export stay in sync (the preview dims its SwiftUI stamp over the same ranges).
  After the clip loop (which records each clip's placed `segmentByClipID`
  range), an **audio-track pass** lays each `clip.audio` onto its *own*
  composition audio track — so it mixes with the clips' own audio and keeps
  playing over silent photo segments. Positions come from
  `store.timelineLayout()` — the **project-wide global render order** (all clips,
  durations from metadata, photos floored to 0.5s), shared with the Soundtrack
  view — not just the clips in this render: each track's span comes from the
  layout's resolved `tracks` (offset + end reference, stale references
  repaired, overlapping spans clamped). The rendered clips are grouped into
  globally-contiguous **runs** —
  a plain range render is one run; a failed clip insert splits
  them — and each run maps global→local time with its own constant, every
  fragment clamped inside its run's actual CMTime range (Double↔CMTime drift
  otherwise leaves the composition's tail uncovered → black picture). So **a
  track that started on an earlier day/month is picked up mid-file** (a
  single-day "Preview Day" included), a track spanning a skipped clip cuts
  and resumes mid-file like the picture does, and only songs whose span
  overlaps a run get their asset opened at all. A negative offset skips into
  the file; it plays once (silent tail if the file is shorter than the span).
  Every placed song gets an `AVMutableAudioMixInputParameters` envelope
  (volume, its own fades at its true start/end — and the render's bookend
  fade-in/out ramps the music with the picture; a clip fading mid-video
  doesn't), multiplied by the **music levels** of the clips each fragment
  covers (`applyMusicEnvelope`: one contiguous ramp between every corner of
  the fades and the `MusicLevelCurve`), folded into the same `audioMix`.
  Preview and export need no
  further work — `MonthComposition.audioMix` already flows to both.
  **Bad clips are skipped, not fatal**: a clip that can't be read while
  building is left out and listed in `MonthComposition.skippedClips`; when the
  final render fails (AVFoundation doesn't say on which clip), `exportMovie`
  exports each video alone to find the culprits and renders once more without
  them. A full disk, or a failure no clip explains, throws `ExportFailure`.
- `ExportReport.swift` — what the user sees and can send when clips were
  skipped or an export failed: `ErrorDetails` (Apple's failure reason, codes and
  underlying errors), `SkippedClip`, `ExportReport` (the plain text) and
  `ExportReportView` (Copy Details / Email Details…; nothing is sent by itself).

## Conventions & constraints

- Swift / SwiftUI only, no third-party dependencies, no ffmpeg. **One
  sanctioned exception**: the Sparkle framework (SPM) for auto-updates.
- Minimum deployment: **macOS 15** (`MACOSX_DEPLOYMENT_TARGET`). Keep it there —
  releases are built on GitHub's runners, whose SDK trails Apple by weeks, and
  the download should run on Macs that aren't freshly upgraded. The Soundtrack
  timeline is what pins it at 15 (`ScrollPosition`, `scrollTo(x:)`,
  `onScrollGeometryChange`); everything else still compiles against 14. Use
  modern async AVFoundation APIs (`load(.duration)`,
  `loadTracks(withMediaType:)`, `generator.image(at:)`).
- App Sandbox is ON; User Selected File = Read/Write. Use
  `startAccessingSecurityScopedResource()` for imported URLs. Project folders
  live anywhere the user picks, so access is regained across launches via
  security-scoped bookmarks (`.withSecurityScope`), not raw paths.
- Keep it simple — this is a personal tool, not a product. Prefer fewer
  features that work over configurability.
- After any change, build with `xcodebuild -scheme ClipDiary build` and fix
  errors before finishing. That builds **Debug = ClipDiary Dev**; unit tests
  (`ClipDiaryTests/`, hosted in the Debug app) run with `xcodebuild -scheme
  ClipDiary test`, and `Tools/check_environments.sh` builds both
  configurations, checks each one's identity, then runs the tests.

## Versioning

ClipDiary uses semantic versioning (`MAJOR.MINOR.PATCH`), tracked in the
Xcode project's `MARKETING_VERSION` build setting (both Debug and Release
configs in `ClipDiary.xcodeproj/project.pbxproj`) and mirrored in
`CHANGELOG.md`. Started at `1.0.0`.

**Every PR bumps the version and adds a CHANGELOG.md entry**, as part of
that PR:
- **PATCH** — bug fixes, small tweaks, no new user-visible capability.
- **MINOR** — new features, additive changes (the common case).
- **MAJOR** — breaking changes, e.g. a project/data format change that isn't
  backward compatible, or a significant rework of how the app is used.

**Exception: website-only changes** (anything under `docs/`, e.g. copy edits,
layout tweaks, the `1-second-everyday-alternative-for-mac/` page) don't bump
the version or need a CHANGELOG.md entry — there's no app change for the
user to update to. If a PR touches both the app and the website, it still
bumps for the app change as usual.

`CHANGELOG.md` entries are written for a human reading what's new, not as a
commit log: a short, plain-language summary of what changed, under a new
`## [x.y.z] - YYYY-MM-DD` heading at the top (after the intro).

## Known state

v1 is working: import, calendar, trim, preview, month export all functional.
The app is **project-based**: launching with no remembered project shows a
welcome screen (New / Open / Recent); the last-used project reopens
automatically. The calendar/import/export all operate on the open project.
Per-project **settings** (`settings.json`) hold the render orientation
(portrait/landscape — chosen once here, no longer asked per export/preview); the
toolbar's **Project Settings** sheet (⌘,) edits it and also hosts source-folder
management. Cover/Ending cards, their fades, and their display durations —
including the first-clip fade-in / last-clip fade-out used when a side is None —
live per render period in the Create Video window, not in Project Settings.
**Cards** (designed title frames, managed in the Cards window) are used three
ways — Cover, Ending, or a clip on a day — and every use is a **live
reference**: the card is re-rendered from its current document at preview/export
time, so editing a card updates everywhere it's used on the next render. A card
itself no longer stores a duration: a day placement keeps its own (editable in
the photo editor) and a Cover/Ending sets one in the Create Video window. The
card editor shows a **"Where it's used"** panel (cover/ending periods + days)
via `LibraryStore.cardUsage(of:)`, so the blast radius of an edit is visible
before changing it (period labels come from `RenderRange(periodKey:)`, the
inverse of `periodKey`).
Images on a card can be **cropped** (`CardElement.Kind.image(assetID:crop:)`,
unit coords of the oriented image; the asset file is never modified): the
editor's inspector embeds the shared `PhotoCropView` + `CropAspectPicker`
(`CardImageCropPanel`), editing the card live. An image's box always hugs the
cropped picture — canvas corners scale it at a held ratio, and only a crop that
changes shape reshapes the box (`setCrop`, keeping center and width).
`renderCardImage` decodes cropped images larger so they stay sharp.
A single **Create Video…**
toolbar button opens `RenderSheet`, where a time range (a specific month, a
specific year, everything, or a custom start–end) is chosen — defaulting to the
current month and remembered per project — then previewed in a window or saved
to a file.
The month render shows a 1SE-style date stamp ("MAR 03 2026") bottom-left,
per-clip toggle (`Clip.showsDateOverlay`, "Date stamp" checkbox in both
editors); 1SE imports default it off (their frames are already stamped).
Export burns it in via `AVVideoCompositionCoreAnimationTool`; the preview
window draws the same stamp as a synced SwiftUI overlay, sized by the shared
`DateStamp` constants in Models.swift.
The primary population flow is **source folders + the day window**: each
project lists folders (e.g. the month's photo dump) scanned recursively into a
chronological index; opening a day shows that day's media as a thumbnail rail
alongside its already-picked clips. Reviewing a source (↑/↓ navigate, crossing
into later days; ⌘↩ adds the trimmed/cropped draft and advances) and editing a
picked clip happen in the same window. Source files are copied into `Clips/`
only when picked. The old Import menu still works for one-off files.

## Backup / reconstruction

A clip's edits (trim/crop/date/caption) all live in `clips.json` — the
media files in `Clips/` are never modified. So backing up `clips.json` (plus
`settings.json` / `sources.json`) captures everything except the raw media
bytes. Each clip records `sourceHash` (SHA-256) + `sourceBytes` of its copied
file (`LibraryStore.contentDigest`), so a lost `Clips/` folder can later be
rebuilt: hash the user's source files, match each clip's `sourceHash`, and
re-copy the match to `Clips/<fileName>`. **Reconstruction is not yet
implemented** — only the data needed for it is stored, going forward (clips
made before this field carry `sourceHash == nil`). Clips whose bytes have no
source-folder counterpart — 1SE imports (re-encoded per-day MP4s) and one-off
`importMedia` files — store a hash for integrity but can't be reconstructed.
**Card clips** (`cardID` set) have no media bytes at all (no `sourceHash`):
they render from the card document under `Cards/<id>/`, so backing up the
`Cards/` folder alongside `clips.json` preserves them. **Audio tracks**
(`clip.audio`) reference copied files in the project's `Audio/` folder (no
`sourceHash` either), so back up `Audio/` alongside `Clips/`. **`Thumbnails/`
is a disposable cache** (not needed for backup) — it regenerates from the
media/card data on demand if missing.

## Development vs. production builds

The two build configurations are two separate apps that install and run side
by side, so the published app can be used day-to-day on the same Mac it's
developed on:

| | Release | Debug |
|---|---|---|
| App (`PRODUCT_NAME`) | ClipDiary | ClipDiary Dev |
| Bundle id | `amarcu.ClipDiary` (unchanged) | `amarcu.ClipDiary.debug` |
| `CLIPDIARY_ENVIRONMENT` | `production` | `development` |
| Icon | `AppIcon` | `AppIcon-Dev` (teal + "DEV" ribbon) |
| Sparkle | on; feed `https://clipdiary.app/appcast.xml` | never started; no feed, no menu item |
| Projects folder (convention) | wherever the user put them | `~/Movies/ClipDiary-Dev/` |
| App state | `~/Library/Containers/amarcu.ClipDiary/` | `~/Library/Containers/amarcu.ClipDiary.debug/` |

Everything is per-configuration **build settings** on the app target
(`PRODUCT_NAME`, `PRODUCT_BUNDLE_IDENTIFIER`, `ASSETCATALOG_COMPILER_APPICON_NAME`,
`CLIPDIARY_ENVIRONMENT`, `CLIPDIARY_SPARKLE_FEED_URL`); `PRODUCT_MODULE_NAME`
is pinned to `ClipDiary` in both so the Swift module (and `@testable import
ClipDiary`) doesn't change with the app name. Swift code reads the environment
only through `AppEnvironment`. Switching between them is just Xcode's scheme
action: Run/Test use Debug, Archive/Profile use Release — nothing to edit.

**Why that's enough to isolate state.** The app is sandboxed, and the sandbox
keys every per-app store off the bundle id: UserDefaults (last project,
recents, copy targets, view prefs), Application Support, Caches, `tmp/`
(export/import scratch files), saved window state, Sparkle's own state, and
the security-scoped bookmarks (which only resolve for the app that made
them) all live in that build's own container. The Sparkle XPC mach-lookup
names derive from the bundle id too (`$(PRODUCT_BUNDLE_IDENTIFIER)-spks/-spki`).
There is no keychain use, logging subsystem, URL scheme, notification, login
item, global hotkey, background service or screen-recording/TCC permission
in the app, so nothing else is shared; macOS's one-instance-per-bundle-id
rule lets one copy of each run at once. Debug still links Sparkle and keeps
the (harmless) mach-lookup entitlements — it just never creates an updater.

**What isn't automatic: project folders.** Projects live wherever the user
picks, so both apps *could* open the same folder (and its `clips.json` would
be last-writer-wins). ClipDiary Dev therefore treats `~/Movies/ClipDiary-Dev/`
as its home: its panels start there, and anything outside it gets a warning
alert (Cancel is the default) before it is created, opened — the launch
restore and Open Recent re-ask every time — or copied into. To try something
against real data, copy a project into that folder first. The sandbox can't
create the folder itself (no `~/Movies` entitlement, deliberately): make it
once with `mkdir -p ~/Movies/ClipDiary-Dev`, or with New Folder in the panel.
Release is unchanged — no folder convention is imposed on existing projects,
and no production data was moved.

**Resetting dev state** never touches production — each line only names the
Debug build's identifiers:

```bash
osascript -e 'quit app "ClipDiary Dev"'
defaults delete amarcu.ClipDiary.debug          # or: rm -rf ~/Library/Containers/amarcu.ClipDiary.debug
rm -rf ~/Movies/ClipDiary-Dev/<project>        # dev projects
```

**Recommended workflow.** Install the published `ClipDiary.dmg` into
`/Applications/ClipDiary.app` and let Sparkle keep it current, like any user.
Develop with Xcode's Run (⌘R) or `xcodebuild -scheme ClipDiary build`, which
produce **ClipDiary Dev** in DerivedData — never copy that into `/Applications`
over ClipDiary (it wouldn't replace it anyway: different name and bundle id).
Avoid installing a locally archived Release build over the Sparkle-managed
one: it's ad-hoc signed and the same version as (or older than) the feed,
which confuses what's installed. Releases come only from the workflow below,
which also refuses to ship an archive whose bundle id/environment/feed isn't
the production one. Before a PR, `Tools/check_environments.sh` verifies both
identities and runs the tests.

**Manual checks** (not automatable here): with ClipDiary running from
`/Applications`, Run ClipDiary Dev from Xcode — both show in the Dock with
different icons, the menu bar reads "ClipDiary Dev", Activity Monitor lists
"ClipDiary Dev"; ClipDiary Dev has no "Check for Updates…" and opens on its
own welcome screen/recents, not ClipDiary's; opening a production project
from it shows the warning.

## Distribution / auto-updates

Releases are fully automated: every merge to main whose `MARKETING_VERSION`
has no tag yet makes `.github/workflows/release.yml` build a Developer
ID-signed, notarized `ClipDiary.dmg` and publish it as GitHub Release
`v<version>` (the asset name carries no version on purpose —
`/releases/latest/download/ClipDiary.dmg` is the landing page's download URL).
The website in `docs/` is served by GitHub Pages at https://clipdiary.app/
(`CNAME`).

Auto-updates use **Sparkle 2** (the one third-party dependency, via SPM; the
CLI tools the workflow downloads are pinned to the same version through
`Package.resolved`). The updater lives in `ClipDiaryApp.swift`
(`SPUStandardUpdaterController` + "Check for Updates…" and "Automatically Check
for Updates" app-menu items). Automatic checks are on by default
(`SUEnableAutomaticChecks` in `ClipDiary/Info.plist`): at launch when the last
check is over a day old, then daily. A user's own stored choice wins.
Because the app is sandboxed, Sparkle
runs through its XPC services: `SUEnableInstallerLauncherService` +
`SUEnableDownloaderService` in `ClipDiary/Info.plist` (a small plist merged
into the Xcode-generated one; it also holds `SUFeedURL` — filled from the
`CLIPDIARY_SPARKLE_FEED_URL` build setting, empty in Debug — + `SUPublicEDKey`), and
the two mach-lookup exceptions in `ClipDiary/ClipDiary.entitlements` (merged
with the `ENABLE_*` build-setting entitlements). `CURRENT_PROJECT_VERSION`
tracks `MARKETING_VERSION`, so the per-PR version bump is what Sparkle compares.

The update feed is `docs/appcast.xml` (`https://clipdiary.app/appcast.xml`).
After publishing a release, the workflow EdDSA-signs the dmg with the
`SPARKLE_PRIVATE_KEY` repository secret, regenerates the appcast, and commits
it back to main (the version's CHANGELOG section is embedded in it as Markdown;
that is what the update window shows) — skipped with a notice while that secret doesn't exist.
**One-time setup still pending** to switch updates on: run Sparkle's
`generate_keys` once, put the printed public key in `ClipDiary/Info.plist`
(`SUPublicEDKey`, replacing the placeholder), and store the exported private
key (`generate_keys -x`) as the `SPARKLE_PRIVATE_KEY` secret — back that key
up; losing it strands every existing install on its current version.

## Roadmap ideas (not yet built)

- Drag-and-drop video files directly onto a calendar day.
- Year view and a "best of the year" export.

