---
name: verify
description: Build, launch and drive ClipDiary (native SwiftUI macOS app) to verify a change end-to-end.
---

# Verifying ClipDiary changes

## Build

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -scheme ClipDiary build
```

(`xcode-select` points at the CLT, so the `DEVELOPER_DIR` prefix is required.)

## Launch

The Debug build is a separate app, **ClipDiary Dev** (`amarcu.ClipDiary.debug`,
teal "DEV" icon), landing in DerivedData. Find it and launch with `open`:

```bash
ls -d ~/Library/Developer/Xcode/DerivedData/ClipDiary-*/Build/Products/Debug/"ClipDiary Dev.app"
osascript -e 'quit app "ClipDiary Dev"'   # a running instance keeps its old code
open <that .app path>
```

**Never quit, launch or drive the production app** (`ClipDiary`, in
/Applications) — the user may be using it. Always say "ClipDiary Dev" in
`osascript`/computer-use app names.

ClipDiary Dev has its own settings (sandbox container), so it reopens *its*
last project, never the user's real library. Projects for it live in
`~/Movies/ClipDiary-Dev/`; opening anything outside that folder shows a
warning alert (Cancel by default) — don't click through it onto a real
project. To test with real data, copy a project into `~/Movies/ClipDiary-Dev/`.

Identity/Sparkle/tests in one go: `Tools/check_environments.sh`.

## Drive

GUI surface → computer-use MCP (`request_access` for "ClipDiary Dev", tier full).
Useful entry points: the toolbar segmented control toggles calendar/timeline;
day cells / timeline clips open the day window; Create Video… opens the
render sheet.

Gotchas learned:
- The user may be actively using the machine — re-screenshot before every
  click; windows move and scroll between captures.
- Synthetic Escape key events from computer-use do not seem to reach the
  app (they failed to close an NSMenu). Don't treat a dead Escape handler
  as an app bug without a manual keyboard check.
- Navigating months persists `lastViewedMonth` in the project's
  settings.json — jumping around during verification changes the user's
  saved spot; consider restoring or telling them.
