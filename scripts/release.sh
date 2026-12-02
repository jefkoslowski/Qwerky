#!/bin/sh
# Signs Launcher.app with the hardened runtime and no entitlements, packs build/Launcher.dmg, and with --notarize
# submits it to Apple and staples the ticket.
#   scripts/release.sh             dry run: ad-hoc signature, no keychain, no network (checks the pipeline only)
#   scripts/release.sh --notarize  needs LAUNCHER_SIGN_IDENTITY ("Developer ID Application: ...") and
#                                  LAUNCHER_NOTARY_PROFILE (a `xcrun notarytool store-credentials` profile)
set -eu
cd "$(dirname "$0")/.."
MODE=dry
[ "${1:-}" = "--notarize" ] && MODE=notarize
if [ "$MODE" = notarize ]; then
  # Fail before touching the keychain or the network.
  : "${LAUNCHER_SIGN_IDENTITY:?set LAUNCHER_SIGN_IDENTITY to a Developer ID Application identity}"
  : "${LAUNCHER_NOTARY_PROFILE:?set LAUNCHER_NOTARY_PROFILE to a notarytool keychain profile}"
  IDENTITY=$LAUNCHER_SIGN_IDENTITY
else
  IDENTITY=-
fi

scripts/build.sh
APP=build/Launcher.app
DMG=build/Launcher.dmg

# No entitlements file on purpose: the hardened runtime then allows no JIT, unsigned memory or library exceptions.
# --timestamp is required by notarization and needs the network, so the dry run skips it.
if [ "$MODE" = notarize ]; then TS=--timestamp; else TS=--timestamp=none; fi
codesign --force --options runtime $TS --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>&1 | grep -q "<key>" && { echo "unexpected entitlements" >&2; exit 1; }
codesign -dv "$APP" 2>&1 | grep -q "flags=.*runtime" || { echo "hardened runtime flag missing" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname Launcher -srcfolder "$STAGE" -format UDZO -ov "$DMG"

if [ "$MODE" = notarize ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$LAUNCHER_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
echo "built $DMG ($MODE)"
