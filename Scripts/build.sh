#!/bin/bash
# Generates the Xcode project, builds both apps without signing, and keeps the
# full output in logs/. Usage: Scripts/build.sh [Mac|iPhone] [Debug|Release] [SETTING=value …]
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs

if ! command -v xcodegen > /dev/null; then
  echo "XcodeGen is missing. Install it with: brew install xcodegen"
  exit 1
fi

configuration=${2:-Debug}
# With settings of your own, say how to sign as well.
settings=("${@:3}")
[ $# -gt 2 ] || settings=(CODE_SIGNING_ALLOWED=NO)
failed=0

{ sw_vers; xcodebuild -version; xcodegen --version; git rev-parse HEAD; } > logs/versions.log 2>&1
xcodegen --spec App/project.yml 2>&1 | tee logs/xcodegen.log || exit 1

for platform in ${1:-Mac iPhone}; do
  case $platform in
    Mac) destination='generic/platform=macOS' ;;
    iPhone) destination='generic/platform=iOS Simulator' ;;
    *) echo "Unknown platform: $platform"; exit 1 ;;
  esac
  log=logs/build-$platform.log
  echo "Building the $platform app ($configuration). The full output goes to $log."
  if xcodebuild build -project App/People.xcodeproj -scheme People -configuration "$configuration" -destination "$destination" \
    -derivedDataPath build ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" "${settings[@]}" > "$log" 2>&1; then
    echo "  It built."
  else
    failed=1
    echo "  It failed with:"
    grep -E '(error|fatal error): ' "$log" | sort -u | head -40 | sed 's/^/    /'
  fi
done
exit $failed
