#!/bin/bash
# Installs signal-cli with call-events.patch, which the released one lacks, next
# to one from Homebrew. The app prefers it. Run it again to update: it takes the
# version that Homebrew has, and leaves the installed one alone if that fails.
#
# The source has to match Homebrew's checksum. The release has to be signed with
# the key in asamk.asc, FA10826A74907F9EC6BBB7FC2BA2CD21B5B09570. The author has
# signed signal-cli's versions with it since at least 2018.
#
# This compiles only signal-cli itself. Everything it needs comes from the
# release, so there is no need for Gradle, Rust or GraalVM.
set -euo pipefail

target="$HOME/.local/opt/people-signal-cli"
formula=https://raw.githubusercontent.com/Homebrew/homebrew-core/HEAD/Formula/s/signal-cli.rb
releases=https://github.com/AsamK/signal-cli

fail() { echo "$1" >&2; exit 1; }

# In a function, so that it's read completely before it replaces itself.
main() {
  local here new source java version checksum
  here=$(cd "$(dirname "$0")" && pwd)
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT  # So work can't be local.

  if [ "$(uname)" = Darwin ]; then
    command -v brew > /dev/null || fail "Homebrew is missing. See https://brew.sh"
    brew list --versions openjdk@25 > /dev/null || brew install openjdk@25
    java="$(brew --prefix openjdk@25)/libexec/openjdk.jdk/Contents/Home"
    # Checks signatures, and nothing else.
    brew list --versions sequoia-sqv > /dev/null || brew install sequoia-sqv
  else
    java=${JAVA_HOME:?Set it to Java 25 or later}
  fi

  curl -fsSL "$formula" -o "$work/formula"
  version=$(sed -nE 's|^  url ".*/tags/v([0-9.]+)\.tar\.gz"$|\1|p' "$work/formula" | head -1)
  checksum=$(sed -nE 's|^  sha256 "([0-9a-f]{64})"$|\1|p' "$work/formula" | head -1)
  [ -n "$version" ] && [ -n "$checksum" ] || fail "Couldn't tell which version Homebrew has."

  echo "Downloading signal-cli $version, about 130 MB"
  curl -fsSL "$releases/archive/refs/tags/v$version.tar.gz" -o "$work/source.tar.gz"
  echo "$checksum  $work/source.tar.gz" | shasum -a 256 -c - > /dev/null || fail "The source isn't the one Homebrew checked."
  curl -fL --progress-bar "$releases/releases/download/v$version/signal-cli-$version.tar.gz" -o "$work/release.tar.gz"
  # The signature is added by hand, some time after the release.
  curl -fsSL "$releases/releases/download/v$version/signal-cli-$version.tar.gz.asc" -o "$work/release.asc" \
    || fail "Couldn't get the signature for signal-cli $version. It may not be signed yet, so try again later. What was installed stays as it is."
  sqv --keyring "$here/asamk.asc" "$work/release.asc" "$work/release.tar.gz" > /dev/null \
    || fail "The signature of signal-cli $version is wrong, so it may not be the real one. What was installed stays as it is."
  source="$work/source"
  mkdir "$source" "$work/release"
  tar -xzf "$work/source.tar.gz" -C "$source" --strip-components 1
  tar -xzf "$work/release.tar.gz" -C "$work/release" --strip-components 1

  echo "Building it"
  patch -p1 -s --batch --forward -d "$source" < "$here/call-events.patch" || fail "The change doesn't fit signal-cli $version. What was installed stays as it is."
  compile "$java" "$work/release/lib" "$source/lib/src/main/java" "$work/library" "libsignal-cli-$version.jar"
  compile "$java" "$work/release/lib" "$source/src/main/java" "$work/program" "signal-cli-$version.jar"

  new="$target.new"
  rm -rf "$new"
  mkdir -p "$new/bin"
  mv "$work/release/lib" "$new/lib"
  cp "$here/call-events.patch" "$here/asamk.asc" "$new/"
  cp "$0" "$new/install.sh"
  cat > "$new/bin/signal-cli" <<END
#!/bin/sh
exec "$java/bin/java" --enable-native-access=ALL-UNNAMED -cp "$target/lib/*" org.asamk.signal.Main "\$@"
END
  chmod +x "$new/bin/signal-cli" "$new/install.sh"
  # The app reads the date from here, as it does with Homebrew's.
  echo "{\"source_modified_time\":$(date -r "$source/build.gradle.kts" +%s)}" > "$new/INSTALL_RECEIPT.json"
  "$java/bin/java" --enable-native-access=ALL-UNNAMED -cp "$new/lib/*" org.asamk.signal.Main --version | grep -qx "signal-cli $version" || fail "The new one doesn't start. What was installed stays as it is."

  rm -rf "$target.old"
  [ ! -e "$target" ] || mv "$target" "$target.old"
  mv "$new" "$target"
  rm -rf "$target.old"
  echo "Installed signal-cli $version in $target"
}

# Compiles a folder of sources and puts the result in its place in the release.
compile() {
  local java=$1 libraries=$2 sources=$3 classes=$4 jar=$5
  [ -f "$libraries/$jar" ] || fail "$jar isn't in this release. What was installed stays as it is."
  mkdir "$classes"
  find "$sources" -name '*.java' > "$classes.files"
  "$java/bin/javac" -proc:none -nowarn -encoding UTF-8 -d "$classes" -cp "$libraries/*" "@$classes.files" 2> "$classes.log" \
    || { cat "$classes.log" >&2; fail "It didn't compile. What was installed stays as it is."; }
  "$java/bin/jar" --update --file "$libraries/$jar" -C "$classes" .
}

main "$@"
exit
