#!/bin/sh
# Builds the Rust core, then the Swift app, and assembles build/Launcher.app (ad-hoc signed; scripts/release.sh does the Apple signing).
set -eu
cd "$(dirname "$0")/.."
(cd core && MACOSX_DEPLOYMENT_TARGET=15.0 RUSTFLAGS="-D warnings" cargo build --release)
# LAUNCHER_RESTART_PROOF=1 compiles in the hook scripts/update-restart-proof.sh drives; release.sh refuses it, so no shipped build has the hook.
FLAGS=""
[ -n "${LAUNCHER_RESTART_PROOF:-}" ] && FLAGS="-Xswiftc -DRESTART_PROOF"
(cd app && swift build -c release $FLAGS)
APP=build/Launcher.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(cd app && swift build -c release --show-bin-path)/Launcher" "$APP/Contents/MacOS/Launcher"
# LAUNCHER_VERSION and LAUNCHER_BUILD name a release. LAUNCHER_UPDATE_FEED (an https address of the update list) and
# LAUNCHER_UPDATE_PUBLIC_KEY (from scripts/update-tool.swift keygen) switch update checks on; without both the app never uses the network.
VERSION=${LAUNCHER_VERSION:-0.1.0}
BUILD=${LAUNCHER_BUILD:-1}
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.launcher.app</string>
<key>CFBundleName</key><string>Launcher</string>
<key>CFBundleExecutable</key><string>Launcher</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
if [ -n "${LAUNCHER_UPDATE_FEED:-}" ] || [ -n "${LAUNCHER_UPDATE_PUBLIC_KEY:-}" ]; then
  : "${LAUNCHER_UPDATE_FEED:?set both LAUNCHER_UPDATE_FEED and LAUNCHER_UPDATE_PUBLIC_KEY}"
  : "${LAUNCHER_UPDATE_PUBLIC_KEY:?set both LAUNCHER_UPDATE_FEED and LAUNCHER_UPDATE_PUBLIC_KEY}"
  case "$LAUNCHER_UPDATE_FEED" in https://*) ;; *) echo "LAUNCHER_UPDATE_FEED must be an https address" >&2; exit 1 ;; esac
  # A key the app cannot read would make it treat the build as having no update address, so no release could ever update itself.
  [ "$(printf '%s' "$LAUNCHER_UPDATE_PUBLIC_KEY" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" = 32 ] || { echo "LAUNCHER_UPDATE_PUBLIC_KEY must be the base64 of a 32-byte key (from scripts/update-tool.swift keygen)" >&2; exit 1; }
  /usr/libexec/PlistBuddy -c "Add :LauncherUpdateFeed string $LAUNCHER_UPDATE_FEED" -c "Add :LauncherUpdatePublicKey string $LAUNCHER_UPDATE_PUBLIC_KEY" "$APP/Contents/Info.plist"
fi
codesign --force --sign - "$APP"
echo "built $APP"
