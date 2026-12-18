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
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
find "$dd" -name '*.stringsdata' -path '*Mobclean.build/*/Mobclean.build/*' > "$tmp/app.list"
find "$dd" -name '*.stringsdata' -path '*MobcleanKit.build/*' > "$tmp/kit.list"
if [ ! -s "$tmp/app.list" ] || [ ! -s "$tmp/kit.list" ]; then
  echo "strings: no .stringsdata in $dd; build first" >&2
  exit 1
fi
# sync <catalog> <list of .stringsdata files>; paths may hold spaces.
sync() {
  catalog="$1"
  list="$2"
  set --
  while IFS= read -r f; do set -- "$@" "$f"; done < "$list"
  xcrun xcstringstool sync "$catalog" --stringsdata "$@"
}
if [ "$mode" = sync ]; then
  sync "$here/Mobclean/Localizable.xcstrings" "$tmp/app.list"
  sync "$here/MobcleanKit/Localizable.xcstrings" "$tmp/kit.list"
  exit 0
fi
# The copies keep the name Localizable.xcstrings: the sync takes the table from it.
mkdir "$tmp/app" "$tmp/kit"
cp "$here/Mobclean/Localizable.xcstrings" "$tmp/app/Localizable.xcstrings"
cp "$here/MobcleanKit/Localizable.xcstrings" "$tmp/kit/Localizable.xcstrings"
sync "$tmp/app/Localizable.xcstrings" "$tmp/app.list"
sync "$tmp/kit/Localizable.xcstrings" "$tmp/kit.list"
# The catalogs as committed are checked; the synced copies only say which strings the
# code has that they lack, and which they have that the code no longer uses. (A sync
# can drop a new entry that has no translation yet, so the copy alone isn't enough.)
python3 -I "$here/scripts/check_translations.py" \
  --synced "$here/Mobclean/Localizable.xcstrings" "$tmp/app/Localizable.xcstrings" \
  --synced "$here/MobcleanKit/Localizable.xcstrings" "$tmp/kit/Localizable.xcstrings"
