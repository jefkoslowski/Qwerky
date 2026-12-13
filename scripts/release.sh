#!/bin/sh
# Signs Qwerky.app with the hardened runtime and one entitlement (Apple Events, scripts/Qwerky.entitlements), packs build/Qwerky.dmg.
#   scripts/release.sh             dry run: ad-hoc signature, no keychain, no network (checks the pipeline only)
#   scripts/release.sh --sign      own certificate, no timestamp and no notarization. Needs QWERKY_SIGN_KEYCHAIN
#                                  (the release keychain file), QWERKY_UPDATE_KEY_FILE and QWERKY_VERSION.
#                                  QWERKY_SIGN_IDENTITY defaults to "Qwerky Release". The password is read from
#                                  QWERKY_SIGN_KEYCHAIN_PASSWORD_FILE, or from keychain.password beside the keychain.
#                                  Writes build/feed.json and build/feed.json.sig, and embeds the update address.
#                                  The release keychain is on the user search list only while codesign runs.
#   scripts/release.sh --notarize  needs QWERKY_SIGN_IDENTITY ("Developer ID Application: ..."),
#                                  QWERKY_NOTARY_PROFILE, QWERKY_UPDATE_KEY_FILE and QWERKY_VERSION.
# A release build embeds https://github.com/jefkoslowski/Qwerky/releases/latest/download/feed.json and the public
# key of QWERKY_UPDATE_KEY_FILE. A dry run does not, unless those variables were already set for scripts/build.sh.
set -eu
cd "$(dirname "$0")/.."
usage() { echo "usage: scripts/release.sh [--sign | --notarize]" >&2; exit 2; }
MODE=dry
case "${1:-}" in
  "") ;;
  --sign) MODE=sign ;;
  --notarize) MODE=notarize ;;
  *) usage ;;
esac
[ $# -le 1 ] || usage
FEED_URL=https://github.com/jefkoslowski/Qwerky/releases/latest/download/feed.json
SIGN_IDENTITY=${QWERKY_SIGN_IDENTITY:-}
NOTARY_PROFILE=${QWERKY_NOTARY_PROFILE:-}
UPDATE_KEY_FILE=${QWERKY_UPDATE_KEY_FILE:-}
UPDATE_PUBLIC_KEY=${QWERKY_UPDATE_PUBLIC_KEY:-}
RESTART_PROOF=${QWERKY_RESTART_PROOF:-}
KEYCHAIN=${QWERKY_SIGN_KEYCHAIN:-}
VERSION=${QWERKY_VERSION:-}
STAGE=
SAVED_LIST=
LISTED=
# Sets the user keychain search list to the arguments, then the list saved before signing.
# One argument per path, so a space in a path stays one argument.
search_list() {
  printf '%s\n' "$SAVED_LIST" | {
    while IFS= read -r path; do
      [ -n "$path" ] && set -- "$@" "$path"
    done
    security list-keychains -d user -s "$@"
  }
}
# On macOS 26, codesign answers "no identity found" for a keychain that is off the search list, even when --keychain
# names it. The release keychain joins the list for this one command, and the saved list is put back before a signing
# error is reported. LISTED stays set until the list is back, so cleanup puts it back after an interruption.
release_codesign() {
  # Two steps, because a pipeline's status is its last command's: a failed read must stop here.
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  search_list "$KEYCHAIN"
  status=0
  codesign --force --keychain "$KEYCHAIN" "$@" || status=$?
  search_list
  LISTED=
  return "$status"
}
cleanup() {
  [ -n "$STAGE" ] && rm -rf "$STAGE"
  if [ -n "$LISTED" ]; then
    search_list || echo "could not put back the keychain search list; $KEYCHAIN may still be on it (security list-keychains -d user)" >&2
  fi
  if [ "$MODE" = sign ] && [ -n "$KEYCHAIN" ]; then security lock-keychain "$KEYCHAIN" 2>/dev/null || true; fi
}
trap cleanup EXIT
# bash runs the EXIT trap on Ctrl-C, but dash, which macOS can use as /bin/sh, does not. These make an interrupt exit
# through cleanup in both, so Ctrl-C during codesign does not leave the release keychain on the search list.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [ "$MODE" = sign ]; then
  : "${KEYCHAIN:?set QWERKY_SIGN_KEYCHAIN to the release keychain file}"
  case "$KEYCHAIN" in
    *login.keychain*) echo "QWERKY_SIGN_KEYCHAIN must be the release keychain, not the login keychain" >&2; exit 1 ;;
  esac
  IDENTITY=${SIGN_IDENTITY:-Qwerky Release}
  : "${UPDATE_KEY_FILE:?set QWERKY_UPDATE_KEY_FILE to the Ed25519 key file}"
  : "${VERSION:?set QWERKY_VERSION}"
elif [ "$MODE" = notarize ]; then
  # Fail before touching the keychain or the network.
  : "${SIGN_IDENTITY:?set QWERKY_SIGN_IDENTITY to a Developer ID Application identity}"
  : "${NOTARY_PROFILE:?set QWERKY_NOTARY_PROFILE to a notarytool keychain profile}"
  : "${UPDATE_KEY_FILE:?set QWERKY_UPDATE_KEY_FILE to the Ed25519 key file}"
  : "${VERSION:?set QWERKY_VERSION}"
  IDENTITY=$SIGN_IDENTITY
else
  IDENTITY=-
fi
if [ "$MODE" = sign ] || [ "$MODE" = notarize ]; then
  # The list this writes is the stable channel. A suffix such as -beta.1 would be offered to every Stable user.
  printf '%s' "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+){0,3}$' || { echo "QWERKY_VERSION is not a stable version; the update list has only a stable channel" >&2; exit 1; }
  # A source build of the same checkout reports core/Cargo.toml's version, so a release must name that one.
  CARGO_VERSION=$(sed -n 's/^version = "\([0-9][0-9.]*\)"$/\1/p' core/Cargo.toml | head -n 1)
  [ "$VERSION" = "$CARGO_VERSION" ] || { echo "QWERKY_VERSION $VERSION differs from core/Cargo.toml $CARGO_VERSION; bump the version there (and core/Cargo.lock) first" >&2; exit 1; }
  UPDATE_PUBLIC_KEY=$(swift scripts/update-tool.swift public "$UPDATE_KEY_FILE")
  export QWERKY_UPDATE_FEED=$FEED_URL
  export QWERKY_UPDATE_PUBLIC_KEY=$UPDATE_PUBLIC_KEY
  export QWERKY_VERSION=$VERSION
fi

# Fail before building when the signing key is not the one the app will trust, or the app would be unable to update itself.
if [ -n "$UPDATE_KEY_FILE" ]; then
  : "${QWERKY_UPDATE_PUBLIC_KEY:?set QWERKY_UPDATE_PUBLIC_KEY, the public key built into this release}"
  [ "$(swift scripts/update-tool.swift public "$UPDATE_KEY_FILE")" = "$QWERKY_UPDATE_PUBLIC_KEY" ] || { echo "QWERKY_UPDATE_KEY_FILE is not the private half of QWERKY_UPDATE_PUBLIC_KEY" >&2; exit 1; }
fi
[ -z "${QWERKY_PROOFS:-}" ] || { echo "QWERKY_PROOFS builds in the proof lab code and must not be set for a release" >&2; exit 1; }
[ -z "$RESTART_PROOF" ] || { echo "QWERKY_RESTART_PROOF builds in a proof-only hook and must not be set for a release" >&2; exit 1; }
# A release carries the license notices of every library in it: current with Cargo.lock, and covering the binary.
scripts/gen-notices.sh --check
if [ "$MODE" = sign ]; then
  PW_FILE=${QWERKY_SIGN_KEYCHAIN_PASSWORD_FILE:-$(dirname "$KEYCHAIN")/keychain.password}
  [ -f "$PW_FILE" ] || { echo "set QWERKY_SIGN_KEYCHAIN_PASSWORD_FILE, or put keychain.password next to the keychain" >&2; exit 1; }
  # unlock-keychain has no password-file flag, so the password is passed with -p and never printed.
  security unlock-keychain -p "$(cat "$PW_FILE")" "$KEYCHAIN"
fi
scripts/build.sh
APP=build/Qwerky.app
DMG=build/Qwerky.dmg
scripts/gen-notices.sh --covers "$PWD/$APP/Contents/MacOS/Qwerky"
# The GPL asks that every copy come with its text; the DMG holds only the app, so the app carries it.
cmp -s LICENSE "$APP/Contents/Resources/LICENSE.txt" || { echo "$APP/Contents/Resources/LICENSE.txt is missing or differs from LICENSE" >&2; exit 1; }
if [ "$MODE" = sign ] || [ "$MODE" = notarize ]; then
  [ "$(/usr/libexec/PlistBuddy -c 'Print :QwerkyUpdateFeed' "$APP/Contents/Info.plist")" = "$FEED_URL" ] || { echo "the release app does not embed $FEED_URL" >&2; exit 1; }
  [ "$(/usr/libexec/PlistBuddy -c 'Print :QwerkyUpdatePublicKey' "$APP/Contents/Info.plist")" = "$UPDATE_PUBLIC_KEY" ] || { echo "the release app does not embed the update public key" >&2; exit 1; }
fi

# The only entitlement is Apple Events: without it the hardened runtime blocks the AppleScript that Finder Selection and
# Finder Folder use, with no prompt and no result. It adds no JIT, unsigned memory or library exception, and it does not
# change the designated requirement, so installed copies keep their Accessibility and Full Disk Access grants.
ENTITLEMENTS=scripts/Qwerky.entitlements
# --timestamp is required by notarization and needs the network. --sign and the dry run skip it.
if [ "$MODE" = sign ]; then
  release_codesign --options runtime --entitlements "$ENTITLEMENTS" --timestamp=none --sign "$IDENTITY" "$APP"
elif [ "$MODE" = notarize ]; then
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --timestamp --sign "$IDENTITY" "$APP"
else
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --timestamp=none --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
scripts/check-entitlements.sh "$APP"
codesign -dv "$APP" 2>&1 | grep -q "flags=.*runtime" || { echo "hardened runtime flag missing" >&2; exit 1; }
if [ "$MODE" = sign ]; then
  # The short listing omits Authority. --verbose=2 prints it.
  codesign -dv --verbose=2 "$APP" 2>&1 | grep -q "Authority=$IDENTITY" || { echo "the app is not signed by $IDENTITY" >&2; exit 1; }
  codesign -dv --verbose=4 "$APP" 2>&1 | grep -q "^Timestamp=" && { echo "unexpected Apple timestamp" >&2; exit 1; }
fi

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
# The window layout (background, icon positions) is written by Finder into the volume's .DS_Store, so the image is
# built read-write, laid out, then converted to the compressed read-only one that ships.
scripts/dmg-layout.sh "$STAGE" "$DMG"

if [ "$MODE" = sign ]; then
  release_codesign --timestamp=none --sign "$IDENTITY" "$DMG"
elif [ "$MODE" = notarize ]; then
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
# The DMG's SHA-256 is taken last, because signing the DMG, and notarization, change its bytes.
if [ "$MODE" = sign ] || [ "$MODE" = notarize ]; then
  SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
  URL="https://github.com/jefkoslowski/Qwerky/releases/download/v${VERSION}/Qwerky.dmg"
  FEED=build/feed.json
  printf '%s' "{\"stable\":{\"version\":\"${VERSION}\",\"url\":\"${URL}\",\"sha256\":\"${SHA}\"}}" > "$FEED"
  swift scripts/update-tool.swift sign "$UPDATE_KEY_FILE" "$FEED" > build/feed.json.sig
  # CryptoKit's signature is not the same bytes twice, so this checks the public key, not a second sign.
  swift scripts/update-tool.swift verify "$UPDATE_KEY_FILE" "$FEED" build/feed.json.sig
  echo "wrote $FEED and build/feed.json.sig"
else
  echo "dmg sha256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
fi
echo "built $DMG ($MODE)"
