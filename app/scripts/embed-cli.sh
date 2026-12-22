#!/bin/bash
# Xcode build phase: compiles the Go CLI (cmd/mobclean) as a universal binary
# (arm64 + x86_64) into mobclean.app/Contents/Helpers/mobclean, stamped with the app's
# version, and signs it like the app (hardened runtime, timestamp outside Debug).
#
# The Homebrew cask links this binary onto PATH, and the app runs it, so the command in
# Terminal and the app are always the same version.
set -euo pipefail

repo="$(cd "$SRCROOT/.." && pwd)"
dest="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
work="$DERIVED_FILE_DIR/mobclean-cli"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$dest" "$work" "$resources"

# The licenses of the Go modules inside the CLI go with it.
# The command's libraries, then the ones of Google that the app has too.
{
  cat "$repo/THIRD_PARTY_LICENSES.md"
  printf '\n## Google Analytics and Crashlytics\n\n```text\n'
  cat "$repo/app/MobcleanUsage/THIRD_PARTY_LICENSES.txt"
  printf '\n```\n'
} > "$resources/THIRD_PARTY_LICENSES.md"

# An app started from Xcode gets a short PATH; look where Go usually is.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
if ! command -v go > /dev/null; then
  echo "error: Go is needed to build the mobclean CLI into the app (brew install go)" >&2
  exit 1
fi

# Skip the two go builds when nothing they depend on changed since the last build. The phase
# runs on every build (it can't list Go's inputs for Xcode), so this check is what keeps
# incremental builds fast.
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
# The app looks for this identifier in the signature of who uses its socket (docs/agent-socket.md).
identifier="io.github.pierrevieira.mobclean.cli"
stamp="$( (cd "$repo" && find . -path ./app -prune -o -path ./spikes -prune -o \( -name '*.go' -o -name go.mod -o -name go.sum -o -path './internal/legal/texts/*.md' \) -print \
  | LC_ALL=C sort | xargs shasum; echo "$MARKETING_VERSION $identity $identifier $CONFIGURATION") | shasum | cut -d' ' -f1)"
if [ -x "$dest/mobclean" ] && [ "$(cat "$work/stamp" 2>/dev/null)" = "$stamp" ]; then
  echo "mobclean CLI unchanged, kept"
  exit 0
fi

export CGO_ENABLED=0 GOOS=darwin GOFLAGS=-trimpath
ldflags="-s -w -X main.version=${MARKETING_VERSION}"
for arch in arm64 amd64; do
  (cd "$repo" && GOARCH="$arch" go build -ldflags "$ldflags" -o "$work/mobclean-$arch" ./cmd/mobclean)
done
lipo -create -output "$dest/mobclean" "$work/mobclean-arm64" "$work/mobclean-amd64"

# Xcode signs the app after this phase, but not executables a script puts in Helpers.
flags=(--force --options runtime --identifier "$identifier" --sign "$identity")
if [ "$identity" != "-" ] && [ "${CONFIGURATION}" != "Debug" ]; then flags+=(--timestamp); fi
codesign "${flags[@]}" "$dest/mobclean"
echo "$stamp" > "$work/stamp"
echo "embedded $("$dest/mobclean" version) ($(lipo -archs "$dest/mobclean"))"
