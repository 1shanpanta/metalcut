#!/usr/bin/env bash
set -euo pipefail

BIN="./bin/metalcut"
PLAN="./demo-assets/demo-plan.json"
OUT_DIR="./out"
mkdir -p "$OUT_DIR"

if [ ! -x "$BIN" ]; then
  echo "Building $BIN..."
  make build
fi
if [ ! -f "$PLAN" ]; then
  echo "Generating demo assets..."
  make assets
fi

echo "=== 1-stream benchmark (5 min / 9,000 frames @ 1920x1080 30fps) ==="
"$BIN" "$PLAN" "$OUT_DIR/demo-1stream.mp4"

echo ""
echo "=== 2-stream parallel benchmark (2x 4,500 frames) ==="
t0=$(python3 -c 'import time; print(time.monotonic())')
"$BIN" "$PLAN" "$OUT_DIR/chunk-0.mp4" --frames 0-4499 --quiet &
p1=$!
"$BIN" "$PLAN" "$OUT_DIR/chunk-1.mp4" --frames 4500-8999 --quiet &
p2=$!
wait "$p1" "$p2"
if command -v ffmpeg >/dev/null 2>&1; then
  printf "file '%s'\nfile '%s'\n" "$(pwd)/$OUT_DIR/chunk-0.mp4" "$(pwd)/$OUT_DIR/chunk-1.mp4" > "$OUT_DIR/concat.txt"
  ffmpeg -y -v error -f concat -safe 0 -i "$OUT_DIR/concat.txt" -c copy "$OUT_DIR/demo-2stream.mp4"
  rm -f "$OUT_DIR/chunk-0.mp4" "$OUT_DIR/chunk-1.mp4" "$OUT_DIR/concat.txt"
fi
t1=$(python3 -c 'import time; print(time.monotonic())')
python3 - "$t0" "$t1" <<'PY'
import sys
dt = float(sys.argv[2]) - float(sys.argv[1])
print(f"2-stream total (incl. concat): 9000 frames in {dt:.2f}s ({9000.0/dt:.1f} fps)")
PY
