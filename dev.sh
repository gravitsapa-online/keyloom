#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --build-only ) ]]; then
  echo "Usage: ./dev.sh [--build-only]" >&2
  exit 2
fi

unset KEYLOOM_SPARKLE_DIR
KEYLOOM_BUNDLE_ID=com.gravitsapa.keyloom.dev
if [[ -f .env.dev ]]; then source ./.env.dev; fi
[[ "$KEYLOOM_BUNDLE_ID" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)*\.dev$ ]] || exit 2
identity=${KEYLOOM_DEV_SIGNING_IDENTITY:-auto}
if [[ $identity == auto ]]; then
  identity=$(security find-identity -v -p codesigning | awk -F'"' '
    $2 ~ /^(Apple Development|Developer ID Application):/ {
      if (name && name != $2) exit 1
      name=$2
      if (!hash) { split($1, fields, " "); hash=fields[2] }
    }
    END { print hash ? hash : "-" }
  ') || { echo "Set KEYLOOM_DEV_SIGNING_IDENTITY in .env.dev" >&2; exit 2; }
fi

cargo test --locked
clang -fobjc-arc -fblocks tests/correction.m -framework Cocoa -framework Carbon \
  -framework ApplicationServices -o target/correction-tests
target/correction-tests
cargo build --locked
package_id=$(cargo pkgid --locked)
version=${package_id##*#}
version=${version##*@}

mkdir -p outputs
stage=$(mktemp -d "outputs/.keyloom-dev.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Keyloom Dev.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp target/debug/keyloom "$app/Contents/MacOS/Keyloom"
cp icons/icon.icns icons/menu.png icons/menu@2x.png models/NOTICE.md "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleName -string "Keyloom Dev" "$plist"
plutil -insert CFBundleIdentifier -string "$KEYLOOM_BUNDLE_ID" "$plist"
plutil -insert CFBundleExecutable -string Keyloom "$plist"
plutil -insert CFBundleIconFile -string icon.icns "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert LSMinimumSystemVersion -string 13.0 "$plist"
plutil -insert LSUIElement -bool YES "$plist"
plutil -insert NSHighResolutionCapable -bool YES "$plist"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict "$app"
archive="$stage/Keyloom-debug-$(uname -m).zip"
ditto -c -k --keepParent "$app" "$archive"
destination="outputs/Keyloom Dev.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
if ! mv "$app" "$destination" || ! mv -f "$archive" outputs/; then
  if [[ -d "$destination" ]]; then mv "$destination" "$stage/invalid.app"; fi
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
  exit 1
fi
if [[ $# == 0 ]]; then open "$destination"; fi
