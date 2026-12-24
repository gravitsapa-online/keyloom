#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-dev}" in
 dev)
  profile=debug
  name="Keyloom Dev"
  KEYLOOM_BUNDLE_ID=com.gravitsapa.keyloom.dev
  if [[ -f .env.dev ]]; then source ./.env.dev; fi
  dev_identity=${KEYLOOM_DEV_SIGNING_IDENTITY:-auto}
  if [[ "$dev_identity" == auto ]]; then
    dev_identity=$(security find-identity -v -p codesigning | awk -F'"' '
      $2 ~ /^(Apple Development|Developer ID Application):/ {
        if (name && name != $2) exit 1
        name=$2
        if (!hash) { split($1, fields, " "); hash=fields[2] }
      }
      END { if (hash) print hash; else print "-" }
    ') || { echo "Set KEYLOOM_DEV_SIGNING_IDENTITY in .env.dev" >&2; exit 2; }
  fi
  [[ "$KEYLOOM_BUNDLE_ID" == *.dev ]] || exit 2
  ;;
 prod)
  profile=release
  name=Keyloom
  KEYLOOM_BUNDLE_ID=com.gravitsapa.keyloom
  if [[ -f .env.prod ]]; then source ./.env.prod; fi
  [[ "$KEYLOOM_BUNDLE_ID" != *.dev ]] || exit 2
  [[ "${DEVELOPER_ID:-}" == "Developer ID Application: "* ]] || {
    echo "Set DEVELOPER_ID in .env.prod for a signed release" >&2
    exit 2
  }
  ;;
 *) echo "Usage: ./package.sh [dev|prod]" >&2; exit 2 ;;
esac
[[ "$KEYLOOM_BUNDLE_ID" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] || exit 2
cargo test --locked
clang -fobjc-arc -fblocks tests/correction.m -framework Cocoa -framework Carbon \
  -framework ApplicationServices -o target/correction-tests
target/correction-tests
if [[ $profile == release ]]; then cargo build --locked --release; else cargo build --locked; fi
mkdir -p outputs
stage=$(mktemp -d "outputs/.keyloom.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "target/$profile/keyloom" "$app/Contents/MacOS/Keyloom"
cp icons/icon.icns icons/menu.png icons/menu@2x.png "$app/Contents/Resources/"
cp models/NOTICE.md "$app/Contents/Resources/"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Keyloom</string>
<key>CFBundleIconFile</key><string>icon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -insert CFBundleName -string "$name" "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string "$KEYLOOM_BUNDLE_ID" "$app/Contents/Info.plist"
if [[ $profile == release ]]; then
 codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$app"
else
 codesign --force --timestamp=none --sign "$dev_identity" "$app"
fi
codesign --verify --strict --verbose=2 "$app"
archive="$stage/Keyloom-$profile-$(uname -m).zip"
ditto -c -k --keepParent "$app" "$archive"
if [[ $profile == release && -n "${NOTARY_PROFILE:-}" ]]; then
 xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait
 xcrun stapler staple "$app"
 xcrun stapler validate "$app"
 spctl --assess --type execute --verbose "$app"
 rm "$archive"
 ditto -c -k --keepParent "$app" "$archive"
fi
destination="outputs/$name.app"
if [[ -e "$destination" ]]; then
  mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination" || ! codesign --verify --strict "$destination" ||
   ! mv -f "$archive" outputs/; then
  if [[ -d "$destination" ]]; then mv "$destination" "$stage/invalid.app"; fi
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
  exit 1
fi
