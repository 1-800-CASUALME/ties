#!/usr/bin/env bash
# Builds build/Ties.dmg: the release build, with the MCP server inside, signed and — when the
# credentials are there — notarized and stapled.
#
# With nothing set, the app is signed ad-hoc and nothing is notarized: the DMG builds, but macOS
# blocks the app after a download until the quarantine flag is cleared by hand. docs/release.md
# lists what a Developer ID costs and how to set it up. Then:
#
#   SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   and one of these for notarization:
#     NOTARY_PROFILE=ties-notary                    # made once with `xcrun notarytool store-credentials`
#     NOTARY_KEY_ID=… NOTARY_ISSUER_ID=… NOTARY_KEY_PATH=…/AuthKey_….p8   # an App Store Connect API key (CI)
#
# REQUIRE_NOTARIZATION=1 makes a build that would not be notarized fail instead of shipping.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${SIGNING_IDENTITY:--}"
JOBS="${TIES_BUILD_JOBS:-$(sysctl -n hw.logicalcpu)}"
LOG=build/release.log
mkdir -p build

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# --- What this build can honestly be -----------------------------------------------------------

# Only a Developer ID Application certificate can be notarized. An Apple Development one signs
# for the Macs of its own team; on anyone else's Mac it is no better than ad-hoc, so a release
# signed with it would claim more than it delivers.
if [ "$IDENTITY" != "-" ]; then
  name="$(security find-identity -v -p codesigning | grep -F "$IDENTITY" | awk -F'"' '{ print $2; exit }' || true)"
  [ -n "$name" ] || die "no valid signing identity matching \"$IDENTITY\" in the keychain"
  case "$name" in
    "Developer ID Application:"*) ;;
    *) die "\"$name\" is not a Developer ID Application certificate, which is the only kind Apple notarizes. For a copy on your own Mac use scripts/install.sh instead." ;;
  esac
fi

NOTARY=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
  NOTARY=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ] && [ -n "${NOTARY_KEY_PATH:-}" ]; then
  NOTARY=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
fi
NOTARIZE=no
if [ "$IDENTITY" != "-" ] && [ ${#NOTARY[@]} -gt 0 ]; then
  NOTARIZE=yes
fi
if [ "${REQUIRE_NOTARIZATION:-0}" = 1 ] && [ "$NOTARIZE" != yes ]; then
  die "REQUIRE_NOTARIZATION=1, but this build has no Developer ID identity or no notary credentials"
fi
say "signing identity: $IDENTITY (notarize: $NOTARIZE)"

# Wait for notarytool and insist on the verdict. `--wait` returns 0 for a submission that came back
# Invalid, so the status line has to be read: without this a rejected build would ship silently.
notarize() {
  local artifact="$1" out
  say "notarizing $artifact (this takes a few minutes)"
  if ! out="$(xcrun notarytool submit "$artifact" "${NOTARY[@]}" --wait 2>&1)"; then
    echo "$out"
    die "notarytool failed for $artifact"
  fi
  echo "$out"
  if ! grep -q 'status: Accepted' <<< "$out"; then
    die "notarization was not accepted for $artifact; run 'xcrun notarytool log <id>' with the id above"
  fi
}

# --- Build -------------------------------------------------------------------------------------

say "building the app (log: $LOG)"
xcodegen generate --quiet
# Always built ad-hoc and re-signed below: Xcode then never needs a team or a profile, and the
# signature that ships is the one this script applies, the same way every time.
if ! xcodebuild -project Ties.xcodeproj -scheme Ties -configuration Release -derivedDataPath build/DerivedData \
     -jobs "$JOBS" CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES build > "$LOG" 2>&1; then
  grep -E "error:" "$LOG" | head -20 >&2 || tail -30 "$LOG" >&2
  die "the build failed; the full log is $LOG"
fi
APP=build/DerivedData/Build/Products/Release/Ties.app

say "building the MCP server"
(cd TiesCore && swift build -c release --product ties-mcp -j "$JOBS") >> "$LOG" 2>&1 || die "ties-mcp failed to build; see $LOG"
cp TiesCore/.build/release/ties-mcp "$APP/Contents/MacOS/ties-mcp"

# --- Sign --------------------------------------------------------------------------------------

# Inside out: the nested binary first, then the bundle that seals it. `--force` signs from
# scratch, so `--entitlements` is what keeps Contacts and network access. A real identity also
# gets the hardened runtime and a secure timestamp, both of which notarization requires.
say "signing"
SIGN=(codesign --force --sign "$IDENTITY" --entitlements Ties/Ties.entitlements)
if [ "$IDENTITY" != "-" ]; then
  SIGN+=(--options runtime --timestamp)
fi
"${SIGN[@]}" "$APP/Contents/MacOS/ties-mcp"
"${SIGN[@]}" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"

# Notarize the app before it goes into the DMG. Submitting only the DMG would leave the copy
# people drag to Applications without a stapled ticket, so it would need Apple's server on first
# launch. Two submissions cost a few minutes and make both artifacts work offline.
if [ "$NOTARIZE" = yes ]; then
  rm -f build/Ties-app.zip
  ditto -c -k --keepParent "$APP" build/Ties-app.zip
  notarize build/Ties-app.zip
  rm -f build/Ties-app.zip
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

# --- Package -----------------------------------------------------------------------------------

say "packaging"
rm -rf build/dmg && mkdir -p build/dmg && cp -R "$APP" build/dmg/ && ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Ties -srcfolder build/dmg -ov -format UDZO build/Ties.dmg

if [ "$IDENTITY" != "-" ]; then
  codesign --force --timestamp --sign "$IDENTITY" build/Ties.dmg
fi
if [ "$NOTARIZE" = yes ]; then
  notarize build/Ties.dmg
  xcrun stapler staple build/Ties.dmg
  xcrun stapler validate build/Ties.dmg
fi

# --- What was built ----------------------------------------------------------------------------

# Gatekeeper's own verdict, the same check a downloaded copy meets on first launch.
echo
say "built build/Ties.dmg"
if [ "$NOTARIZE" = yes ]; then
  spctl --assess --type execute --verbose=2 "$APP"
  spctl --assess --type open --context context:primary-signature --verbose=2 build/Ties.dmg
  echo "    Signed with $IDENTITY, notarized and stapled: opens with a double-click."
elif [ "$IDENTITY" != "-" ]; then
  echo "    Signed with $IDENTITY but NOT notarized: macOS blocks it after a download."
else
  echo "    Signed ad-hoc and NOT notarized: macOS blocks it after a download until the"
  echo "    quarantine flag is cleared (README › Install)."
fi
# The cask in packaging/homebrew/ties.rb needs this line on every release.
shasum -a 256 build/Ties.dmg
