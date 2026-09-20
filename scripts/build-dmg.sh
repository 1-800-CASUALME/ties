#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Signing. With no SIGNING_IDENTITY the app is signed ad-hoc ("-"), which is what happens on any
# Mac without a Developer ID: the DMG still builds and the app still runs locally, but Gatekeeper
# refuses it after a download. Export SIGNING_IDENTITY (and the three NOTARY_* variables) to get a
# release that opens with a plain double-click. docs/release.md explains where they come from.
IDENTITY="${SIGNING_IDENTITY:--}"
NOTARIZE=no
if [ "$IDENTITY" != "-" ] &&
   [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ] && [ -n "${NOTARY_KEY_PATH:-}" ]; then
  NOTARIZE=yes
fi
echo "signing identity: $IDENTITY (notarize: $NOTARIZE)"

xcodegen generate
xcodebuild -project Ties.xcodeproj -scheme Ties -configuration Release -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGNING_ALLOWED=YES build | tail -5
APP=build/DerivedData/Build/Products/Release/Ties.app

# The MCP server is a separate SwiftPM product that ships inside the app bundle. Branches that do
# not have it yet should still produce a DMG, so a missing product is a warning, not a failure.
if (cd TiesCore && swift build -c release --product ties-mcp); then
  cp TiesCore/.build/release/ties-mcp "$APP/Contents/MacOS/ties-mcp"
else
  echo "ties-mcp not built — this DMG will not carry the MCP server"
fi

if [ "$IDENTITY" != "-" ]; then
  # Inside out: a nested binary has to be signed before the bundle that seals it.
  if [ -f "$APP/Contents/MacOS/ties-mcp" ]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/MacOS/ties-mcp"
  fi
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
fi

# Notarize the app before it goes into the DMG. The alternative — submitting only the DMG — leaves
# the copy people drag to Applications without a stapled ticket, so it needs Apple's server on
# first launch. Two submissions cost a few minutes and make both artifacts work offline.
if [ "$NOTARIZE" = yes ]; then
  rm -f build/Ties-app.zip
  ditto -c -k --keepParent "$APP" build/Ties-app.zip
  xcrun notarytool submit build/Ties-app.zip \
    --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait
  xcrun stapler staple "$APP"
fi

rm -rf build/dmg && mkdir -p build/dmg && cp -R "$APP" build/dmg/ && ln -s /Applications build/dmg/Applications
hdiutil create -volname Ties -srcfolder build/dmg -ov -format UDZO build/Ties.dmg

if [ "$IDENTITY" != "-" ]; then
  codesign --force --timestamp --sign "$IDENTITY" build/Ties.dmg
fi

if [ "$NOTARIZE" = yes ]; then
  xcrun notarytool submit build/Ties.dmg \
    --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait
  xcrun stapler staple build/Ties.dmg
  xcrun stapler validate build/Ties.dmg
fi

echo "built build/Ties.dmg"
# The cask in packaging/homebrew/ties.rb needs this line on every release.
shasum -a 256 build/Ties.dmg
