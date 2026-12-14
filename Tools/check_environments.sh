#!/bin/bash
# Builds ClipDiary in both configurations and checks that each carries the
# identity it should (see "Development vs. production builds" in CLAUDE.md):
#
#   Release → ClipDiary      amarcu.ClipDiary        production   Sparkle feed set
#   Debug   → ClipDiary Dev  amarcu.ClipDiary.debug  development  no Sparkle feed
#
# Then runs the unit tests (hosted in the Debug build). Builds go to a
# throwaway DerivedData folder; nothing is installed or launched, and no
# production data is touched.
#
#   Tools/check_environments.sh            # build both + run the tests
#   Tools/check_environments.sh --no-test  # build + check only
#
# Needs full Xcode. On a machine whose xcode-select points at the Command Line
# Tools, run it as: DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Tools/check_environments.sh
set -euo pipefail
cd "$(dirname "$0")/.."

derived="$(mktemp -d -t clipdiary-envcheck)"
trap 'rm -rf "$derived"' EXIT
failures=0

check() { # label expected actual
  if [ "$2" == "$3" ]; then
    printf '  ok    %-28s %s\n' "$1" "$3"
  else
    printf '  FAIL  %-28s expected "%s", got "%s"\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || echo "<missing>"; }

verify_app() { # config app-name bundle-id environment feed icon
  local app="$derived/Build/Products/$1/$2.app"
  echo "$1 → $app"
  if [ ! -d "$app" ]; then
    echo "  FAIL  app bundle not found"; failures=$((failures + 1)); return
  fi
  check "CFBundleIdentifier" "$3" "$(plist "$app" CFBundleIdentifier)"
  check "CFBundleName" "$2" "$(plist "$app" CFBundleName)"
  check "CFBundleExecutable" "$2" "$(plist "$app" CFBundleExecutable)"
  check "ClipDiaryEnvironment" "$4" "$(plist "$app" ClipDiaryEnvironment)"
  check "SUFeedURL" "$5" "$(plist "$app" SUFeedURL)"
  check "CFBundleIconName" "$6" "$(plist "$app" CFBundleIconName)"
}

for config in Release Debug; do
  echo "Building $config…"
  xcodebuild -project ClipDiary.xcodeproj -scheme ClipDiary -configuration "$config" \
    -derivedDataPath "$derived" build >"$derived/build-$config.log" 2>&1 \
    || { echo "  FAIL  $config build — see log:"; tail -n 30 "$derived/build-$config.log"; exit 1; }
done

verify_app Release "ClipDiary" "amarcu.ClipDiary" "production" \
  "https://clipdiary.app/appcast.xml" "AppIcon"
verify_app Debug "ClipDiary Dev" "amarcu.ClipDiary.debug" "development" \
  "" "AppIcon-Dev"

if [ "${1:-}" != "--no-test" ]; then
  echo "Running unit tests (Debug)…"
  if xcodebuild -project ClipDiary.xcodeproj -scheme ClipDiary -configuration Debug \
       -derivedDataPath "$derived" test >"$derived/test.log" 2>&1; then
    grep -E "Executed [0-9]+ tests" "$derived/test.log" | tail -n 1 | sed 's/^/  ok    /'
  else
    echo "  FAIL  unit tests:"; grep -E "error|failed" "$derived/test.log" | tail -n 30
    failures=$((failures + 1))
  fi
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed."; exit 1
fi
echo "All environment checks passed."
