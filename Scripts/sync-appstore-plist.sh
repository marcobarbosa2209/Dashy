#!/bin/bash
# Builds Dashy/Info-AppStore.plist from Dashy/Info.plist with the "voip" background mode removed.
# Run this after every `xcodegen generate` (xcodegen rewrites Info.plist, not the AppStore copy).
set -euo pipefail
cd "$(dirname "$0")/.."
cp Dashy/Info.plist Dashy/Info-AppStore.plist
i=0
while /usr/libexec/PlistBuddy -c "Print :UIBackgroundModes:$i" Dashy/Info-AppStore.plist >/dev/null 2>&1; do
  if [ "$(/usr/libexec/PlistBuddy -c "Print :UIBackgroundModes:$i" Dashy/Info-AppStore.plist)" = "voip" ]; then
    /usr/libexec/PlistBuddy -c "Delete :UIBackgroundModes:$i" Dashy/Info-AppStore.plist
  else
    i=$((i+1))
  fi
done
echo "Info-AppStore.plist background modes:"
/usr/libexec/PlistBuddy -c "Print :UIBackgroundModes" Dashy/Info-AppStore.plist
