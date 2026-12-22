#!/bin/bash
# Builds the Mac app and the iPhone app as "People Test", and opens both so that
# you can sync them with each other. They have their own bundle ID, and so their
# own database and keys: the People app you use isn't touched. They sync through
# a folder in /Users/Shared/PeopleSyncTest instead of iCloud, so no developer account is
# needed.
# Usage: Scripts/try-sync.sh [--fresh]
#   --fresh  deletes what the test apps have, and starts with nothing
set -euo pipefail
cd "$(dirname "$0")/.."
id=dev.people.synctest
store=/Users/Shared/PeopleSyncTest/$id
mac=build/Build/Products/Debug/People.app
iphone=build/Build/Products/Debug-iphonesimulator/People.app

# Signed for this Mac only. Without a signature the simulator has no Keychain.
Scripts/build.sh "Mac iPhone" Debug CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PEOPLE_BUNDLE_ID=$id PEOPLE_CLOUD=NO INFOPLIST_KEY_CFBundleDisplayName="People Test"

# A People app that wasn't built here must not be opened or changed below.
for app in "$mac/Contents/Info.plist" "$iphone/Info.plist"; do
  [ "$(plutil -extract CFBundleIdentifier raw "$app")" = $id ] || { echo "$app isn't the test app."; exit 1; }
done

phone=$(xcrun simctl list devices available | grep -E 'iPhone 1[67]' | head -1 | grep -oE '[0-9A-F-]{36}' || true)
[ -n "$phone" ] || { echo "Xcode has no iPhone simulator. Add one under Xcode › Settings › Components."; exit 1; }
xcrun simctl bootstatus "$phone" -b > /dev/null

pkill -f "$PWD/$mac/Contents/MacOS/People" || true
if [ "${1:-}" = --fresh ]; then
  xcrun simctl uninstall "$phone" $id
  rm -rf "${HOME:?}/Library/Application Support/$id" "$store"
fi
xcrun simctl install "$phone" "$iphone"
xcrun simctl launch --terminate-running-process "$phone" $id > /dev/null
open -a Simulator
open -n "$PWD/$mac"
echo "Both are open. Turn sync on in the Mac app under Sync, then choose Add a device there."
echo "The simulator has no camera, so type the code on the iPhone."
