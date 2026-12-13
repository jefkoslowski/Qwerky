#!/bin/sh
# Builds the Rust core for Apple silicon and Intel, then the Swift app as one universal binary, and assembles
# build/Qwerky.app (ad-hoc signed; scripts/release.sh re-signs the release).
# Needs both Rust targets: rustup target add aarch64-apple-darwin x86_64-apple-darwin
set -eu
cd "$(dirname "$0")/.."
ARCHS="aarch64-apple-darwin x86_64-apple-darwin"
for T in $ARCHS; do
  rustup target list --installed 2>/dev/null | grep -qx "$T" || { echo "missing Rust target $T; run: rustup target add $T" >&2; exit 1; }
  (cd core && MACOSX_DEPLOYMENT_TARGET=15.0 RUSTFLAGS="-D warnings" cargo build --release --target "$T")
done
# The Swift package links one static library; lipo joins the two slices so that a single swift build covers both.
# It lives beside, not in, core/target/release, which scripts/test.sh keeps for the host architecture.
CORE_LIB=$PWD/core/target/universal/release
mkdir -p "$CORE_LIB"
lipo -create core/target/aarch64-apple-darwin/release/liblauncher_core.a core/target/x86_64-apple-darwin/release/liblauncher_core.a -output "$CORE_LIB/liblauncher_core.a"
export QWERKY_CORE_LIB=$CORE_LIB
# QWERKY_RESTART_PROOF=1 compiles in the hook scripts/update-restart-proof.sh drives; release.sh refuses it, so no shipped build has the hook.
RESTART_PROOF=${QWERKY_RESTART_PROOF:-}
# QWERKY_PROOFS=1 compiles in the *Proof.swift lab code and the --…-proof modes (the proof scripts and scripts/test.sh set it); a release build has none of it.
PROOFS=${QWERKY_PROOFS:-}
FLAGS=""
[ -n "$RESTART_PROOF" ] && FLAGS="-Xswiftc -DRESTART_PROOF"
[ -n "$PROOFS" ] && FLAGS="$FLAGS -Xswiftc -DPROOFS"
(cd app && swift build -c release --arch arm64 --arch x86_64 $FLAGS)
APP=build/Qwerky.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(cd app && swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Qwerky" "$APP/Contents/MacOS/Qwerky"
# QWERKY_VERSION and QWERKY_BUILD name a release; QWERKY_VERSION defaults to the core's Cargo version. QWERKY_UPDATE_FEED (an https address of the update list) and
# QWERKY_UPDATE_PUBLIC_KEY (from scripts/update-tool.swift keygen) switch update checks on; without both the app never checks for updates (Text mode's exchange-rate lookup is a separate setting, on by default).
# core/Cargo.toml holds the version of the code in this checkout, so a source build reports it; release.sh checks that QWERKY_VERSION agrees.
CARGO_VERSION=$(sed -n 's/^version = "\([0-9][0-9.]*\)"$/\1/p' core/Cargo.toml | head -n 1)
[ -n "$CARGO_VERSION" ] || { echo "no version found in core/Cargo.toml" >&2; exit 1; }
VERSION=${QWERKY_VERSION:-$CARGO_VERSION}
BUILD=${QWERKY_BUILD:-1}
UPDATE_FEED=${QWERKY_UPDATE_FEED:-}
UPDATE_PUBLIC_KEY=${QWERKY_UPDATE_PUBLIC_KEY:-}
# The app icon is an Icon Composer document; actool (Xcode 26 or newer) compiles it into the asset catalog and the .icns fallback.
xcrun actool --version >/dev/null 2>&1 || { echo "building the app icon needs Xcode 26 or newer (xcrun actool)" >&2; exit 1; }
ICON_OUT=$(mktemp -d)
trap 'rm -rf "$ICON_OUT"' EXIT
xcrun actool app/Resources/AppIcon.icon --compile "$ICON_OUT" --app-icon AppIcon --enable-on-demand-resources NO --development-region en --target-device mac --platform macosx --minimum-deployment-target 15.0 --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null || { echo "actool could not compile app/Resources/AppIcon.icon; Xcode 26 or newer is required" >&2; exit 1; }
mkdir -p "$APP/Contents/Resources"
cp "$ICON_OUT/Assets.car" "$ICON_OUT/AppIcon.icns" "$APP/Contents/Resources/"
# The GPL and the libraries' licenses ask for their texts to travel with every copy; Settings > About > Licenses shows both files.
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp app/Resources/ThirdPartyNotices.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.jefkoslowski.qwerky</string>
<key>CFBundleName</key><string>Qwerky</string>
<key>CFBundleDisplayName</key><string>Qwerky</string>
<key>CFBundleExecutable</key><string>Qwerky</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Qwerky asks Finder for the files you have selected when you use the Finder Selection or Finder Folder proxy objects.</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
</dict></plist>
P
if [ -n "$UPDATE_FEED" ] || [ -n "$UPDATE_PUBLIC_KEY" ]; then
  : "${UPDATE_FEED:?set both QWERKY_UPDATE_FEED and QWERKY_UPDATE_PUBLIC_KEY}"
  : "${UPDATE_PUBLIC_KEY:?set both QWERKY_UPDATE_FEED and QWERKY_UPDATE_PUBLIC_KEY}"
  case "$UPDATE_FEED" in https://*) ;; *) echo "QWERKY_UPDATE_FEED must be an https address" >&2; exit 1 ;; esac
  # A key the app cannot read would make it treat the build as having no update address, so no release could ever update itself.
  [ "$(printf '%s' "$UPDATE_PUBLIC_KEY" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" = 32 ] || { echo "QWERKY_UPDATE_PUBLIC_KEY must be the base64 of a 32-byte key (from scripts/update-tool.swift keygen)" >&2; exit 1; }
  /usr/libexec/PlistBuddy -c "Add :QwerkyUpdateFeed string $UPDATE_FEED" -c "Add :QwerkyUpdatePublicKey string $UPDATE_PUBLIC_KEY" "$APP/Contents/Info.plist"
fi
# Both slices must be there: an app that lacks one fails to open on that kind of Mac.
ARCHS_IN=$(lipo -archs "$APP/Contents/MacOS/Qwerky" | tr ' ' '\n' | sort | tr '\n' ' ')
[ "$ARCHS_IN" = "arm64 x86_64 " ] || { echo "Qwerky is not universal (lipo -archs: $ARCHS_IN)" >&2; exit 1; }
codesign --force --sign - "$APP"
echo "built $APP"
