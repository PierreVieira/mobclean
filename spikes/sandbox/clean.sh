#!/bin/bash
# Removes whatever fixtures.sh made that the spike left behind.
R="$HOME/StudioProjects/mobclean-spike-fixture"
[ -f "$R/.spike-sim-udid" ] && xcrun simctl delete "$(cat "$R/.spike-sim-udid")" 2>/dev/null
rm -rf "$R" "$R-wt" "$HOME/Library/Developer/mobclean-spike" "$HOME/.gradle/mobclean-spike" \
  "$HOME/.android/avd/MobcleanSpike.avd" "$HOME/.android/avd/MobcleanSpike.ini" "$HOME/.Trash/to-trash"*
echo cleaned
