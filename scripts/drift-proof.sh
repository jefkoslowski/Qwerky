#!/bin/sh
# Runs `Qwerky --drift-proof` over scratch data and index folders (never the real ones), once with animations on and once with them off.
# The index holds empty files with the long names of a downloaded archive: a result title longer than the panel is what made it widen.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
D="$T/index/twitter-archive/data/tweets_media"
mkdir -p "$T/data" "$D" "$T/out"
for n in periscope-account-information.js periscope-ban-information.js ondemand.i18n.vi-js.a4a476812c8f8311dab4.js saved-search.js message-event.js tweet-headers.js; do : > "$T/index/twitter-archive/data/$n"; done
for n in spinner-rosetta-blue-14x14@2x.28c43.gif 1252325928065216515-ITe9_s9aLfMN8eq6.mp4 1602851827699048452-xxmzmoiWmygP487QVAGm8x8Q4SkGbNVWhA2HGPmSuf8zzcrkel.mp4 2110462606168163392-w8-XTYpH-Uaufi6PA.mp4; do : > "$D/$n"; done
L="$T/index/long-names"
mkdir -p "$L/exports/renders" "$L/Backups/Browser Profiles/Production Snapshots/December 2026" "$L/Archives/2026/Engineering Reviews/Quarterly Architecture Documents/Final Approved Copies" "$L/Shared Documents/Operations/Infrastructure Migration/Milestone Schedules/North America Region"
: > "$L/exports/renders/Safari_Exported_Photographic_Reference_Artwork_HighResolution_Final_v2.png"
: > "$L/Backups/Browser Profiles/Production Snapshots/December 2026/Safari Bookmarks Backup and Cross-Device Sync Audit Report - Production Snapshot 20261206.json"
: > "$L/Archives/2026/Engineering Reviews/Quarterly Architecture Documents/Final Approved Copies/Safety and Reliability Handbook - Quarterly Architecture Review Notes (2026).pdf"
: > "$L/Shared Documents/Operations/Infrastructure Migration/Milestone Schedules/North America Region/Safeguard Proposal for Infrastructure Migration - Detailed Cost Breakdown and Milestone Schedule - North America Region Operations.pdf"
mkdir -p "$L/Workspaces/Client Projects/Multi Region Infrastructure/Archive/Safehouse_Long_Folder_Name_With_Trailing_Chevron_Indicator_For_Browsing_Check"
printf '%s\n' 'hotkey_key_code = 80' 'hotkey_modifiers = ["control", "option"]' 'show_menu_icon = false' 'show_dock_icon = false' 'panel_size = "regular"' 'appear_on = "main"' 'default_mode = "search"' 'learn_from_use = false' 'clipboard_history = false' 'check_for_updates = false' 'theme = "liquid-dark"' > "$T/data/config.toml"
BIN=build/Qwerky.app/Contents/MacOS/Qwerky
# A release-style build has no proof modes and would just open the panel and wait.
nm "$BIN" 2>/dev/null | grep -q "runDriftProof" || { echo "build the app with the proof modes first: QWERKY_PROOFS=1 scripts/build.sh" >&2; exit 2; }
rc=0
for anim in on off; do
  echo "== animations $anim"
  QWERKY_DATA_DIR="$T/data" QWERKY_INDEX_DIRS="$T/index" QWERKY_LOG_DIR="$T/logs" DRIFT_ANIM=$anim "$BIN" --drift-proof "$T/out" || rc=1
done
exit $rc
