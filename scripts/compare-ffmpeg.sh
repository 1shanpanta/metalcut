#!/usr/bin/env bash
set -euo pipefail

# Apples-to-apples 60-second (1,800-frame, 12-shot, 1920x1080 30fps) benchmark:
#   1. metalcut (Metal GPU + MPS blur + zero-copy VideoToolbox H.264)
#   2. ffmpeg filter_complex + h264_videotoolbox (CPU filter + GPU encode)
#   3. ffmpeg filter_complex + libx264 (CPU filter + CPU encode)

BIN="./bin/metalcut"
PLAN="./demo-assets/demo-plan.json"
OUT="./out/compare"
mkdir -p "$OUT"

if [ ! -x "$BIN" ]; then make build; fi
if [ ! -f "$PLAN" ]; then make assets; fi

# Extract a 60-second (12-shot, 1,800-frame) subset plan
python3 - "$PLAN" "$OUT/plan-60s.json" <<'PY'
import json, sys, pathlib
src = json.loads(pathlib.Path(sys.argv[1]).read_text())
base = pathlib.Path(sys.argv[1]).resolve().parent
shots = []
for s in src["shots"]:
    if s["start"] >= 60.0:
        break
    ns = dict(s)
    ns["end"] = min(60.0, s["end"])
    ns["image"] = str((base / s["image"]).resolve())
    ns["fadeFrames"] = 0
    shots.append(ns)
out = dict(src, duration=60.0, shots=shots)
pathlib.Path(sys.argv[2]).write_text(json.dumps(out, indent=2))
print(f"Prepared 60s plan: {len(shots)} shots, 1800 frames @ {out['width']}x{out['height']} {out['fps']}fps")
PY

echo ""
echo "=== 1) metalcut (Metal + MPS blur + zero-copy VideoToolbox) ==="
/usr/bin/time -l "$BIN" "$OUT/plan-60s.json" "$OUT/metalcut-60s.mp4" 2>&1 | grep -E "Done:|real|maximum resident"

# Build an equivalent ffmpeg filter graph per shot (blurred cover backdrop + scaled centered foreground + linear pan/zoom),
# then concat losslessly, so each shot matches metalcut's visual workload.
run_ffmpeg_bench() {
  local label="$1"
  local encoder="$2"
  local enc_args="$3"
  local out_mp4="$4"

  echo ""
  echo "=== $label ==="
  python3 - "$OUT/plan-60s.json" "$OUT" "$encoder" "$enc_args" "$out_mp4" <<'PY'
import json, subprocess, sys, time, pathlib, shlex

plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
out_dir = pathlib.Path(sys.argv[2])
encoder = sys.argv[3]
enc_args = shlex.split(sys.argv[4])
out_mp4 = sys.argv[5]
fps = plan["fps"]
W, H = plan["width"], plan["height"]

t0 = time.monotonic()
parts = []
for i, s in enumerate(plan["shots"]):
    dur = s["end"] - s["start"]
    frames = int(round(dur * fps))
    img = s["image"]
    part = out_dir / f"ff_{encoder}_{i:02d}.mp4"
    parts.append(part)
    # Match column + blurred backdrop vs fullFrame pan/zoom
    if s.get("fullFrame"):
        vf = (
            f"scale={W+220}:{H}:force_original_aspect_ratio=increase,"
            f"crop={W}:{H}:x='(in_w-{W})*n/{max(1,frames-1)}':y='(in_h-{H})/2',setsar=1"
        )
        cmd = [
            "ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", str(fps),
            "-t", f"{dur:.3f}", "-i", img,
            "-vf", vf, "-c:v", encoder, *enc_args, "-pix_fmt", "yuv420p", str(part)
        ]
    else:
        fc = (
            f"[0:v]scale={W}:{H}:force_original_aspect_ratio=increase,crop={W}:{H},"
            f"boxblur=24:2,eq=brightness=-0.12:saturation=0.85[bg];"
            f"[0:v]scale=860:-2[fg];"
            f"[bg][fg]overlay=(W-w)/2:'-min(max(0,h-H),220)*t/{dur:.3f}',setsar=1[v]"
        )
        cmd = [
            "ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", str(fps),
            "-t", f"{dur:.3f}", "-i", img,
            "-filter_complex", fc, "-map", "[v]",
            "-c:v", encoder, *enc_args, "-pix_fmt", "yuv420p", str(part)
        ]
    subprocess.run(cmd, check=True)

concat_txt = out_dir / f"concat_{encoder}.txt"
concat_txt.write_text("".join(f"file '{p.resolve()}'\n" for p in parts))
subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(concat_txt), "-c", "copy", out_mp4], check=True)
dt = time.monotonic() - t0
for p in parts:
    p.unlink(missing_ok=True)
concat_txt.unlink(missing_ok=True)
mb = pathlib.Path(out_mp4).stat().st_size / (1024 * 1024)
print(f"Done ({encoder}): 1800 frames in {dt:.2f}s ({1800.0/dt:.1f} fps) | {mb:.1f} MB -> {out_mp4}")
PY
}

if command -v ffmpeg >/dev/null 2>&1; then
  run_ffmpeg_bench "2) ffmpeg filter_complex + h264_videotoolbox (CPU filter, GPU encode)" "h264_videotoolbox" "-b:v 8M -profile:v high" "$OUT/ffmpeg-vt-60s.mp4"
  run_ffmpeg_bench "3) ffmpeg filter_complex + libx264 (CPU filter, CPU encode, preset=veryfast)" "libx264" "-preset veryfast -crf 20" "$OUT/ffmpeg-x264-60s.mp4"
else
  echo "ffmpeg not found; skipping ffmpeg rows."
fi
