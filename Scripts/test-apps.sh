#!/bin/bash
# For the scripts beside it, which run this with `source`: builds the apps as
# "People Test" and finds a simulator. The test apps have their own bundle ID,
# and so their own database and keys: the People app you use isn't touched.
id=dev.people.synctest
# What they sync through in place of iCloud.
store=/Users/Shared/PeopleSyncTest/$id
mac=build/Build/Products/Debug/People.app
mobile=build/Build/Products/Debug-iphonesimulator/People.app

# Usage: build_test_apps "Mac iPhone". The iPhone app is the iPad's too.
build_test_apps() {
  local platform plist
  # Signed for this Mac only. Without a signature the simulator has no Keychain.
  Scripts/build.sh "$1" Debug CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PEOPLE_BUNDLE_ID=$id PEOPLE_CLOUD=NO PEOPLE_SYNC_FOLDER="$store" INFOPLIST_KEY_CFBundleDisplayName="People Test"
  # A People app that wasn't built here must not be opened or changed.
  for platform in $1; do
    [ "$platform" = Mac ] && plist=$mac/Contents/Info.plist || plist=$mobile/Info.plist
    [ "$(plutil -extract CFBundleIdentifier raw "$plist")" = $id ] || { echo "$plist isn't the test app's."; exit 1; }
  done
}

# Prints the ID of an iPhone or iPad simulator, or nothing. The project's own,
# "People iPhone" or "People iPad", comes before the ones Xcode made.
simulator() {
  local models='iPhone 1[67]' devices
  [ "$1" != iPad ] || models='iPad (Pro|Air) 1[13]'
  devices=$(xcrun simctl list devices available)
  { grep -E "^ *People $1 \(" <<< "$devices" || grep -E "$models" <<< "$devices"; } | head -1 | grep -oE '[0-9A-F-]{36}' || true
}

# Starts one, and prints its ID.
start_simulator() {
  local device
  device=$(simulator "$1")
  [ -n "$device" ] || { echo "Xcode has no $1 simulator. Add one under Xcode › Settings › Components." >&2; return 1; }
  xcrun simctl bootstatus "$device" -b > /dev/null
  echo "$device"
}

# Shows the simulators' windows. From Xcode 27.3, DeviceHub does that instead of Simulator.
show_simulators() {
  open -a Simulator 2> /dev/null || open -a DeviceHub 2> /dev/null || echo "Open the simulator from Xcode to see it."
}
