#!/bin/sh
# Needs a build with the proof modes (QWERKY_PROOFS=1 scripts/build.sh). Runs `Qwerky --index-cache-proof` twice over scratch data and index folders (never the real ones). Between the launches, with the app not running, a file is
# deleted and another added: the second launch must find the saved names at once and learn both changes from the FSEvents replay, without reading the folder in full.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/data" "$T/index/Downloads/Viagem" "$T/logs"
: > "$T/index/Downloads/Viagem/foto-praia.png"
: > "$T/index/Downloads/relatorio-anual.pdf"
printf '%s\n' 'show_menu_icon = false' 'show_dock_icon = false' 'check_for_updates = false' > "$T/data/config.toml"
BIN=build/Qwerky.app/Contents/MacOS/Qwerky
nm "$BIN" 2>/dev/null | grep -q "runIndexCacheProof" || { echo "build the app with the proof modes first: QWERKY_PROOFS=1 scripts/build.sh" >&2; exit 2; }
run() { QWERKY_DATA_DIR="$T/data" QWERKY_INDEX_DIRS="$T/index/Downloads" QWERKY_LOG_DIR="$T/logs" "$BIN" --index-cache-proof "$1"; }
[ ! -e "$T/data/index" ] || { echo "FAIL a saved index exists before the first launch"; exit 1; }
echo "== first launch (no saved index)"
run first
rm -r "$T/index/Downloads/Viagem"
: > "$T/index/Downloads/novo-contrato.pdf"
# FSEvents batches for half a second before it reports; the second launch must replay events from the saved id, so they must have been journaled.
sleep 2
echo "== second launch (the folder changed while the app was closed)"
run second
