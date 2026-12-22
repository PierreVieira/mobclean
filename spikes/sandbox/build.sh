#!/bin/bash
# Builds build/SandboxSpike.app: the Swift app plus the mobclean CLI as an embedded helper,
# both signed with the entitlements a Mac App Store build would have.
# SIGN_ID defaults to ad-hoc ("-"); the App Sandbox is enforced the same way.
set -euo pipefail
cd "$(dirname "$0")"
SIGN_ID="${SIGN_ID:--}"
APP=build/SandboxSpike.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -target "$(uname -m)-apple-macos14" Sources/main.swift -o "$APP/Contents/MacOS/SandboxSpike"
( cd ../.. && CGO_ENABLED=0 go build -o "spikes/sandbox/$APP/Contents/Helpers/mobclean" ./cmd/mobclean )
# Inside-out: the helper first, with only app-sandbox + inherit.
# gh is copied in to see whether a bundled gh could work; it is not part of the plan.
[ -x /opt/homebrew/bin/gh ] && cp "$(readlink -f /opt/homebrew/bin/gh)" "$APP/Contents/Helpers/gh"
for h in "$APP"/Contents/Helpers/*; do
  codesign --force --options runtime --sign "$SIGN_ID" --entitlements Helper.entitlements "$h"
done
codesign --force --options runtime --sign "$SIGN_ID" --entitlements App.entitlements "$APP"
codesign --verify --deep --strict "$APP"
echo "built $APP"
