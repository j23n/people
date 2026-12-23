#!/bin/bash
# Opens each screen of the app with made-up people and takes a picture of it.
# Usage: Scripts/screenshots.sh <Mac|iPhone> <path to People.app> <folder>
set -euo pipefail
platform=$1 app=$2 out=$3
mkdir -p "$out"

screens=(
  "today|-tab today"
  "event|-tab today -event coffee"
  "event-repeating|-tab today -event choir-23"
  "people|-tab people"
  "person|-tab people -person owen-10"
  "everything|-tab people -person owen-10 -history YES"
  "search|-tab people -query harbour"
  "log|-tab log"
  "log-interaction|-tab log -adding YES"
  "review|-tab review"
  "accounts|-tab accounts"
  "accounts-mailbox|-tab accounts -mailbox YES"
  "accounts-add|-tab accounts -adding YES"
  "accounts-signal|-tab accounts -signal details"
  "accounts-signal-link|-tab accounts -signal link"
  "accounts-signal-history|-tab accounts -signal history"
  "accounts-signal-install|-tab accounts -signal install"
  "accounts-linkedin|-tab accounts -linkedin details"
  "accounts-linkedin-connect|-tab accounts -linkedin connect"
  "sync|-tab sync"
  "sync-questions|-tab sync -sync questions"
  "sync-code|-tab sync -sync code"
  "sync-keep|-tab sync -sync keep"
  "sync-number|-tab sync -sync number"
  "sync-different|-tab sync -sync different"
  "settings|-tab settings"
  "settings-not-in-contacts|-tab settings -missing YES"
  "today-dark|-tab today"
  "person-dark|-tab people -person owen-10"
  "log-dark|-tab log"
)

if [ "$platform" = iPhone ]; then
  phone=$(xcrun simctl list devices available | grep -E 'iPhone 1[67]' | head -1 | grep -oE '[0-9A-F-]{36}')
  xcrun simctl bootstatus "$phone" -b > /dev/null
  xcrun simctl status_bar "$phone" override --time 10:06 --batteryLevel 100 --batteryState charged
  xcrun simctl install "$phone" "$app"
  id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
  for screen in "${screens[@]}"; do
    case ${screen%%|*} in review | accounts*) continue ;; esac
    case ${screen%%|*} in *-dark) xcrun simctl ui "$phone" appearance dark ;; esac
    # shellcheck disable=SC2086 # the arguments are meant to be split
    xcrun simctl launch --terminate-running-process "$phone" "$id" -demo ${screen#*|} > /dev/null
    sleep 5
    xcrun simctl io "$phone" screenshot "$out/iphone-${screen%%|*}.png"
  done
else
  for screen in "${screens[@]}"; do
    style=()
    case ${screen%%|*} in *-dark) style=(-AppleInterfaceStyle Dark) ;; esac
    # `open` starts the app like the Finder does, with its window in front.
    # macOS reads arguments in pairs and takes one that's left over for a file
    # to open. The app then starts without its window, so -demo needs a value.
    # shellcheck disable=SC2086
    open -n "$app" --args -demo YES -NSTreatUnknownArgumentsAsOpen NO -ApplePersistenceIgnoreState YES ${screen#*|} ${style[@]+"${style[@]}"}
    sleep 5
    screencapture -x "$out/mac-${screen%%|*}.png"
    kill "$(pgrep -nx People)" || true
    sleep 1
  done
fi
