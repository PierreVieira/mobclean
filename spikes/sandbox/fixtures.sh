#!/bin/bash
# Creates throwaway things for the spike to find and delete, outside the sandbox.
# Every path has "mobclean-spike" or "MobcleanSpike" in it; clean.sh removes them all.
set -euo pipefail
R="$HOME/StudioProjects/mobclean-spike-fixture"
rm -rf "$R" "$R-wt"
mkdir -p "$R" && cd "$R"
git init -q -b main && echo spike > README && git add README && git -c user.name=spike -c user.email=spike@example.com commit -qm init
git remote add https-origin https://github.com/PierreVieira/mobclean.git
git remote add ssh-origin git@github.com:PierreVieira/mobclean.git
git worktree add -q "$R-wt" -b spike-task
mkdir -p "$R/to-trash" "$R/child-delete/a" && echo x > "$R/child-delete/a/f"
printf '/.spike-sim-udid\n/to-trash\n/child-delete\n' > .git/info/exclude
mkdir -p "$HOME/Library/Developer/mobclean-spike/a" "$HOME/.gradle/mobclean-spike/a" "$HOME/.android/avd/MobcleanSpike.avd"
echo x | tee "$HOME/Library/Developer/mobclean-spike/a/f" "$HOME/.gradle/mobclean-spike/a/f" > /dev/null
printf 'avd.ini.encoding=UTF-8\npath=%s/.android/avd/MobcleanSpike.avd\n' "$HOME" > "$HOME/.android/avd/MobcleanSpike.ini"
xcrun simctl list devices | grep -q 'mobclean-spike' || true
xcrun simctl create mobclean-spike com.apple.CoreSimulator.SimDeviceType.iPhone-17 > "$R/.spike-sim-udid"
echo "fixtures ready; simulator $(cat "$R/.spike-sim-udid")"
