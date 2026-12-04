#!/bin/sh
# Signs Launcher.app with the hardened runtime and no entitlements, packs build/Launcher.dmg, and with --notarize
# submits it to Apple and staples the ticket.
#   scripts/release.sh             dry run: ad-hoc signature, no keychain, no network (checks the pipeline only)
#   scripts/release.sh --notarize  needs LAUNCHER_SIGN_IDENTITY ("Developer ID Application: ...") and
#                                  LAUNCHER_NOTARY_PROFILE (a `xcrun notarytool store-credentials` profile)
# Set LAUNCHER_VERSION (and LAUNCHER_BUILD) for a release, and LAUNCHER_UPDATE_FEED with LAUNCHER_UPDATE_PUBLIC_KEY to build in update checks (see scripts/build.sh).
# LAUNCHER_UPDATE_KEY_FILE, when set, is checked against LAUNCHER_UPDATE_PUBLIC_KEY before anything is built.
set -eu
cd "$(dirname "$0")/.."
MODE=dry
case "${1:-}" in
  "") ;;
  --notarize) MODE=notarize ;;
  *) echo "usage: scripts/release.sh [--notarize]" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "usage: scripts/release.sh [--notarize]" >&2; exit 2; }
if [ "$MODE" = notarize ]; then
  # Fail before touching the keychain or the network.
  : "${LAUNCHER_SIGN_IDENTITY:?set LAUNCHER_SIGN_IDENTITY to a Developer ID Application identity}"
  : "${LAUNCHER_NOTARY_PROFILE:?set LAUNCHER_NOTARY_PROFILE to a notarytool keychain profile}"
  IDENTITY=$LAUNCHER_SIGN_IDENTITY
else
  IDENTITY=-
fi

# Fail before building when the signing key is not the one the app will trust, or the app would be unable to update itself.
if [ -n "${LAUNCHER_UPDATE_KEY_FILE:-}" ]; then
  : "${LAUNCHER_UPDATE_PUBLIC_KEY:?set LAUNCHER_UPDATE_PUBLIC_KEY, the public key built into this release}"
  [ "$(swift scripts/update-tool.swift public "$LAUNCHER_UPDATE_KEY_FILE")" = "$LAUNCHER_UPDATE_PUBLIC_KEY" ] || { echo "LAUNCHER_UPDATE_KEY_FILE is not the private half of LAUNCHER_UPDATE_PUBLIC_KEY" >&2; exit 1; }
fi
[ -z "${LAUNCHER_RESTART_PROOF:-}" ] || { echo "LAUNCHER_RESTART_PROOF builds in a proof-only hook and must not be set for a release" >&2; exit 1; }
scripts/build.sh
APP=build/Launcher.app
DMG=build/Launcher.dmg

# No entitlements file on purpose: the hardened runtime then allows no JIT, unsigned memory or library exceptions.
# --timestamp is required by notarization and needs the network, so the dry run skips it.
if [ "$MODE" = notarize ]; then TS=--timestamp; else TS=--timestamp=none; fi
codesign --force --options runtime $TS --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign -d --entitlements - --xml "$APP" 2>&1 | grep -q "<key>" && { echo "unexpected entitlements" >&2; exit 1; }
codesign -dv "$APP" 2>&1 | grep -q "flags=.*runtime" || { echo "hardened runtime flag missing" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname Launcher -srcfolder "$STAGE" -format UDZO -ov "$DMG"

if [ "$MODE" = notarize ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  RESULT=$(xcrun notarytool submit "$DMG" --keychain-profile "$LAUNCHER_NOTARY_PROFILE" --wait --output-format json) || true
  echo "$RESULT"
  if [ "$(printf '%s' "$RESULT" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]; then
    ID=$(printf '%s' "$RESULT" | plutil -extract id raw -o - - 2>/dev/null) || true
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$LAUNCHER_NOTARY_PROFILE" || true
    echo "notarization was not accepted" >&2
    exit 1
  fi
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
# The DMG's SHA-256 goes in the update list, which is then signed with the key file (`swift scripts/update-tool.swift sign <key> feed.json`).
# Taken last, because notarization and stapling change the DMG's bytes.
echo "update list sha256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "built $DMG ($MODE)"
