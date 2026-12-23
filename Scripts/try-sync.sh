#!/bin/bash
# Builds the Mac app and the iPhone app as "People Test", and opens both so that
# you can sync them with each other. They sync through a folder in
# /Users/Shared/PeopleSyncTest instead of iCloud, so no developer account is
# needed. Scripts/test-apps.sh says what keeps them apart from your own app.
# Usage: Scripts/try-sync.sh [--fresh] [--ipad]
#   --fresh  deletes what the test apps have, and starts with nothing
#   --ipad   opens the iPad instead of the iPhone, which can sync with both
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/test-apps.sh
store=/Users/Shared/PeopleSyncTest/$id
fresh=no device=iPhone
for option in "$@"; do
  case $option in
    --fresh) fresh=yes ;;
    --ipad) device=iPad ;;
    *) echo "Unknown option: $option"; exit 1 ;;
  esac
done

build_test_apps "Mac iPhone"
target=$(start_simulator "$device")

pkill -f "$PWD/$mac/Contents/MacOS/People" || true
if [ $fresh = yes ]; then
  # Both, because one with the old keys can't use the new store.
  for other in "$(simulator iPhone)" "$(simulator iPad)"; do
    [ -z "$other" ] || xcrun simctl uninstall "$other" $id 2> /dev/null || true
  done
  rm -rf "${HOME:?}/Library/Application Support/$id" "$store"
fi
xcrun simctl install "$target" "$mobile"
xcrun simctl launch --terminate-running-process "$target" $id > /dev/null
open -a Simulator
open -n "$PWD/$mac"
echo "Both are open. Turn sync on in the Mac app under Sync, then choose Add a device there."
echo "The simulator has no camera, so type the code on the $device."
