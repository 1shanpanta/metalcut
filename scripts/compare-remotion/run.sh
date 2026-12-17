#!/usr/bin/env bash
set -euo pipefail

# Standalone Remotion 4.x baseline for the exact same 60s (1,800-frame) demo-assets slides.
# Kept isolated under scripts/compare-remotion/ so metalcut itself stays zero-dependency.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$ROOT/scripts/compare-remotion"

if [ ! -d "$ROOT/demo-assets/slides" ]; then
  (cd "$ROOT" && make assets)
fi

mkdir -p "$DIR/public" "$ROOT/out/compare"
ln -sfn "$ROOT/demo-assets/slides" "$DIR/public/slides"

cd "$DIR"
if [ ! -d node_modules ]; then
  npm install
fi

t0=$(python3 -c 'import time; print(time.monotonic())')
./node_modules/.bin/remotion render src/index.ts Bench60s "$ROOT/out/compare/remotion-60s.mp4" \
  --concurrency=8 --color-space=bt709 --log=error
t1=$(python3 -c 'import time; print(time.monotonic())')
python3 - "$t0" "$t1" "$ROOT/out/compare/remotion-60s.mp4" <<'PY'
import sys, pathlib
dt = float(sys.argv[2]) - float(sys.argv[1])
mb = pathlib.Path(sys.argv[3]).stat().st_size / (1024 * 1024)
print(f"Done (Remotion, concurrency=8): 1800 frames in {dt:.2f}s ({1800.0/dt:.1f} fps) | {mb:.1f} MB")
PY
