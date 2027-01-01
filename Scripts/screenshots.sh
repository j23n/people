#!/bin/bash
# Opens each screen of the app with made-up people and takes a picture of it.
# Usage: Scripts/screenshots.sh <Mac|iPhone|iPad> <path to People.app> <folder>
set -euo pipefail
platform=$1 app=$2 out=$3
mkdir -p "$out"

screens=(
  "today|-tab today"
  "today-free|-tab today -free YES"
  "today-busy|-tab today -busy YES"
  "today-busy-done|-tab today -busy YES -settled all"
  "today-birthday|-tab today -pick jonas-10"
  "today-pick-day|-tab today -pick jonas-10 -putOff jonas-10"
  "today-death-day|-tab today -remember YES -pick ida-30"
  "today-some-done|-tab today -settled some"
  "today-all-done|-tab today -settled all"
  "after-call|-tab today -write call"
  "after-call-page|-tab people -person elise-9000 -page YES -called YES"
  "write|-tab notes -write note"
  "write-new|-tab notes -write empty"
  "after-meeting|-tab today -write meeting"
  "event|-tab today -event coffee"
  "event-repeating|-tab today -event choir-23"
  "people|-tab people"
  "people-end|-tab people -end YES"
  "people-circles|-tab people -circles YES"
  "people-select|-tab people -select YES"
  "people-select-search|-tab people -select YES -query hiking"
  "placing|-tab people -placing YES"
  "person|-tab people -person owen-10"
  "person-died|-tab people -remember YES -person ida-30 -page YES"
  "person-end|-tab people -person owen-10 -page YES -end YES"
  "person-page|-tab people -person owen-10 -page YES"
  "person-remind|-tab people -person owen-10 -page YES -remind YES"
  "person-circle|-tab people -person owen-10 -circle YES"
  "person-photo|-tab people -person owen-10 -page YES -photo frame"
  "person-photo-chosen|-tab people -person owen-10 -page YES -photo chosen"
  "person-unlinked|-tab people -person owen-10 -unlink YES"
  "person-changed|-tab people -person owen-10 -change YES"
  "person-linked|-tab people -person tobias-3000 -page YES -answer YES"
  "history|-tab people -person owen-10 -history YES"
  "search|-tab people -query harbor"
  "notes|-tab notes"
  "everything|-tab notes -everything YES"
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
  "sync-conflicts|-tab sync -sync conflicts"
  "sync-off|-picture off"
  "sync-questions|-picture questions"
  "sync-turn-on|-picture turn-on"
  "sync-recovery-code|-picture recovery-code"
  "sync-add-device|-picture add-device"
  "sync-join|-picture join"
  "sync-join-keep|-picture join-keep"
  "sync-join-number|-picture join-number"
  "sync-turn-off|-picture turn-off"
  "sync-turned-off|-picture turned-off"
  "sync-recover|-picture recover-removing"
  "sync-offer|-picture offer"
  "sync-offer-full|-picture full-offer"
  "sync-places|-picture service-places"
  "sync-folder|-picture folder-on"
  "sync-broken|-picture broken-sync"
  "sync-no-cloud|-picture no-cloud"
  "welcome|-picture welcome"
  "welcome-found|-picture welcome-found"
  "settings|-tab settings"
  "settings-end|-tab settings -end YES"
  "settings-not-in-contacts|-tab settings -missing YES"
  "settings-acknowledgments|-tab settings -acknowledgments YES"
  "settings-pellicola|-tab settings -pellicola YES -portraits YES -end YES"
  "person-pellicola|-tab people -person owen-10 -page YES -pellicola YES -end YES"
  "person-portrait|-tab people -person owen-10 -page YES -pellicola YES -portraits YES"
  "today-dark|-tab today"
  "person-dark|-tab people -person owen-10"
  "people-dark|-tab people"
  "notes-dark|-tab notes"
  "sync-dark|-tab sync"
)
# What differs on the iPad.
[ "$platform" != iPad ] || screens=(
  "today|-tab today"
  "today-busy|-tab today -busy YES"
  "after-call|-tab today -write call"
  "after-call-page|-tab today -person elise-9000 -called YES"
  "event|-tab today -event coffee"
  "people|-tab people"
  "people-circles|-tab people -circles YES"
  "people-select|-tab people -select YES"
  "placing|-tab people -placing YES"
  "person|-tab people -person owen-10"
  "person-circle|-tab people -person owen-10 -circle YES"
  "person-page|-tab today -person owen-10"
  "person-photo|-tab today -person owen-10 -photo frame"
  "person-remind|-tab people -person owen-10 -page YES -remind YES"
  "write|-tab notes -write note"
  "to-review|-tab people -review YES"
  "history|-tab people -person owen-10 -history YES"
  "notes|-tab notes"
  "everything|-tab notes -everything YES"
  "sync|-tab sync"
  "sync-conflicts|-tab sync -sync conflicts"
  "sync-join|-picture join"
  "welcome|-picture welcome"
  "settings|-tab settings"
  "today-dark|-tab today"
)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Waits until the app says that the made-up people are there, and then until
# they are drawn. It pairs two devices for them, which can take a while.
wait_for_app() {
  for _ in $(seq 60); do
    [ -e "$work/ready" ] && break
    sleep 0.5
  done
  [ -e "$work/ready" ] || echo "$1 may not show everything yet."
  sleep 2
}

if [ "$platform" != Mac ]; then
  [ "$platform" = iPad ] && prefix=ipad || prefix=iphone
  # shellcheck source=Scripts/test-apps.sh
  source "$(dirname "$0")/test-apps.sh"
  phone=$(start_simulator "$platform")
  xcrun simctl status_bar "$phone" override --time 10:06 --batteryLevel 100 --batteryState charged
  xcrun simctl install "$phone" "$app"
  id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
  for screen in "${screens[@]}"; do
    case ${screen%%|*} in review | accounts* | after-call-page) [ "$prefix ${screen%%|*}" = "ipad after-call-page" ] || continue ;; esac
    case ${screen%%|*} in *-dark) xcrun simctl ui "$phone" appearance dark ;; esac
    rm -f "$work/ready"
    # shellcheck disable=SC2086 # the arguments are meant to be split
    xcrun simctl launch --terminate-running-process "$phone" "$id" -demo YES -ready "$work/ready" ${screen#*|} > /dev/null
    wait_for_app "${screen%%|*}"
    xcrun simctl io "$phone" screenshot "$out/$prefix-${screen%%|*}.png"
  done
  xcrun simctl ui "$phone" appearance light
else
  # Prints the number of an app's largest window, for screencapture. With
  # "settings" after the app's, it's the second largest: Settings is smaller than
  # the main window, and larger than a sheet.
  cat > "$work/window.swift" << 'SWIFT'
import CoreGraphics
let app = Int(CommandLine.arguments[1])
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
func size(_ window: [String: Any]) -> Double {
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
}
let own = all.filter { $0[kCGWindowOwnerPID as String] as? Int == app && $0[kCGWindowLayer as String] as? Int == 0 }
let sorted = own.sorted { size($0) > size($1) }
let index = CommandLine.arguments.last == "settings" ? 1 : 0
if sorted.count > index, let number = sorted[index][kCGWindowNumber as String] as? Int { print(number) }
SWIFT
  swiftc -o "$work/window" "$work/window.swift"
  failed=0
  for screen in "${screens[@]}"; do
    name=${screen%%|*} dark=NO which=main
    case $name in *-dark) dark=YES ;; esac
    case $screen in *"-tab accounts"* | *"-tab sync"* | *"-tab settings"*) which=settings ;; esac
    rm -f "$work/ready"
    # `open` starts the app like the Finder does, with its window in front.
    # macOS reads arguments in pairs and takes one that's left over for a file
    # to open. The app then starts without its window, so -demo needs a value.
    # shellcheck disable=SC2086
    open -n "$app" --args -demo YES -ApplePersistenceIgnoreState YES -ready "$work/ready" -dark $dark ${screen#*|}
    wait_for_app "$name"
    # This one alone, because the person's own may be open too.
    process=$(pgrep -nf "MacOS/People .*-ready $work/ready" || true)
    window=$([ -z "$process" ] || "$work/window" "$process" $which)
    # Only the app's window and its sheets, never what else is on the screen.
    if [ -n "$window" ]; then screencapture -x -o -l "$window" "$out/mac-$name.png"; else
      echo "$name has no window."
      failed=1
    fi
    [ -z "$process" ] || kill "$process" || true
    sleep 1
  done
  exit $failed
fi
