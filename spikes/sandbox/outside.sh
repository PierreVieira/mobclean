#!/bin/bash
# The measurements taken outside the sandbox, to compare with: Spotlight's count, the embedded
# helper launched from Terminal, and the CLI's own scan.
cd "$(dirname "$0")"
echo "mdfind whole Mac, outside the sandbox: $(mdfind "kMDItemFSName == 'gradle-wrapper.properties'" | wc -l | tr -d ' ') results"
build/SandboxSpike.app/Contents/Helpers/mobclean version > /dev/null 2>&1
echo "embedded helper launched from Terminal: exit $?"
