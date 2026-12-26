# Changelog

All notable changes to ClipDiary are documented here, written for a human
reading what's new — not a raw commit log.

The format loosely follows [Keep a Changelog](https://keepachangelog.com/),
and versions follow [Semantic Versioning](https://semver.org/)
(`MAJOR.MINOR.PATCH`).

## [1.40.0] - 2026-12-25

- **One bad clip no longer stops you from exporting your video.** If ClipDiary
  can't read a clip, it leaves that clip out, saves the rest, and shows which
  clips were skipped and why. The skipped clips stay in your project.
- When clips are skipped, or an export fails, **Copy Details** and **Email
  Details…** let you send the technical information to the developer. Nothing
  is sent unless you send it. Before, all you saw was a message like "Export
  failed: Cannot Open".
- The preview also leaves out clips it can't read, and says so, instead of
  not opening.
- Exporting a video made only of silent clips no longer fails.

## [1.39.0] - 2026-12-25

- **ClipDiary asks once whether it may share anonymous usage data**, so it's
  possible to know if people come back and which features they use. Nothing is
  sent unless you choose **Share**. If you do, it sends things like "a video
  was exported" and a rough number of clips, never your videos, photos, music,
  file names, dates or captions. Change your mind at any time with **Share
  Anonymous Usage Data** in the ClipDiary menu. The full list is at
  [clipdiary.app/privacy](https://clipdiary.app/privacy/).

## [1.38.0] - 2026-12-25

- **ClipDiary now checks for updates by itself**, when you open it and then
  once a day while it stays open. It only shows a window when there is a new
  version. To turn this on or off, use **Automatically Check for Updates** in
  the ClipDiary menu. If you said no when ClipDiary asked about this before,
  it stays off until you turn it on there.
- **Fixed:** the update window now shows what's new in the version on offer,
  instead of a whole GitHub web page.

## [1.37.1] - 2026-12-25

- **Fixed:** in the day window, the panel on the right of a clip no longer
  runs over its divider line and off the edge of the window. The **Music**
  level buttons were wider than the panel; they now shrink to fit, and become
  a pop-up menu when the panel is very narrow.

## [1.37.0] - 2026-12-21

- **Crop the photos on a card.** Select an image in the card editor and the
  panel on the right shows the whole photo with a crop box over it. Drag the
  box to choose what shows, and the card updates as you go. The shape can be
  free, the photo's own, 16:9 or 9:16, **Larger…** opens a bigger view for
  fine work, and **Reset Crop** brings the whole photo back. The original
  image is never changed, so you can come back and re-crop at any time.
- Resizing an image on a card now keeps its proportions, and its yellow frame
  always sits right on the picture. Existing cards look the same as before.
- Development builds only: ClipDiary Dev no longer crashes at launch when the
  last project it had open is outside its own projects folder. It asks before
  opening it, as intended.

## [1.36.1] - 2026-12-14

- Nothing changes in the app you download. Behind the scenes, development
  builds are now a separate app, **ClipDiary Dev**, with its own icon,
  settings and projects folder and no automatic updates, so the real
  ClipDiary can be used on the same Mac it's developed on without the two
  interfering. Released builds keep the same identity, so updates, settings
  and recent projects carry on as before.

## [1.36.0] - 2026-10-27

- **Duck the soundtrack under individual clips.** Every clip now has a
  **Music** level (Off, Low, Medium or Full) under Playback in the day
  window's editors. It sets how loud the soundtrack plays while that clip is
  on screen, so one song can run across a whole stretch of clips but drop
  out under a video whose own sound you want to hear, or stay quietly
  underneath one where it matters less. The music fades down before a
  quieter clip starts and comes back up after it ends, so a clip set to Off
  is silent for its whole length.
- New videos start at **Off** and new photos at **Full**. Clips you already
  have stay at Full, so existing videos sound exactly as before. Adding a
  track from a clip's own music bar raises that clip from Off to Full.
- In the Soundtrack window, right-click a clip to set its music level (⌘Z
  undoes it). Each song's block draws a line showing where clips lower it.
  The editors' music bar shows the clip's level when it isn't Full.

## [1.35.1] - 2026-09-25

- **Fixed:** the Timeline view could freeze (spinning beach ball, never
  recovering) when scrolling into the last weeks of a large project. The
  timeline is now laid out in a way that can't get stuck, and it scrolls to
  the end normally.
- Changing the Timeline's thumbnail size keeps the same day at the top
  instead of jumping elsewhere.
- The "+N more clips" badge at the end of a busy day's filmstrip no longer
  gets squeezed onto two lines.

## [1.35.0] - 2026-09-24

- **Crop videos to any shape.** The video editor has a new **Crop shape**
  picker under the video, like the photo editor's. **Original** keeps the
  video's own shape, so the crop only zooms and pans; that's still the
  default. **Free** lets you drag the box to any shape, and **16:9** /
  **9:16** lock it to a landscape or portrait frame. For example, a portrait
  video can be cropped to fill a landscape project with no black bars. The
  photo editor's picker gains the Original option too.
- Reopening a cropped clip or photo now selects the shape its crop was made
  with, so adjusting the crop keeps that shape.
- **Fixed:** a cropped video in a project of the other orientation (e.g. a
  zoomed-in landscape clip in a portrait video) showed the parts of the frame
  outside the crop in the black bars around it. Now only the cropped area
  shows, in both the preview and the exported video.

## [1.34.1] - 2026-08-02

- The About panel no longer shows a redundant build number in parentheses
  next to the version, and now includes a contact email.

## [1.34.0] - 2026-08-01

- **Tags are gone.** The per-clip tagging (the tag chips on a clip) and the
  toolbar's tag filter have been removed — they weren't earning their keep.

## [1.33.0] - 2026-07-31

ClipDiary can now keep itself up to date, via the
[Sparkle](https://sparkle-project.org) auto-updater:

- **Check for Updates…** in the ClipDiary menu, plus periodic background
  checks. Updates arrive as the same signed, notarized disk image the
  website serves, and install in place.
- Each release also refreshes an update feed at `clipdiary.app/appcast.xml`
  (published by the release workflow; live once the update-signing key is
  configured).

## [1.32.0] - 2026-07-31

- **The website can now be found.** The landing page tells search engines what
  ClipDiary actually is: a proper title and description, a link preview card
  that shows the app instead of just the icon, machine-readable details about
  the app and its answers, plus a `robots.txt` and a sitemap. Every address it
  publishes now points at [clipdiary.app](https://clipdiary.app/).
- **A frequently-asked section on the landing page**, answering the questions
  people arrive with — whether clips have to be one second, whether an account
  is needed, where your files live, and which Macs it runs on.
- **A guide for people switching from 1 Second Everyday**, at
  [clipdiary.app/1-second-everyday-alternative-for-mac](https://clipdiary.app/1-second-everyday-alternative-for-mac/):
  how to request the 1SE data export, how the mashup-video import differs, what
  each route preserves, and what ClipDiary deliberately doesn't do.
- **The repository has a README**, so the project explains itself to anyone who
  lands on GitHub first.
- **The download counter is off the landing page.** It's still counted — open
  the site as `clipdiary.app/?stats` to see the total, or read it in the
  browser console, where it's always logged.

## [1.31.2] - 2026-07-31

- **Fixed: the disk image itself wasn't actually signed.** 1.31.1 notarized
  the app but not the `.dmg` container it ships in, so Gatekeeper still
  rejected the download. The `.dmg` is now signed before notarizing, so it
  opens cleanly.

## [1.31.1] - 2026-07-30

- **The download no longer triggers a Gatekeeper warning.** ClipDiary is now
  signed with a Developer ID certificate and notarized by Apple, so the first
  launch just works — no more clearing the quarantine flag by hand.

## [1.31.0] - 2026-07-29

- **ClipDiary now downloads as a disk image.** Releases ship `ClipDiary.dmg`
  instead of a zip: opening it gives the familiar window with ClipDiary beside
  an Applications shortcut to drag it into, rather than a loose app in your
  Downloads folder.
- **The download button hands you the app directly.** It used to drop you on
  the GitHub release page to find the file yourself; now the download starts
  on click.

## [1.30.0] - 2026-07-28

- **Downloads now build themselves.** Every merge to `main` publishes a new
  GitHub Release automatically: the app is archived, zipped as a universal
  (Apple silicon + Intel) build, and attached to a `vX.Y.Z` tag, with this
  changelog's entry as the release notes. That's what the landing page's
  download buttons point at, so they always hand out the newest version
  without anyone uploading anything by hand.
- Until the app is notarized by Apple, the builds are signed ad-hoc and macOS
  blocks the first launch, so every release note carries the one-time fix
  (**Open Anyway** in Privacy & Security, or clearing the quarantine flag from
  the terminal).
- **ClipDiary now runs on macOS 15 and later**, instead of demanding macOS 26.5.
  Nothing in the app actually needed 26.5 — the project was just built against
  whatever macOS was current at the time. The download works on Macs that
  haven't been upgraded in a while, and the landing page no longer bothers
  mentioning a system requirement.
- **The landing page shows a real screenshot** of the day window instead of a
  placeholder — the capture brings its own title bar and shadow, so the fake
  window frame around it is gone.
- Landing page tidy-up: both "Build from source" buttons removed (they pointed
  at a README section that doesn't exist — the header's GitHub link covers it,
  and now shows on phones too), the Privacy link dropped from the header, and
  both download buttons given the same label and the same destination instead
  of one scrolling down to the other.
- No app changes in this release.

## [1.29.0] - 2026-07-28

- **Added a landing page** for distributing ClipDiary publicly, in `docs/`,
  ready to serve with GitHub Pages. It introduces the app, walks through the
  three-step workflow (point it at your photo folders, pick the moments,
  create the video), lists what it does, and compares it with 1 Second
  Everyday for anyone thinking of switching. The download button points at
  the latest GitHub Release, and the page shows a live download count pulled
  from the Releases API once the first release exists.
- No app changes in this release: the page is a website, not a feature.

## [1.28.1] - 2026-07-08

- **Fixed**: the video Preview window's background was white, which looked
  odd around letterboxed/pillarboxed footage (e.g. portrait clips). It's
  black now, matching the picture.

## [1.28.0] - 2026-07-08

A usability and polish pass over the **Soundtrack** window:

- **Fade a song in and out**: the track inspector now has Fade in / Fade out
  controls (the render always honored them — now you can set them), and a
  track's fades draw as the classic corner ramps on its block in the lane.
- **See where a track ends, not just where it starts**: the inspector header
  and the track list now show the full range of days a song plays over
  ("Jun 7 – 9, 2026"), and the list's Day column became **Plays**.
- **⌫ removes the selected track** (with a confirmation, since the song's
  copied audio file is deleted too), and **⌘Z undoes** soundtrack edits —
  moves, resizes, trims, volume, name, and fade changes.
- **Easier to add a second song**: hovering an empty stretch of the lane now
  shows a ghost "＋ Add Track" block where a click would add one.
- **Pinch to zoom** the timeline around the pointer, and the zoom buttons now
  keep the middle of the view in place instead of drifting.
- **Volume slider got a 100% detent**: a tick marks normal volume, releases
  near it snap onto it, and double-clicking the percentage resets to 100%.
- **A missing or unreadable audio file is now called out** with a warning in
  the track list and an explanation in the inspector, instead of an
  eternally "loading" waveform.
- **Each track gets its own color** in the lane and the track list, so
  back-to-back songs no longer read as one block.
- Day headers show the **weekday** ("Sun 7") when zoomed in enough.
- Fixed a clip-duration badge that could wrap onto two lines on narrow
  timeline thumbnails, and the track list no longer fills its empty space
  with blank rows.

## [1.27.1] - 2026-07-07

- **Faster Timeline scrolling on large libraries**: a day's clip thumbnails
  now load lazily as they scroll into view instead of all at once, and
  generated thumbnails are now cached on disk (not just in memory), so they
  no longer have to be re-decoded from the original video every time the app
  launches.

## [1.27.0] - 2026-07-07

A big usability pass over the **Timeline** view:

- **Captions and tags show on each day row**, filling the previously empty
  space beside the thumbnails — the timeline now reads like a diary.
- **Days you haven't reviewed yet show up as gap rows**: a compact amber line
  for any stretch of days with no clips but with footage waiting in your
  source folders, with a "Review Sources…" shortcut straight into it. (Hidden
  while a tag filter is on.)
- Each day now shows its **clip count and total length** under the date, and
  busy days that don't fit fade out with a **"+n" chip** instead of hiding
  clips behind an invisible scroll.
- The timeline caught up with the calendar's interactions: **hover a row for
  a ▶ day preview**, right-click for Edit This Day / Review Sources / Preview
  Day, and use the **arrow keys** to move between days and clips (Return
  opens, Space previews, Esc clears).
- The sticky month header gained a **Preview button** for that month, and the
  month name is now a **jump menu** (any month, or Today).
- A small **S–L slider** (bottom right) resizes the thumbnails.
- Clip lengths read as "0:06" instead of "0:05.87", switching back to the
  calendar lands on the month you scrolled to, and the toolbar stays opaque
  so thumbnails no longer bleed into the window title.

Also fixed: with scroll bars set to "Always" in System Settings, the day
window's thumbnail rail no longer loses its left margin (clipping the
section headers) once enough clips make its scroll bar appear.

## [1.26.0] - 2026-07-07

A polish pass over the Create Video window, now titled **Render Video**:

- **Nothing jumps around anymore.** The Cover and Ending rows sit on a fixed
  grid — the card menus stay the same width, the duration stepper and fade
  button keep their place (disabled instead of hidden) — and the window holds
  one fixed size: switching between Month, Year, All and Custom, wide clip
  counts, or the export progress appearing no longer nudge its height.
- **Clearer at a glance**: the counts row now says "12 videos · 3 photos"
  instead of bare icons, thin dividers group the sections, and an empty
  range explains itself ("No clips in July 2026") instead of silently
  graying out Preview and Save.
- **Months and years without clips are grayed out** in the month/year menus,
  so it's obvious which periods have content before picking one.
- **The render orientation is visible** in the corner ("Landscape · Project
  Settings") and clicking it opens Project Settings to change it.
- **Exports can be cancelled**: while saving, the Cancel button becomes
  Cancel Export and stops the render, cleaning up the partial file.
- **The preview window shows its build progress.** While the preview is
  stitched together (slow on photo-heavy ranges) a progress bar with a
  percentage now appears — the old "Preparing preview…" hint was drawn
  black-on-black in light mode, so the window just looked frozen.

## [1.25.0] - 2026-07-07

The calendar is now properly interactive:

- **Hover a day** and it highlights, with a ▶ button to preview just that
  day's clips stitched together — the same single-day preview the day
  window offers, without opening it.
- **Click a day's blue badge** to peek at its picked clips in a small
  filmstrip; clicking a thumbnail jumps straight to editing that clip.
- **Keyboard navigation**: arrow keys move a selection around the grid
  (crossing into neighbouring months), Return opens the selected day,
  Esc clears the selection, and ⌘← / ⌘→ flip months.

## [1.24.1] - 2026-07-07

A readability pass over the month calendar:

- **Every day with picked clips now shows the same blue `count · length`
  badge.** Before, a day with a single clip showed only its duration (with
  trim-editor precision, like "0:09.75") and hid the count.
- **Totals round to whole seconds** — the calendar and timeline month headers
  no longer show centiseconds, and anything over an hour reads as `h:mm:ss`
  instead of a huge minute count.
- **The month header's stats are labeled** — "Picked" and "To review" chips
  replace the three bare number clusters that only a tooltip could explain.
- **Day numbers are legible on any photo**: they sit in a small dark pill
  (as does the footage tally) instead of relying on a gradient that darkened
  a big slice of every thumbnail.
- **Weekday names are spelled out** ("Sun Mon Tue…") instead of the ambiguous
  single letters.
- **Out-of-month cells are lightly grayed out**, so where the month starts
  and ends reads at a glance.

## [1.24.0] - 2026-07-05

A precision-and-polish pass over the day window:

- **Click anywhere on the filmstrip to jump the playhead there** — no more
  playing in real time (or 5-second skips) to reach a moment. Dragging scrubs
  continuously; the yellow in/out handles still win when you grab them.
- **A current-time readout** sits beside the play button, so Set In / Set Out
  are precise instead of eyeballed. The in and out times are now labeled
  ("In 0:22.21" / "Out 0:29.18") so the numbers read unambiguously.
- **A time ruler under the filmstrip** gives the strip a time scale to aim
  at; the "Trim x of y" summary moved down beside it, decluttering the
  transport row.
- **Nudge trim points from the keyboard**: ⌥←/→ moves the in point by 0.1s,
  ⌥⇧←/→ the out point — for frame-tight cuts the filmstrip is too coarse
  for. Listed in the Keyboard Shortcuts window.
- **Deleting now asks first.** Delete Clip / Delete Photo / Delete Card show a
  confirmation dialog — deleting was a single unrecoverable click before.
- **Editing a picked clip now shows what it is**: the side pane header names
  the original source file with its resolution, full length and capture time,
  plus a Reveal in Finder link.
- **The editors' side pane is grouped** into Details / Playback / Placement
  sections instead of one flat stack of controls.
- **The video crop box stays subtle until you hover it**, and a cropped video
  wears a "Cropped ✕" badge — click it to clear the crop (replacing the old
  Reset Crop button hidden at the bottom of the pane).
- **The day rail tells time**: source thumbnails badge when each photo/video
  was shot (e.g. "2:14 PM"), and the section headers tally total length —
  Picked shows the day's contribution to the month video, Available the
  footage left to review.
- **Day window titles include the weekday** ("Tue, Jun 16, 2026") — it's a
  diary, after all.
- The editors' music bar is slimmer, and its empty state now reads
  "＋ Add Track" — matching the Soundtrack window's terminology.

## [1.23.1] - 2026-07-02

Robustness and speed fixes from the soundtrack feature's code review:

- **A song whose file goes missing or can't be read no longer vanishes from
  the Soundtrack window.** It stays visible in the lane and the track list, so
  it can still be selected and removed — before, such a track was stuck in the
  project with no way to reach it.
- **The day editor's music bar no longer claims a song is playing where it has
  actually run out.** A short song placed open-ended used to show as "playing"
  over every later clip forever — hiding their "＋ Add music" bar. Each track
  now records its file's length when added, and the bar respects it.
- **A safety net against overlapping songs.** Degenerate data left by later
  clip edits (e.g. re-trimming a clip two songs met on) could make two songs
  play at once; spans are now clamped at render so what plays always matches
  what the lane shows.
- **Errors now appear over the Soundtrack window itself.** "A song already
  starts on that clip" (and file-copy failures) used to alert on the main
  calendar window, which could be behind or on another screen.
- The **Listen** playhead keeps moving (and the preview still stops at the
  trim window's end) while a menu is open or the window is being resized.
- **Faster on big projects:** song waveforms are decoded once and cached
  (reopening the Soundtrack window is instant), several songs load in
  parallel instead of one after another, dragging a block no longer rescans
  every clip on each mouse move, and browsing the main timeline does less
  per-frame bookkeeping.

## [1.23.0] - 2026-07-02

Soundtrack window polish:

- **Clicking a clip's thumbnail opens the day editor** on that clip — the same
  shortcut the main window's timeline view has.
- **A new song now fits the clip you click**: it starts at the clip's start
  (not at the exact spot you clicked, which used to leave a sliver of silence)
  and ends with the clip. If an earlier song spills into that clip, the new
  one starts right where it ends instead.
- **Long clips draw as a filmstrip**: the thumbnail repeats to fill the clip's
  width, instead of one left-aligned frame followed by an empty gap.
- The timeline now keeps a small margin on **both** sides of the window — the
  right edge used to sit flush.
- **Esc closes the Soundtrack window.**

## [1.22.0] - 2026-07-02

- **Songs can now be trimmed in the Soundtrack window.** Selecting a track
  shows the whole song's waveform under the volume slider, with a yellow
  window over the part that plays — the same idiom as trimming a video. Drag
  the left edge to cut into the song (skip a long intro: the block on the
  timeline starts later, and everything you keep stays in sync with the
  picture), drag the right edge to set where it stops, or drag the window
  itself to slide *which part* of the song plays without moving the block on
  the timeline at all. Edge drags respect neighbouring tracks, just like
  dragging blocks in the lane.
- A **Listen** button next to the trim bar plays exactly the selected part of
  the song (with a moving playhead), so you can check a cut by ear before
  previewing the whole video.
- The trim bar **zooms** (−/+ buttons, up to 64×), keeping the selection
  centered as you zoom — so a few-seconds window on a four-minute song is
  comfortable to grab and adjust instead of a few pixels wide. When zoomed,
  drag the waveform outside the selection (or scroll sideways) to pan along
  the song.
- **Restore Full Length** now also clears the trim, going back to the whole
  song from its top.

## [1.21.0] - 2026-07-02

- **The Soundtrack window's Preview button now plays what's on screen.** It
  used to preview the month the window was opened from, which went stale the
  moment you scrolled somewhere else. Now it previews exactly the days scrolled
  into view (edge days that are partly visible count in full), and its label
  names them — "Preview Jun 12 – 28" — updating live as you scroll. So you
  scroll to choose *where* and zoom to choose *how much*: zoom in to audition
  one transition, zoom out to run several months.
- Removed the "Drag a song to move it…" hint caption from the Soundtrack
  window's header — the controls explain themselves by now, and the header
  reads cleaner with just the Preview and zoom buttons.

## [1.20.0] - 2026-07-01

- **The Soundtrack window now has a track list.** Below the timeline, a table
  lists every track in the order it plays, showing which day it starts on, how
  much of it is **Used** (how long it plays here) and its **Total** length (the
  full audio file). Click a row to select that track — it highlights in the
  timeline above and scrolls into view if it's off-screen — so you can jump
  between tracks without hunting along the timeline.
- **Rename a track.** The selected-track panel (to the right of the list) now
  lets you give a track a friendlier name instead of the imported file name; it
  also shows how much of the track plays vs. its full length, and holds the
  volume slider, a Remove button, and…
- **Restore Full Length.** One click extends a track back to playing its whole
  audio file. If another track is in the way it's extended only as far as it
  fits, with a warning explaining why.
- Removed the track's numeric "starts at … seconds" field from the editor — it
  wasn't useful; the timeline and the list's day/length columns already show
  where a track sits.
- **You can now drag a track past another to reorder it.** Previously a track
  stopped when it bumped into its neighbour; now dragging its body far enough
  leaps it over the other track into the free space on the far side (as long as
  there's room), so moving an early track to play after a later one just works.
- A new track's name now defaults to the file name **without its extension**
  (e.g. "Summer Song" rather than "Summer Song.mp3").
- Removing a track now selects the next one (or the previous one if it was the
  last), so you can delete several in a row without re-selecting each time.
- **The video's edge fades now take the music with them.** When Create Video's
  Cover/Ending is None and a fade-in/fade-out is set, the background music
  ramps in and out together with the picture instead of playing at full volume
  through the fade and cutting off. A clip fading mid-video still leaves the
  music untouched — only the video's own edges duck it.
- **Fixed: music placement in tag-filtered videos.** Rendering with a tag
  filter used to lay songs at the wrong times once the filter skipped clips;
  the music now stays aligned with the clips it was placed over and skips
  across the filtered-out stretches (resuming mid-song), the same way the
  picture skips those days.
- **Soundtrack robustness.** Deleting or re-dating clips no longer breaks the
  songs placed around them: a song whose end clip goes away now ends on the
  clip before it (instead of silently stretching to the end of the project),
  a song whose span collapses stays visible and editable over its start clip
  (instead of vanishing from the timeline while still being in the project),
  and dragging one song onto a clip that already starts another snaps back
  (instead of silently destroying it). Adding a song over such a clip now
  explains why it can't, instead of doing nothing.

## [1.19.0] - 2026-06-30

- **Add music right in the day editor, as a bar under the clip.** The side-pane
  "Soundtrack" status is gone; in its place a music bar sits directly beneath the
  clip's own audio waveform (and under the photo for photo clips). When nothing
  is playing over the clip it reads "＋ Add music" — click it, pick a song, and
  it's laid over the clip (starting when the clip starts, ending when it ends)
  with its waveform shown right there. Once music is on a picked clip the bar is
  read-only and clicking it opens the Soundtrack window to fine-tune the timing,
  span, or volume.
- **You can now add music while reviewing an "available" clip**, before adding it
  to the day — just like trimming or cropping. Preview Trim and Play both play
  the video with the song mixed on top, so you can hear the combination first;
  when you add the clip, the music comes with it. (A song added to a clip you
  then skip without adding is cleaned up automatically.)

## [1.18.1] - 2026-06-30

- **Fixed: black video when previewing/exporting a range that a song spills out
  of.** If a soundtrack song started inside the chosen range but was set to stop
  on a clip *outside* it (e.g. a May song that ends on a June clip), previewing
  just May played the audio over a black picture, while previewing everything
  looked fine. The song was being laid down a few milliseconds past the end of
  the last video, which left the rendered video "uncovered" at the very end and
  turned the whole picture black. Songs are now trimmed exactly to the end of
  the video, so the range previews and exports correctly.

## [1.18.0] - 2026-06-30

- **Day window: music moves to the Soundtrack timeline.** The clip editor no
  longer has inline audio controls. Instead it shows a read-only **Soundtrack**
  status — which song plays over the current clip, and whether it starts here or
  carries in from an earlier day — and a button to jump to the Soundtrack window
  to make changes. When a clip has no music, **Add Music…** lets you pick a file:
  it's placed starting on that clip and the Soundtrack timeline opens on that day
  with the new song selected, ready to position. All timing, volume, and
  start/stop editing now lives in one place — the Soundtrack window.

## [1.17.4] - 2026-06-30

- **Soundtrack timeline: bigger clip thumbnails.** The clip strip is 50%
  taller so thumbnails are easier to make out, each clip now has rounded
  corners, and the "Clips"/"Audio" row captions (redundant once you've used it
  once) are gone.

## [1.17.3] - 2026-06-30

- **Soundtrack opens where you're already looking.** The Soundtrack window now
  lands on the same stretch of time the main window is showing: open it from the
  calendar on May 2026 and it scrolls to May 2026; open it from the timeline
  scrolled to a particular day and it scrolls to around that day, instead of
  always jumping to the last-viewed calendar month.

## [1.17.2] - 2026-06-30

- **Soundtrack timeline: much faster on big projects.** Opening the Soundtrack
  on a project with thousands of clips no longer hangs on a spinner, and
  scrolling/zooming is smooth again. The timeline now only builds (and decodes
  thumbnails for) the clips actually scrolled into view instead of the whole
  project at once, skips thumbnails for slivers too thin to show one, and
  caches the timeline layout and day/month grid so they aren't recomputed on
  every scroll frame.

## [1.17.1] - 2026-06-30

- **Soundtrack timeline: clearer month boundaries.** Added a month-name row
  above the day numbers (the day row now just shows the day number). The month
  name stays in view as you scroll — as long as any of a month's days are on
  screen, its name is too. A full-height line divides one month from the next,
  while the lighter day separators stop just below the month name, and thin
  rules underline both header rows.

## [1.17.0] - 2026-06-29

- **New: lay audio tracks over your clips.** In the clip editor (video or
  photo) you can now **Add Audio…** — pick an mp3, wav, m4a, etc. — to play a
  song or sound over a clip in the rendered video. The audio **mixes** with the
  clip's own sound and **plays on its own over photos** (which are silent).
  - **Start offset:** choose when the audio begins relative to the clip — `0`
    plays them together, a **positive** value starts it later (silence first),
    a **negative** value means the song is already partway in when the clip
    begins.
  - **Spanning multiple clips:** set a track to play for *Multiple clips* and it
    keeps going across the following clips. To stop it, open a later clip and
    click **"End audio here."** If the file is shorter than the span, it plays
    once and then goes silent (no looping).
  - **Volume:** each audio track has its own 0–400% level (boosts above 100% are
    only audible in the saved file, like clip volume).
  - Audio files are copied into a new **`Audio/`** folder in the project, and
    are cleaned up when the clip using them is deleted. Back up `Audio/`
    alongside `Clips/`.
- **New: a Soundtrack timeline.** A new **Soundtrack** toolbar button opens a
  timeline of your clips laid end-to-end, with an audio lane beneath. Click an
  empty part of the lane to add a song; drag a song to reposition it, drag its
  right edge to set where it stops and its left edge where it starts. Songs
  never overlap, and what you see is exactly what renders. Zoom in/out and
  preview the month from the same window.

## [1.16.1] - 2026-06-29

- **Fixed: cropping a Live Photo's still could save it as an unplayable
  video.** When adding a Live Photo, switching between its **Photo** and
  **Video** options could leave the still image saved as a video clip — it
  showed a blank thumbnail, wouldn't play in the editor, and broke that whole
  month's preview/export with a "Cannot Open" error. The copied file now always
  matches what the clip actually is. (An existing bad clip can be fixed by
  removing and re-adding the photo.)

## [1.16.0] - 2026-06-24

- **Crop videos.** The trim editor now shows a yellow crop box right on the
  video, just like the photo editor — drag the corners to zoom in and drag inside
  to reposition. The crop keeps the video's shape (it zooms and pans, never
  stretches) and the same crop applies to the whole clip, showing up in the day
  window, the preview, and the exported video. Use **Reset Crop** to go back to
  the whole frame.
- **Player controls moved off the video.** Because the crop box sits on top of
  the video, the floating controls that used to overlay the picture are gone.
  Instead there's a play/pause button next to Preview Trim, and **Space** toggles
  play/pause (as the old controls did). The filmstrip still shows the playhead.

## [1.15.0] - 2026-06-22

- **Keyboard shortcuts cheat sheet.** ClipDiary works best with the keyboard, so
  there's now a window listing every shortcut, grouped by where it's used —
  projects, the calendar, the day window, and the trim and photo editors. Open it
  from **Help ▸ ClipDiary Keyboard Shortcuts** or just press **⌘/** anytime.
- **Shortcut hints in tooltips.** Hovering a control that has a keyboard shortcut
  now shows the key in its tooltip, including the Project Settings button (⌘,) and
  the trim editor's ← / → skip.

## [1.14.0] - 2026-06-22

- **Audio waveform under the trim filmstrip.** The video trim editor now shows
  a waveform of the clip's audio in a slim lane beneath the thumbnail strip,
  aligned to the same timeline. You can see at a glance where someone starts and
  stops speaking, making it easy to set the in/out points right at those moments.
  The waveform dims along with the filmstrip outside the selected range, and
  clips with no audio simply show the filmstrip as before.

## [1.13.0] - 2026-06-21

- **New Timeline view.** A toolbar switch (top-left) now flips the main window
  between the month **Calendar** and a new **Timeline**: one continuous scroll
  across your whole project, with every day that has clips shown as a row of its
  clip thumbnails, grouped under sticky month headers. It opens scrolled to the
  month you were viewing, and the tag filter still scopes it. Clicking any clip
  opens that day's editor with that exact clip already selected. Your choice of
  Calendar vs. Timeline is remembered between launches.

## [1.12.0] - 2026-06-21

- **Smoother audio at every cut.** The video still cuts hard between clips (no
  dissolve), but each clip's sound now dips briefly to silence right at the
  join — fading out over its last ~0.06s and in over the next clip's first
  ~0.06s. This matches what the 1 Second Everyday app does and removes the
  abrupt jump in volume / room tone (and the occasional click) you'd hear where
  two clips with sound were spliced together. The very start and end of the
  video are unchanged — those are still governed by the per-period cover/ending
  fades. Applies to both Preview and the saved file.

## [1.11.1] - 2026-06-20

- **Fixed phantom thumbnails after switching projects.** Creating or opening a
  new project while the calendar was still drawing the old one's thumbnails
  could leave stale thumbnails stuck on some days — days that were actually
  empty in the new project (clicking them showed nothing and the clip count read
  0). The calendar now discards a thumbnail load that finishes after the project
  has already changed.

## [1.11.0] - 2026-06-20

- **Copy a clip to another project ("post to project").** When you're editing a
  picked clip in the day window, a new **Copy to Project** button copies that
  clip — its trim, crop, tags, caption, date, volume and fade — into another
  ClipDiary project. This mirrors keeping one shared timeline for all the kids
  and pulling a handful of clips into each child's own project (e.g. for a
  birthday video), where you're then free to retime or add to them
  independently. The menu lists the projects you copied to recently for
  one-click reuse, and **Choose Project…** lets you pick any project folder. A
  title card placed on a day can be copied too — its design comes along.
  Re-posting the same clip reuses the media already in the target instead of
  duplicating the file.

## [1.10.1] - 2026-06-20

- **The app now has its own icon.** A colourful filmstrip-with-play-button tile
  (sunset gradient) replaces the blank default icon, so ClipDiary is
  recognisable in the Dock, Launchpad, and the app switcher.

## [1.10.0] - 2026-06-20

- **Cards are now live everywhere they're used.** Editing a card — its text,
  colours, image, or layout — now flows through to every place it appears the
  next time you preview or save a video: its covers, its endings, and any day it
  was placed on. Previously a card was frozen into a snapshot the moment you
  used it, so later edits didn't show up. (Re-rendering an existing video will
  now reflect the card's current design.)
- Because of this, a card no longer carries its own "show for" duration. A card
  placed on a day keeps its own display duration (adjust it with the duration
  stepper in the editor, just like a photo), and the **Cover** and **Ending**
  cards get a new "show for N.Ns" duration control right in the Create Video
  window, set per time range.
- The card editor now shows a **"Where it's used"** panel — which time ranges
  use the card as a cover or ending, and which days it appears on — so before
  editing you can see what a change will affect, and Duplicate it first if you'd
  rather leave those videos as they are.
- Selecting a card in the day editor now has an **"Edit Card…"** button that
  opens that card straight in the card editor; when you close it, the day's
  preview updates to the card's new design.
- The Cards gallery now shows a **usage count** under each card ("3 uses"),
  with a tooltip breaking it down by days / covers / endings — at a glance you
  can tell which cards are in use before editing or deleting them.

## [1.9.0] - 2026-06-20

- The **Cover** and **Ending** cards (and their fades) in the Create Video
  window are now remembered **per time range**. Set a cover and ending for
  "2025", switch the range to "May 2026" and the selectors reset to None so you
  can choose that month's own bookends — switch back to "2025" and your earlier
  choices reappear. Each month, year, custom span, and "All clips" keeps its own
  cover/ending, and Preview and Save use whichever belongs to the chosen range.
- When **Cover is None**, the fade button now offers **"Fade in first clip"** —
  the video opens by fading the first clip up from black. Likewise, when
  **Ending is None**, **"Fade out last clip"** fades the last clip to black at
  the end (video, audio and date stamp together). Both are remembered per time
  range alongside the cover/ending choices. This replaces the old project-wide
  "Fade out the last clip" setting, which has been removed from Project Settings
  — the ending fade now lives in the Create Video window, per range.

## [1.8.0] - 2026-06-19

- Video clips now have a **volume control** in the clip editor. Each clip
  defaults to 100% and can be dialed anywhere from 0% (muted) to 400% (boosted —
  useful for a very quiet clip) with the slider; click the speaker icon to snap
  back to 100%. The level is applied to the exported video and rides along with
  any fade in/out. The in-app preview reflects muting/attenuation but plays
  boosts above 100% at 100% (a player limitation) — use Save… to hear a boost.
  Photos are silent, so they don't show the control.

## [1.7.0] - 2026-06-19

- The Review window and the per-day editor are now **one window**. Clicking a
  calendar day opens it on that day's already-picked clips (and its "Review
  Sources…" right-click option opens it on the day's source media). The separate
  "Edit Day" window and the per-cell **+** button are gone.
- A new **left thumbnail rail** shows the whole day at a glance: a *Picked*
  section (the clips you've added — click to edit, drag to reorder) and an
  *Available* section (every photo/video captured that day, with an "✓" badge on
  ones you've already used). Click any thumbnail to jump straight to it instead
  of only stepping through with ↑/↓.
- **Previous / Next Day** toolbar buttons (`<` / `>`) step between days that
  have media, without going back to the calendar.
- Editing a picked clip now uses the same roomy two-column layout as reviewing
  (big media on the left, all the controls in a side pane), so editing and
  reviewing look and feel the same.

## [1.6.1] - 2026-06-18

- Much faster on large libraries (thousands of clips). Moving between months in
  the calendar used to take several seconds because every day cell rescanned the
  whole library; days are now looked up by an index, so navigation is near
  instant. Switching between clips in a day's editor was also slow — it re-saved
  the entire library on every click even when nothing changed; it now only
  writes when there's an actual edit.

## [1.6.0] - 2026-06-18

- New **Import ▸ Import 1SE Data Export…**. If you request your data from the
  1 Second Everyday website ("Download Your Data") and unzip it, ClipDiary can
  now read that folder directly: it picks up every snippet's real date from the
  export, so there's no scanning, OCR, or date-guessing like there is when
  importing a mashed-together 1SE video. Choose the unzipped folder, pick which
  of your 1SE projects to bring in, and each clip is copied in on its own day,
  at its full length, with the date stamp on and its **1SE caption** carried
  over — matching how it looked in 1SE. Tip: import each 1SE project into its
  own ClipDiary project (create or open the destination first).

## [1.5.0] - 2026-06-18

- The calendar's month title is now clickable: it opens a small popover with
  a year stepper and a grid of all twelve months, so you can jump straight to
  any month or year (or back to "this month") in one or two clicks instead of
  stepping through with the arrows. The familiar prev/next-month chevrons are
  still there for one-step navigation.

## [1.4.0] - 2026-06-17

- Importing a 1SE video now fixes misread dates automatically. A 1SE export
  always plays its days in order, so any date the scan reads "out of order"
  (jumping back in time, or into the future) is a misread — usually a busy
  background making the burned-in date stamp briefly unreadable. ClipDiary now
  snaps each misread back onto the day it actually belongs to and re-joins the
  pieces of a day that a misread had split apart. Previously a single day could
  turn into stray clips on the wrong dates (e.g. parts landing on "Feb 03 2025"
  and "Feb 08 2026" instead of all on "Feb 08 2025"); now it stays one clip.
- The import review screen now shows a frame from each day, highlights the
  auto-corrected days (including what their stamp was misread as) so you can
  verify them at a glance, and lets you adjust any date inline before importing.

## [1.3.0] - 2026-06-16

- Polished the card editor: the card now sits at the top of the canvas (with
  any extra height left empty below) so it lines up with the inspector, instead
  of drifting toward the bottom of a tall window.
- Added a hairline frame around the card on the canvas, so a card whose
  background matches the window (e.g. white) still shows its exact extent.
- Added a "Grid" toggle to the card editor toolbar that overlays an evenly
  spaced dotted grid (10 columns × 6 rows) to help line elements up and judge
  spacing to the edges. It's a view aid only and isn't saved with the card.
- Replaced the text-size slider in the card editor with a number field (shown
  as a percent of the card height) plus up/down arrows, so a size can be typed
  or nudged precisely.

## [1.2.0] - 2026-06-16

- Reworked the review window into two columns: the photo or video (with its
  trim/crop controls) now fills the whole left side and is much larger, while
  tags, caption, transition, the day picker, the date-stamp toggle and the
  item's day/file context moved to a pane on the right. The context now reads
  as a single line (e.g. "Thu, May 28, 2026 5:30 PM") above the position and
  file name. Revert and Add to Clips sit at the bottom of that pane. Drag the
  divider to resize the pane (the width is remembered). The per-day clip editor
  keeps its single-column layout.
- Moved the "undated" jump button out of the review window and onto the
  calendar toolbar, where it opens the review window straight on the undated
  photos and videos.
- For Live Photos in review, the "Live Photo" label and the Photo/Video switch
  now sit in the media column instead of a top bar, so the right pane lines up
  with the top of the photo.
- Added a "Preview Day" button to the review window's picked-clips strip (shown
  when the day has clips) so you can play back the day without leaving review.
- Each project now remembers the calendar month you were last viewing and
  returns to it when reopened, instead of always jumping to the current month.
- Made the clip caption in rendered videos a bit smaller (about 22% smaller
  than the date stamp) so it sits less heavily over the footage.

## [1.1.1] - 2026-06-16

- The day editor now opens in its own window and remembers its position and
  size between openings, matching the review window.
- Press **Esc** to close the review window, like the app's other windows.
- Renamed the card text "Colour" label to "Color".
- Fixed "Preview Day" (and the month/year preview) not reflecting a clip's
  unsaved edits — caption, transition, trim and the like now show up in the
  preview right away.
- Video players no longer dim the picture when the playback controls appear on
  hover, so you can keep watching without moving the mouse away.
- Deleting a clip in the day editor now keeps the window open and moves to the
  previous clip (or the next one), closing only when the last clip is removed.
- Photo display duration: the value can now be typed into a box, the **−** and
  **+** keys adjust it, and a newly reviewed photo defaults to the duration you
  last used (remembered per project).
- Fixed the letterbox bars (e.g. beside a portrait photo) flashing green during
  a clip's fade in/out — they now stay black throughout the transition.
- Preview window: dropped the orientation label in the top-right corner, and
  **Esc** now closes the window like the app's other windows.

## [1.1.0] - 2026-06-16

- **Separate "review" and "edit" on each calendar day.** Hovering a day cell
  reveals a **+** button in its bottom-right corner that opens the review window
  to add that day's clips. Clicking anywhere else on the day opens the day editor
  to rearrange, retrim, or add a card to the clips you've already picked —
  which works on empty days too.

## [1.0.0] - 2026-06-16

First tracked version. ClipDiary is a native macOS app for making "1 second
a day" style monthly memory videos, with:

- A project-based library with a month calendar view.
- **Source folders + review workflow**: point at a folder of photos/videos,
  then step through each day's media to pick, trim, and crop clips.
- A trim editor for videos (drag in/out points on a filmstrip) and a crop
  editor for photos, with adjustable display duration.
- Live Photos support (choose the still or the motion clip when picking).
- Tags, captions, and per-day reordering of clips.
- A burned-in date stamp on rendered video, toggleable per clip.
- Per-clip fade transitions (picture, audio, and date stamp).
- Title cards (covers, endings, day slides), pasted in with ⌘V.
- Preview and export for a month, a year, a custom date range, or the whole
  library, with portrait/landscape orientation and an optional ending
  fade-to-black.
- Importing one-off media files and splitting a mashed 1 Second Everyday
  export into per-day clips.
