#!/bin/zsh
# Builds Relay for release and packs it into apple/build/Relay-<version>.dmg.
#
# With a Developer ID certificate and a stored notarytool profile, the result opens
# on any Mac without a warning:
#   SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=relay scripts/make-dmg.sh
# Without them it is signed for this Mac only, and other Macs will warn.
set -euo pipefail
cd "${0:A:h}/.."
SIGN_ID="${SIGN_ID:--}"

scripts/fetch-engine.sh
xcodegen generate -q
xcodebuild -project Relay.xcodeproj -scheme Relay -configuration Release -derivedDataPath build/release \
  -destination 'generic/platform=macOS' ARCHS=arm64 build -quiet
APP=build/release/Build/Products/Release/Relay.app

if [[ "$SIGN_ID" != "-" ]]; then
  # The engine keeps its publisher's own signature; only the app around it is signed here.
  codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$SIGN_ID" "$APP"
fi
codesign --verify --strict "$APP"
codesign --verify --strict "$APP/Contents/Helpers/opencode"

VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
DMG="build/Relay-$VERSION.dmg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Relay.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname Relay -srcfolder "$STAGE" -format ULFO "$DMG"

if [[ "$SIGN_ID" != "-" && -n "${NOTARY_PROFILE:-}" ]]; then
  codesign --timestamp --sign "$SIGN_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
echo "$DMG  $(du -h "$DMG" | cut -f1)"
