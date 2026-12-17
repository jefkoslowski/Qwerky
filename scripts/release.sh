#!/bin/sh
# Signs Qwerky.app with the hardened runtime and one entitlement (Apple Events, scripts/Qwerky.entitlements), packs build/Qwerky.dmg.
#   scripts/release.sh             dry run: ad-hoc signature, no keychain, no network (checks the pipeline only)
#   scripts/release.sh --sign      own certificate, no timestamp and no notarization. Needs QWERKY_SIGN_KEYCHAIN
#                                  (the release keychain file), QWERKY_UPDATE_KEY_FILE and QWERKY_VERSION.
#                                  QWERKY_SIGN_IDENTITY defaults to "Qwerky Release". The password is read from
#                                  QWERKY_SIGN_KEYCHAIN_PASSWORD_FILE, or from keychain.password beside the keychain.
#                                  Writes build/feed.json and build/feed.json.sig, and embeds the update address.
#                                  The release keychain is on the user search list only while codesign runs.
#   scripts/release.sh --notarize  the release: Apple Developer ID with Apple's timestamp. Apple notarizes the app and then
#                                  the DMG, and both carry their stapled ticket. Needs QWERKY_UPDATE_KEY_FILE, QWERKY_VERSION
#                                  and, from a secret store, QWERKY_DEVELOPER_ID_P12 (the Developer ID Application .p12,
#                                  base64), QWERKY_DEVELOPER_ID_P12_PASSWORD, QWERKY_NOTARY_KEY (the text of an App Store
#                                  Connect API key's .p8 file), QWERKY_NOTARY_KEY_ID and QWERKY_NOTARY_ISSUER (unset for
#                                  an individual key). The certificate goes into a throwaway keychain, deleted on exit,
#                                  that is on the user search list only while a command needs it. Writes the same feed files.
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
UPDATE_KEY_FILE=${QWERKY_UPDATE_KEY_FILE:-}
UPDATE_PUBLIC_KEY=${QWERKY_UPDATE_PUBLIC_KEY:-}
RESTART_PROOF=${QWERKY_RESTART_PROOF:-}
KEYCHAIN=${QWERKY_SIGN_KEYCHAIN:-}
VERSION=${QWERKY_VERSION:-}
STAGE=
SAVED_LIST=
LISTED=
SECRET_DIR=
KEYCHAIN_PASSWORD=
if [ "$MODE" = notarize ]; then
  # Read once and unset, so no program this script starts, the build's included, finds them in its environment.
  P12_B64=${QWERKY_DEVELOPER_ID_P12:-}
  P12_PASSWORD=${QWERKY_DEVELOPER_ID_P12_PASSWORD:-}
  NOTARY_KEY=${QWERKY_NOTARY_KEY:-}
  NOTARY_KEY_ID=${QWERKY_NOTARY_KEY_ID:-}
  NOTARY_ISSUER=${QWERKY_NOTARY_ISSUER:-}
  unset QWERKY_DEVELOPER_ID_P12 QWERKY_DEVELOPER_ID_P12_PASSWORD QWERKY_NOTARY_KEY QWERKY_NOTARY_KEY_ID QWERKY_NOTARY_ISSUER
fi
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
# names it, and an identity's chain is built only from keychains on the list. The release keychain joins the list for
# one command, and the saved list is put back before that command's error is reported. LISTED stays set until the list
# is back, so cleanup puts it back after an interruption.
with_keychain() {
  # Two steps, because a pipeline's status is its last command's: a failed read must stop here.
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  search_list "$KEYCHAIN"
  status=0
  "$@" || status=$?
  search_list
  LISTED=
  return "$status"
}
release_codesign() {
  with_keychain codesign --force --keychain "$KEYCHAIN" "$@"
}
# Runs xcrun notarytool with the App Store Connect API key. An individual key has no issuer.
notary() {
  sub=$1
  shift
  if [ -n "$NOTARY_ISSUER" ]; then
    xcrun notarytool "$sub" "$@" --key "$SECRET_DIR/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
  else
    xcrun notarytool "$sub" "$@" --key "$SECRET_DIR/notary.p8" --key-id "$NOTARY_KEY_ID"
  fi
}
# Sends $1 to Apple's notary service and waits for the verdict. A rejection prints Apple's log, which names each problem.
notarize() {
  RESULT=$(notary submit "$1" --wait --timeout 2h --output-format json) || true
  echo "$RESULT"
  if [ "$(printf '%s' "$RESULT" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]; then
    ID=$(printf '%s' "$RESULT" | plutil -extract id raw -o - - 2>/dev/null) || true
    [ -n "$ID" ] && notary log "$ID" || true
    echo "Apple did not accept $1 for notarization" >&2
    exit 1
  fi
}
cleanup() {
  [ -n "$STAGE" ] && rm -rf "$STAGE"
  if [ -n "$LISTED" ]; then
    search_list || echo "could not put back the keychain search list; $KEYCHAIN may still be on it (security list-keychains -d user)" >&2
  fi
  if [ "$MODE" = sign ] && [ -n "$KEYCHAIN" ]; then security lock-keychain "$KEYCHAIN" 2>/dev/null || true; fi
  if [ -n "$SECRET_DIR" ]; then
    # delete-keychain also takes the keychain off the search list, should an interruption have left it there.
    [ -f "$KEYCHAIN" ] && { security delete-keychain "$KEYCHAIN" 2>/dev/null || echo "could not delete the throwaway keychain $KEYCHAIN" >&2; }
    rm -rf "$SECRET_DIR"
  fi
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
  [ -n "$P12_B64" ] || { echo "set QWERKY_DEVELOPER_ID_P12 to the Developer ID Application .p12, in base64" >&2; exit 1; }
  [ -n "$P12_PASSWORD" ] || { echo "set QWERKY_DEVELOPER_ID_P12_PASSWORD to the .p12's password" >&2; exit 1; }
  case "$NOTARY_KEY" in
    "-----BEGIN PRIVATE KEY-----"*) ;;
    *) echo "set QWERKY_NOTARY_KEY to the text of the App Store Connect API key (.p8)" >&2; exit 1 ;;
  esac
  printf '%s' "$NOTARY_KEY_ID" | grep -Eq '^[A-Z0-9]{8,}$' || { echo "set QWERKY_NOTARY_KEY_ID to the API key's Key ID" >&2; exit 1; }
  [ -z "$NOTARY_ISSUER" ] || printf '%s' "$NOTARY_ISSUER" | grep -Eqi '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' || { echo "QWERKY_NOTARY_ISSUER is not an Issuer ID" >&2; exit 1; }
  : "${UPDATE_KEY_FILE:?set QWERKY_UPDATE_KEY_FILE to the Ed25519 key file}"
  : "${VERSION:?set QWERKY_VERSION}"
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
if [ "$MODE" = notarize ]; then
  # Before the build, so a wrong password or certificate stops the release in seconds. The keychain's password is made
  # here and dies with the keychain, so it may appear on security's command line; the .p12's own password never does.
  SECRET_DIR=$(mktemp -d)
  KEYCHAIN=$SECRET_DIR/developer-id.keychain-db
  KEYCHAIN_PASSWORD=$(/usr/bin/openssl rand -base64 24)
  # Apple's Developer ID G2 intermediate, valid until 2031, completes the certificate's chain to Apple's root, which a
  # .p12 does not carry. The digest stops the release if the download is not that certificate.
  curl -fsS --proto =https -o "$SECRET_DIR/DeveloperIDG2CA.cer" https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
  [ "$(shasum -a 256 "$SECRET_DIR/DeveloperIDG2CA.cer" | cut -d' ' -f1)" = f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a ] || { echo "the Developer ID intermediate from apple.com is not the expected certificate" >&2; exit 1; }
  (umask 077 && printf '%s' "$P12_B64" | base64 -D > "$SECRET_DIR/developer-id.p12")
  P12_B64=
  # create-keychain can add the new keychain to the search list; the list is put back as it was.
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  search_list
  LISTED=
  # No automatic lock: notarization can take longer than the default five minutes, and a locked keychain makes codesign ask.
  security set-keychain-settings "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  security import "$SECRET_DIR/DeveloperIDG2CA.cer" -k "$KEYCHAIN" >/dev/null
  QWERKY_P12_PASSWORD=$P12_PASSWORD swift -suppress-warnings scripts/import-identity.swift "$KEYCHAIN" "$SECRET_DIR/developer-id.p12"
  P12_PASSWORD=
  rm -f "$SECRET_DIR/developer-id.p12"
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
  # -v lists only an identity whose chain reaches Apple's root and has not expired. The SHA-1 names it for codesign
  # even when another keychain holds a certificate of the same name.
  with_keychain security find-identity -v -p codesigning "$KEYCHAIN" > "$SECRET_DIR/identities"
  FOUND=$(grep '"Developer ID Application: ' "$SECRET_DIR/identities" || true)
  [ "$(printf '%s' "$FOUND" | grep -c .)" = 1 ] || { echo "the .p12 must hold one valid Developer ID Application certificate; found: ${FOUND:-none}" >&2; exit 1; }
  IDENTITY=$(printf '%s\n' "$FOUND" | awk '{print $2}')
  IDENTITY_NAME=$(printf '%s\n' "$FOUND" | sed 's/^[^"]*"\(.*\)"$/\1/')
  TEAM_ID=$(printf '%s\n' "$IDENTITY_NAME" | sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p')
  [ -n "$TEAM_ID" ] || { echo "no Team ID in the certificate name: $IDENTITY_NAME" >&2; exit 1; }
  echo "signing as $IDENTITY_NAME"
  security lock-keychain "$KEYCHAIN"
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
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  release_codesign --options runtime --entitlements "$ENTITLEMENTS" --timestamp --sign "$IDENTITY" "$APP"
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
elif [ "$MODE" = notarize ]; then
  codesign -dv --verbose=2 "$APP" 2>&1 | grep -qx "Authority=$IDENTITY_NAME" || { echo "the app is not signed by $IDENTITY_NAME" >&2; exit 1; }
  codesign -dv "$APP" 2>&1 | grep -qx "TeamIdentifier=$TEAM_ID" || { echo "the app's Team ID is not $TEAM_ID" >&2; exit 1; }
  # The notary key is written only now, so nothing the build ran could read it.
  (umask 077 && printf '%s\n' "$NOTARY_KEY" > "$SECRET_DIR/notary.p8")
  NOTARY_KEY=
  # The check below must be able to fail: before notarization this app has the right signature and no ticket.
  if scripts/check-notarized.sh "$APP" >/dev/null 2>&1; then echo "check-notarized.sh accepted the app before notarization" >&2; exit 1; fi
  # The app is notarized and stapled on its own, so a copy dragged out of the DMG opens without asking Apple's servers.
  ditto -c -k --keepParent "$APP" "$SECRET_DIR/Qwerky.zip"
  notarize "$SECRET_DIR/Qwerky.zip"
  xcrun stapler staple "$APP"
  scripts/check-notarized.sh "$APP"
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
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  release_codesign --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  scripts/check-notarized.sh "$DMG"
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
