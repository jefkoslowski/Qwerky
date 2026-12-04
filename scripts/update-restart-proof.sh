#!/bin/bash
# Proves the part of an update the in-app proof stands in for: the launcher really quits on "Restart to Update", the helper outlives it,
# and the new app (or, when the swap fails, the old one) is opened again by /usr/bin/open.
# Runs a disposable copy of build/Launcher.app from a scratch folder, over scratch data, against a local signed update list; the real
# Applications folder and real data are never touched. Usage: scripts/update-restart-proof.sh [app] [log-dir]
set -u
cd "$(dirname "$0")/.."
# Builds the app with the proof-only hook (a normal build has none), and puts a normal build back afterwards.
LAUNCHER_RESTART_PROOF=1 scripts/build.sh >/dev/null 2>&1 || { echo "the proof build failed"; exit 1; }
APP="${1:-build/Launcher.app}"; OUT="${2:-}"
W=$(mktemp -d "${RESTART_PROOF_TMP:-$PWD/build}/restart.XXXXXX") && [ -d "$W" ] || { echo "cannot make the scratch folder; make build/ or RESTART_PROOF_TMP first"; exit 1; }
trap '[ -d "$W" ] && { pkill -f "$W/" 2>/dev/null; chflags -R nouchg "$W" 2>/dev/null; rm -rf "$W"; }; scripts/build.sh >/dev/null 2>&1' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist"; }

mkdir -p "$W/new" "$W/data"
ditto "$APP" "$W/new/Launcher.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 9.9.9" "$W/new/Launcher.app/Contents/Info.plist"
codesign --force --sign - "$W/new/Launcher.app"
hdiutil create -quiet -volname Launcher -srcfolder "$W/new" -format UDZO "$W/Launcher-9.9.9.dmg"
SUM=$(shasum -a 256 "$W/Launcher-9.9.9.dmg" | cut -d' ' -f1)
swift scripts/update-tool.swift keygen "$W/key" > "$W/pub"
cat > "$W/feed.json" <<J
{"stable": {"version": "9.9.9", "url": "file://$W/Launcher-9.9.9.dmg", "sha256": "$SUM", "notes": "Restart proof."}}
J
swift scripts/update-tool.swift sign "$W/key" "$W/feed.json" > "$W/feed.json.sig"
cat > "$W/open.sh" <<J
#!/bin/sh
echo "\$@" >> "$W/opened.txt"
exec /usr/bin/open -n --env LAUNCHER_DATA_DIR="$W/data" --env LAUNCHER_INDEX_DIRS="$W/idx" --env LAUNCHER_LOG_DIR="$W/log" "\$@"
J
chmod +x "$W/open.sh"

# The processes running a copy of the app in the scratch Applications folder, as "pid command" lines.
running() { pgrep -f "$W/Apps/Launcher.app/Contents/MacOS/Launcher" | while read -r p; do echo "$p $(ps -o command= -p "$p" 2>/dev/null)"; done; }

runcase() {  # name, whether the swap is made to fail
    local name="$1" breakswap="$2"
    rm -rf "$W/Apps" "$W/opened.txt"; mkdir "$W/Apps"; ditto "$APP" "$W/Apps/Launcher.app"
    [ "$breakswap" = 1 ] && chflags uchg "$W/Apps/Launcher.app"
    # Started through LaunchServices, as Finder or a login item starts it, so "the helper outlives it" is shown for a real app launch.
    /usr/bin/open -n --env LAUNCHER_DATA_DIR="$W/data" --env LAUNCHER_INDEX_DIRS="$W/idx" --env LAUNCHER_LOG_DIR="$W/log" \
        --env LAUNCHER_UPDATE_FEED="file://$W/feed.json" --env LAUNCHER_UPDATE_KEY="$(cat "$W/pub")" --env LAUNCHER_UPDATE_OPENER="$W/open.sh" \
        --stdout "$W/$name.log" --stderr "$W/$name.log" "$W/Apps/Launcher.app" --args --update-restart-proof
    local first="" j
    for j in $(seq 1 20); do first=$(pgrep -f "$W/Apps/Launcher.app/Contents/MacOS/Launcher --update-restart-proof" | head -1); [ -n "$first" ] && break; sleep 0.5; done
    [ -n "$first" ] || { bad "$name: the launcher did not start"; return; }
    # The schedule's first round runs 15 s after start; then it downloads, shows the dialog, and the proof presses its button.
    local i again=""
    for i in $(seq 1 120); do
        sleep 1
        kill -0 "$first" 2>/dev/null && continue
        again=$(running | grep -v -- "--update-restart-proof" | head -1); [ -n "$again" ] && break
    done
    grep -q "pressing" "$W/$name.log" && ok "$name: the scheduled check found the update and the dialog's button was pressed" || bad "$name: no dialog was pressed ($(tail -3 "$W/$name.log" | tr '\n' ' '))"
    kill -0 "$first" 2>/dev/null && bad "$name: the original launcher is still running" || ok "$name: the original launcher quit"
    [ -n "$again" ] && ok "$name: a launcher was opened again: ${again#* }" || bad "$name: nothing was opened again"
    [ -s "$W/opened.txt" ] && ok "$name: the helper ran the opener with $(cat "$W/opened.txt")" || bad "$name: the opener never ran"
    [ -e "$W/Apps/.Launcher-incoming.app" ] && bad "$name: the incoming copy was left behind" || ok "$name: no incoming copy left behind"
    echo "$name: installed version $(version "$W/Apps/Launcher.app")"
    pkill -f "$W/Apps/Launcher.app" 2>/dev/null; sleep 1
}

runcase swap 0
[ "$(version "$W/Apps/Launcher.app")" = 9.9.9 ] && ok "swap: the app in the folder is 9.9.9" || bad "swap: the app in the folder is not 9.9.9"
codesign --verify --strict "$W/Apps/Launcher.app" && ok "swap: the new app passes codesign" || bad "swap: the new app fails codesign"
runcase failed 1
chflags nouchg "$W/Apps/Launcher.app"
[ "$(version "$W/Apps/Launcher.app")" = "$(version "$APP")" ] && ok "failed: the old app is still in place and reopened" || bad "failed: the folder does not hold the old app"
[ -n "$OUT" ] && cp "$W/swap.log" "$W/failed.log" "$OUT/" 2>/dev/null
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
exit $((fails > 0))
