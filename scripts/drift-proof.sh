#!/bin/sh
# Runs `Launcher --drift-proof` over scratch data and index folders (never the real ones), once with animations on and once with them off.
# The index holds empty files with the long names of a downloaded archive: a result title longer than the panel is what made it widen.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
D="$T/index/twitter-archive/data/tweets_media"
mkdir -p "$T/data" "$D" "$T/out"
for n in periscope-account-information.js periscope-ban-information.js ondemand.i18n.vi-js.a4a476812c8f8311dab4.js saved-search.js message-event.js tweet-headers.js; do : > "$T/index/twitter-archive/data/$n"; done
for n in spinner-rosetta-blue-14x14@2x.28c43.gif 1252325928065216515-ITe9_s9aLfMN8eq6.mp4 1602851827699048452-xxmzmoiWmygP487QVAGm8x8Q4SkGbNVWhA2HGPmSuf8zzcrkel.mp4 2110462606168163392-w8-XTYpH-Uaufi6PA.mp4; do : > "$D/$n"; done
printf '%s\n' 'hotkey_key_code = 80' 'hotkey_modifiers = ["control", "option"]' 'show_menu_icon = false' 'show_dock_icon = false' 'panel_size = "regular"' 'appear_on = "main"' 'default_mode = "search"' 'learn_from_use = false' 'clipboard_history = false' 'check_for_updates = false' 'theme = "liquid-dark"' > "$T/data/config.toml"
BIN=build/Launcher.app/Contents/MacOS/Launcher
rc=0
for anim in on off; do
  echo "== animations $anim"
  LAUNCHER_DATA_DIR="$T/data" LAUNCHER_INDEX_DIRS="$T/index" LAUNCHER_LOG_DIR="$T/logs" DRIFT_ANIM=$anim "$BIN" --drift-proof "$T/out" || rc=1
done
exit $rc
