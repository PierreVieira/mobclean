#!/bin/sh
# Keeps the String Catalogs in step with the code, from the .stringsdata files a build
# leaves in DERIVED_DATA (SWIFT_EMIT_LOC_STRINGS is on in project.yml).
#   scripts/strings.sh sync  build/dd   adds new strings to the catalogs (then translate them)
#   scripts/strings.sh check build/dd   fails when the code has strings the catalogs lack,
#                                       or a string lacks Portuguese or Spanish
set -eu
mode="$1"
dd="$2"
here="$(cd "$(dirname "$0")/.." && pwd)"
app_data=$(find "$dd" -name '*.stringsdata' -path '*Mobclean.build/*/Mobclean.build/*')
kit_data=$(find "$dd" -name '*.stringsdata' -path '*MobcleanKit.build/*')
if [ "$mode" = sync ]; then
  xcrun xcstringstool sync "$here/Mobclean/Localizable.xcstrings" --stringsdata $app_data
  xcrun xcstringstool sync "$here/MobcleanKit/Localizable.xcstrings" --stringsdata $kit_data
  exit 0
fi
tmp="$(mktemp -d)"
cp "$here/Mobclean/Localizable.xcstrings" "$tmp/app.xcstrings"
cp "$here/MobcleanKit/Localizable.xcstrings" "$tmp/kit.xcstrings"
xcrun xcstringstool sync "$tmp/app.xcstrings" --stringsdata $app_data
xcrun xcstringstool sync "$tmp/kit.xcstrings" --stringsdata $kit_data
python3 -I "$here/scripts/check_translations.py" "$tmp/app.xcstrings" "$tmp/kit.xcstrings"
