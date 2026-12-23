#!/bin/bash
# Opens the apps with made-up people, to look around in. They are test apps
# with a database of their own, which is thrown away: see Scripts/test-apps.sh.
# Usage: Scripts/try-demo.sh [Mac] [iPhone] [iPad]   (all three without a name)
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/test-apps.sh
[ $# -gt 0 ] || set -- Mac iPhone iPad

build=
for device in "$@"; do
  case $device in
    Mac) build="$build Mac" ;;
    iPhone | iPad) [[ $build = *iPhone* ]] || build="$build iPhone" ;;
    *) echo "Unknown device: $device. Use Mac, iPhone or iPad."; exit 1 ;;
  esac
done
build_test_apps "$build"

for device in "$@"; do
  if [ "$device" = Mac ]; then
    pkill -f "$PWD/$mac/Contents/MacOS/People" || true
    # macOS takes an argument without a value for a file to open.
    open -n "$PWD/$mac" --args -demo YES
  else
    target=$(start_simulator "$device")
    xcrun simctl install "$target" "$mobile"
    xcrun simctl launch --terminate-running-process "$target" $id -demo YES > /dev/null
    open -a Simulator
  fi
done
echo "Open with made-up people: $*"
