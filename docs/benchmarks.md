# Benchmarks

All comparison numbers were measured on the same machine (**Apple M5 Pro**, macOS, 64 GB unified memory) against the exact same 60-second workload:
- `1920x1080`, `30 fps`, `1,800` frames (`12` shots, 5 seconds each)
- Mix of centered-column shots (blurred cover backdrop + drop shadow + vertical scroll/zoom) and full-frame shots (horizontal pan/zoom)
- BT.709 H.264 output

## 60-second head-to-head (1,800 frames)

| Renderer | Pipeline | Wall time | Throughput | vs Remotion | vs ffmpeg |
|---|---|---:|---:|---:|---:|
| Remotion `4.0.545` (`--concurrency=8`) | 8x headless Chromium + React + CSS `blur(48px)` + `libx264` | `52.62 s` | `34.2 fps` | `1.0x` | `0.4x` |
| `ffmpeg` (`h264_videotoolbox`) | CPU `boxblur`/`scale`/`overlay` + GPU VideoToolbox (`8M`, High) | `21.66 s` | `83.1 fps` | `2.4x` | `1.0x` |
| `ffmpeg` (`libx264`) | CPU `boxblur`/`scale`/`overlay` + CPU `libx264` (`veryfast`, CRF 20) | `21.18 s` | `85.0 fps` | `2.5x` | `1.0x` |
| **`metalcut` (1 stream)** | Metal GPU + cached `MPSImageGaussianBlur` + zero-copy VideoToolbox | **`6.77 s`** | **`266.0 fps`** | **`7.8x`** | **`3.2x`** |

### Why `ffmpeg` with `h264_videotoolbox` is still 3.2x slower

Even when `ffmpeg` offloads final H.264 encoding to Apple's VideoToolbox, its filter graph (`boxblur`, `scale`, `overlay`) still runs on the CPU per frame and copies raw 1080p buffers into the encoder. Notice `ffmpeg` with `h264_videotoolbox` (`83.1 fps`) and `ffmpeg` with `libx264 veryfast` (`85.0 fps`) hit the exact same ceiling because the CPU filter graph is the bottleneck.

`metalcut` computes the Gaussian blur **once per image** on the GPU (`MPSImageGaussianBlur`), composites the whole frame in one Metal fragment shader, and hands the `IOSurface`-backed `CVPixelBuffer` zero-copy straight to VideoToolbox (`0.76 s` total CPU user time for 1,800 frames; `156 MB` peak RSS).

## 5-minute sustained run (9,000 frames)

Measured on the same Apple M5 Pro (`60` shots across `40` images, `1920x1080`, `30 fps`, `BT.709` H.264 High):

| Mode | Wall time | Throughput | Peak RAM | Output size |
|---|---:|---:|---:|---:|
| 1 stream (`make demo`) | `32.46 s` | `277.3 fps` | `241 MB` | `155.9 MB` (`4.36 Mbps`) |
| 2 parallel chunks (`make bench`) | `32.52 s` | `276.8 fps` | `~480 MB` | `9,000` frames |

One stream saturates 100% of the single hardware encode engine on an M-series Pro chip (`~280 fps`). On Max or Ultra chips with dual Media Engines, `--frames START-END` chunking scales across both encoders.

## Reproducing locally

```sh
# 1-stream vs ffmpeg (h264_videotoolbox and libx264) on identical 60s / 1,800-frame plan
make compare

# Optional: run the standalone Remotion 4.x baseline on the same 60s slides
./scripts/compare-remotion/run.sh

# 5-minute (9,000-frame) sustained 1-stream vs 2-stream benchmark
make bench
```
