#!/bin/sh
# Signs Qwerky.app with the hardened runtime and no entitlements, packs build/Qwerky.dmg, and with --notarize
# submits it to Apple and staples the ticket.
#   scripts/release.sh             dry run: ad-hoc signature, no keychain, no network (checks the pipeline only)
#   scripts/release.sh --notarize  needs QWERKY_SIGN_IDENTITY ("Developer ID Application: ...") and
#                                  QWERKY_NOTARY_PROFILE (a `xcrun notarytool store-credentials` profile)
# Set QWERKY_VERSION (and QWERKY_BUILD) for a release, and QWERKY_UPDATE_FEED with QWERKY_UPDATE_PUBLIC_KEY to build in update checks (see scripts/build.sh).
# QWERKY_UPDATE_KEY_FILE, when set, is checked against QWERKY_UPDATE_PUBLIC_KEY before anything is built.
set -eu
cd "$(dirname "$0")/.."
MODE=dry
case "${1:-}" in
  "") ;;
  --notarize) MODE=notarize ;;
  *) echo "usage: scripts/release.sh [--notarize]" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "usage: scripts/release.sh [--notarize]" >&2; exit 2; }
SIGN_IDENTITY=${QWERKY_SIGN_IDENTITY:-${LAUNCHER_SIGN_IDENTITY:-}}
NOTARY_PROFILE=${QWERKY_NOTARY_PROFILE:-${LAUNCHER_NOTARY_PROFILE:-}}
UPDATE_KEY_FILE=${QWERKY_UPDATE_KEY_FILE:-${LAUNCHER_UPDATE_KEY_FILE:-}}
UPDATE_PUBLIC_KEY=${QWERKY_UPDATE_PUBLIC_KEY:-${LAUNCHER_UPDATE_PUBLIC_KEY:-}}
RESTART_PROOF=${QWERKY_RESTART_PROOF:-${LAUNCHER_RESTART_PROOF:-}}
if [ "$MODE" = notarize ]; then
  # Fail before touching the keychain or the network.
  : "${SIGN_IDENTITY:?set QWERKY_SIGN_IDENTITY to a Developer ID Application identity}"
  : "${NOTARY_PROFILE:?set QWERKY_NOTARY_PROFILE to a notarytool keychain profile}"
  IDENTITY=$SIGN_IDENTITY
else
  IDENTITY=-
fi

# Fail before building when the signing key is not the one the app will trust, or the app would be unable to update itself.
if [ -n "$UPDATE_KEY_FILE" ]; then
  : "${UPDATE_PUBLIC_KEY:?set QWERKY_UPDATE_PUBLIC_KEY, the public key built into this release}"
  [ "$(swift scripts/update-tool.swift public "$UPDATE_KEY_FILE")" = "$UPDATE_PUBLIC_KEY" ] || { echo "QWERKY_UPDATE_KEY_FILE is not the private half of QWERKY_UPDATE_PUBLIC_KEY" >&2; exit 1; }
fi
[ -z "${QWERKY_PROOFS:-}" ] || { echo "QWERKY_PROOFS builds in the proof lab code and must not be set for a release" >&2; exit 1; }
[ -z "$RESTART_PROOF" ] || { echo "QWERKY_RESTART_PROOF builds in a proof-only hook and must not be set for a release" >&2; exit 1; }
# A release carries the license notices of every library in it: current with Cargo.lock, and covering the binary.
scripts/gen-notices.sh --check
scripts/build.sh
APP=build/Qwerky.app
DMG=build/Qwerky.dmg
scripts/gen-notices.sh --covers "$PWD/$APP/Contents/MacOS/Qwerky"
# The GPL asks that every copy come with its text; the DMG holds only the app, so the app carries it.
cmp -s LICENSE "$APP/Contents/Resources/LICENSE.txt" || { echo "$APP/Contents/Resources/LICENSE.txt is missing or differs from LICENSE" >&2; exit 1; }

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
hdiutil create -quiet -volname Qwerky -srcfolder "$STAGE" -format UDZO -ov "$DMG"

if [ "$MODE" = notarize ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  RESULT=$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json) || true
  echo "$RESULT"
  if [ "$(printf '%s' "$RESULT" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]; then
    ID=$(printf '%s' "$RESULT" | plutil -extract id raw -o - - 2>/dev/null) || true
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" || true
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
