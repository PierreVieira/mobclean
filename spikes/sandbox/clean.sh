#!/bin/bash
# Removes whatever fixtures.sh made that the spike left behind, every mobclean-spike simulator included.
R="$HOME/StudioProjects/mobclean-spike-fixture"
xcrun simctl list devices | sed -n 's/^ *mobclean-spike (\([0-9A-F-]*\)).*/\1/p' | while read -r udid; do
  xcrun simctl delete "$udid"
done
rm -rf "$R" "$R-wt" "$HOME/Library/Developer/mobclean-spike" "$HOME/.gradle/mobclean-spike" \
  "$HOME/.android/avd/MobcleanSpike.avd" "$HOME/.android/avd/MobcleanSpike.ini" "$HOME/.Trash/to-trash"*
echo cleaned
