#!/bin/sh
# Fails when the line coverage of MobcleanKit (everything that is not a view: the
# CLI client, decoding, formatting and view models) is under the minimum.
# Usage: scripts/coverage-gate.sh RESULT.xcresult [MIN_PERCENT]
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
xcrun xccov view --report --json "$1" | python3 -I "$here/coverage_gate.py" "${2:-80}"
