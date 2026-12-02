#!/bin/sh
# Builds the Rust core, then the Swift app, and assembles build/Launcher.app (ad-hoc signed; scripts/release.sh does the Apple signing).
set -eu
cd "$(dirname "$0")/.."
(cd core && MACOSX_DEPLOYMENT_TARGET=15.0 RUSTFLAGS="-D warnings" cargo build --release)
(cd app && swift build -c release)
APP=build/Launcher.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(cd app && swift build -c release --show-bin-path)/Launcher" "$APP/Contents/MacOS/Launcher"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.launcher.app</string>
<key>CFBundleName</key><string>Launcher</string>
<key>CFBundleExecutable</key><string>Launcher</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
echo "built $APP"
