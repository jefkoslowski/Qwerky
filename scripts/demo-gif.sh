#!/bin/sh
# Records the README demo (docs/brand/demo.gif): the real panel is driven through its own key dispatch over throwaway data folders,
# the screen region it uses is recorded with screencapture, and the frames are packed with gifski (installed with cargo into a throwaway folder).
# It takes over the screen and keyboard focus for about 30 seconds and needs Screen Recording permission for your terminal; run it again if it loses focus.
# gifski runs with --extra: on the dark gradient the faster mode leaves ghosts of earlier frames.
# Needs the proof build: QWERKY_PROOFS=1 scripts/build.sh.  Use --dry to play the script without recording.
set -eu
cd "$(dirname "$0")/.."
APP=build/Qwerky.app/Contents/MacOS/Qwerky
[ -x "$APP" ] || { echo "run QWERKY_PROOFS=1 scripts/build.sh first" >&2; exit 1; }
env -u QWERKY_DATA_DIR -u LAUNCHER_DATA_DIR "$APP" --demo-proof /dev/null 2>&1 | grep -q "need QWERKY_INDEX_DIRS" || { echo "build/Qwerky.app was built without proofs; run QWERKY_PROOFS=1 scripts/build.sh" >&2; exit 1; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/data" "$W/log" "$W/files/Documents" "$W/frames"
# A real, tiny PDF so Preview has something to open.
cat > "$W/files/Documents/Q3 report.pdf" <<'PDF'
%PDF-1.1
1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj
4 0 obj<</Length 56>>stream
BT /F1 24 Tf 40 100 Td (Q3 report) Tj ET
endstream
endobj
5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj
trailer<</Root 1 0 R/Size 6>>
%%EOF
PDF
OUT=docs/brand/demo.gif
if [ "${1:-}" = "--dry" ]; then
  QWERKY_DATA_DIR="$W/data" QWERKY_INDEX_DIRS="$W/files" QWERKY_LOG_DIR="$W/log" "$APP" --demo-proof "$W"
  exit 0
fi
GIFSKI=${GIFSKI:-$(command -v gifski || true)}
if [ -z "$GIFSKI" ]; then
  cargo install gifski --root "$W/cargo" >/dev/null
  GIFSKI="$W/cargo/bin/gifski"
fi
QWERKY_DATA_DIR="$W/data" QWERKY_INDEX_DIRS="$W/files" QWERKY_LOG_DIR="$W/log" "$APP" --demo-proof "$W" --record | tee "$W/run.log"
START=$(sed -n 's/^DEMO_START //p' "$W/run.log")
[ -f "$W/raw.mov" ] || { echo "no recording was made; allow Screen Recording for this terminal" >&2; exit 1; }
# The recording starts a little before the script clock; the offset is read from the file's own creation time.
FPS=${DEMO_FPS:-15}
WIDTH=${DEMO_WIDTH:-800}
[ -z "${DEMO_KEEP:-}" ] || cp "$W/raw.mov" "$DEMO_KEEP"
swift scripts/demo-frames.swift "$W/raw.mov" "$W/frames" "${DEMO_LEAD:-1.5}" 20 "$FPS" "$WIDTH"
"$GIFSKI" --fps "$FPS" --width "$WIDTH" --quality 100 --extra -o "$OUT" "$W"/frames/*.png
SIZE=$(wc -c < "$OUT" | tr -d ' ')
echo "wrote $OUT: $SIZE bytes"
[ "$SIZE" -le 8388608 ] || { echo "over the 8 MB ceiling: lower DEMO_FPS to 12, then DEMO_WIDTH to 720 (never shorten the 20 s)" >&2; exit 1; }
