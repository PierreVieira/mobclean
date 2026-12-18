#!/bin/bash
# Draws the README's opening image, docs/images/readme-hero-{light,dark}.webp: the real app's window and the real
# command's table, both on the app's example data (app/Fixtures/standard), laid out by hero.html.
#
#   scripts/readme-hero/generate.sh
#
# Needs Xcode, xcodegen, Go and Google Chrome. The app comes to the front for a few seconds, twice: keep the mouse and
# the keyboard still. The sidebar is translucent, so it takes a little of what is behind the window. The terminal you
# run it from may need the Screen Recording permission.
set -euo pipefail
cd "$(dirname "$0")/../.."
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
work=$(mktemp -d)
suite="mobclean-readme-hero-$$"
pid=
finish() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  for theme in dark light; do
    defaults delete "$suite-$theme" >/dev/null 2>&1 || true
    rm -f "${HOME:?}/Library/Preferences/$suite-$theme.plist"
  done
  rm -rf "${work:?}"
}
trap finish EXIT

(cd app && xcodegen generate --quiet && xcodebuild build -project Mobclean.xcodeproj -scheme Mobclean \
  -destination 'platform=macOS' -derivedDataPath build/dd -quiet)
app="$PWD/app/build/dd/Build/Products/Debug/mobclean.app"
swiftc -o "$work/window" scripts/readme-hero/window.swift
go run ./scripts/readme-hero/report app/Fixtures/standard/scan.json |
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' > "$work/report.txt"

# This build of the app, and no other mobclean: the command has the same name.
running() { pgrep -f "^$app/Contents/MacOS/mobclean" || true; }

capture() { # theme, then the arguments that set the app's appearance
  local theme=$1 before window=
  shift
  before=$(running)
  # Preferences of its own: a second launch on the same ones doesn't scan again at once.
  # open, and not the binary itself, so the window comes to the front, with its colors.
  open -n "$app" --env MOBCLEAN_FIXTURES="$PWD/app/Fixtures/standard" --env MOBCLEAN_SKIP_ONBOARDING=1 \
    --env MOBCLEAN_DEFAULTS_SUITE="$suite-$theme" \
    --args -ApplePersistenceIgnoreState YES -AppleLanguages "(en)" -AppleLocale en_US "$@"
  for _ in $(seq 40); do
    # The app opened here, never one that was already running.
    pid=$(running | grep -vxF "${before:-none}" | head -1 || true)
    if [ -n "$pid" ]; then window=$("$work/window" "$pid"); fi
    if [ -n "$window" ]; then break; fi
    sleep 0.25
  done
  if [ -z "$window" ]; then echo "The app's window didn't open" >&2; exit 1; fi
  sleep 3 # the example scan, and the window's animations
  screencapture -x -o -l"$window" "$work/app-$theme.png"
  kill "$pid"
  while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
  pid=
}
capture dark -AppleInterfaceStyle Dark
capture light -NSRequiresAquaSystemAppearance YES

mkdir -p docs/images
for theme in light dark; do
  python3 - "$work" "$theme" <<'PY'
import sys
work, theme = sys.argv[1:]
page = open("scripts/readme-hero/hero.html").read()
page = page.replace("{{theme}}", theme).replace("{{report}}", open(f"{work}/report.txt").read().rstrip())
open(f"{work}/hero-{theme}.html", "w").write(page)
PY
  "$chrome" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=2 --window-size=1280,760 \
    --default-background-color=00000000 --user-data-dir="$work/chrome" \
    --screenshot="$work/hero-$theme.webp" "file://$work/hero-$theme.html" 2>/dev/null
  cp "$work/hero-$theme.webp" "docs/images/readme-hero-$theme.webp"
done
ls -l docs/images
