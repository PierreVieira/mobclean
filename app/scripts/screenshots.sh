#!/bin/bash
# Takes the release screenshots (MobcleanUITests/ScreenshotTests) in every language and saves
# them as app/build/screenshots/<language>-<n>-<screen>.png.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/screenshots
rm -rf "$out" build/screenshots.xcresult build/attachments
xcodegen generate --quiet
# TEST_RUNNER_ variables reach the UI test runner without the prefix.
TEST_RUNNER_MOBCLEAN_SCREENSHOTS=1 xcodebuild test -project Mobclean.xcodeproj -scheme MobcleanE2E \
  -only-testing:MobcleanUITests/ScreenshotTests -destination 'platform=macOS' \
  -derivedDataPath build/dd -resultBundlePath build/screenshots.xcresult -quiet
xcrun xcresulttool export attachments --path build/screenshots.xcresult --output-path build/attachments
mkdir -p "$out"
python3 - build/attachments "$out" <<'PY'
import json, os, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
for test in json.load(open(os.path.join(src, "manifest.json"))):
    for a in test.get("attachments", []):
        name = a["suggestedHumanReadableName"]
        # xcresulttool adds "_<n>_<uuid>" to the name the test gave.
        base = name.split("_")[0]
        shutil.copy(os.path.join(src, a["exportedFileName"]), os.path.join(dst, base + ".png"))
        print(os.path.join(dst, base + ".png"))
PY
