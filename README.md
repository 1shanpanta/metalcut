# metalcut

Native macOS programmatic video renderer built directly on Metal, Metal Performance Shaders, and Apple VideoToolbox. Renders a 5-minute 1080p 30fps video (9,000 frames) from a declarative JSON timeline in ~32 seconds (~277 fps) using ~240 MB of RAM, with zero Node.js, zero Chromium, and zero third-party packages.

## Why

Browser-based programmatic video renderers (like Remotion) work well for short HTML/CSS animations, but for long image-driven timelines (documentaries, slideshows, visual explainers) they spend almost all of their time running headless Chromium instances, recalculating CSS filters on every frame, copying frames across IPC, and encoding on CPU with `libx264`.

`metalcut` compiles to one native Swift binary that keeps the whole frame pipeline on Apple Silicon unified memory:

```mermaid
flowchart LR
    plan["timeline.json + images"] --> decode["CGImageSource<br/>streaming LRU (8 slots)"]
    decode --> blur["MPSImageGaussianBlur<br/>once per image"]
    decode --> shader["Metal fragment shader<br/>backdrop + shadow + pan/zoom + fade"]
    blur --> shader
    shader --> iosurf["Zero-copy IOSurface<br/>CVPixelBuffer"]
    iosurf --> vt["VideoToolbox H.264<br/>hardware Media Engine"]
    vt --> mp4["output.mp4 (BT.709)"]
```

- **Blur once, not per frame:** each image's blurred backdrop is generated once on the GPU with `MPSImageGaussianBlur` and cached with the texture.
- **One GPU draw call per frame:** a single Metal fragment shader composites the blurred backdrop, analytic drop shadow, linear pan/zoom/crop transform, and optional crossfade dissolve directly into an `IOSurface`-backed `CVPixelBuffer`.
- **Zero-copy hardware encode:** `AVAssetWriter` reads the same `CVPixelBuffer` on Apple's VideoToolbox Media Engine with no CPU pixel readback.
- **Flat memory footprint:** an 8-image streaming LRU texture cache with background prefetch keeps RAM flat even on timelines with thousands of images.

### Per-frame execution loop

```mermaid
sequenceDiagram
    participant CPU as Main Loop (CPU)
    participant BG as Prefetch Queue
    participant GPU as Metal GPU
    participant VT as VideoToolbox (Media Engine)

    CPU->>BG: Shot boundary -> prefetch next 2 images
    BG-->>GPU: Decode + MPSImageGaussianBlur (once)
    CPU->>GPU: Encode 1 fullscreen shader into IOSurface CVPixelBuffer
    GPU-->>VT: Completion handler hands same CVPixelBuffer (zero-copy)
    Note over CPU,GPU: Up to 6 frames in flight via semaphore backpressure
    VT->>VT: Hardware H.264 High (BT.709) -> MP4
```

## Docs

- [docs/architecture.md](docs/architecture.md): pipeline design, zero-copy `IOSurface` flow, LRU cache, and hardware scaling.
- [docs/shader-and-camera.md](docs/shader-and-camera.md): layout modes, camera motion math, analytic shadow, and crossfade shader.
- [docs/timeline-format.md](docs/timeline-format.md): JSON schema, CLI flags, chunked rendering, and lossless `ffmpeg` audio muxing.

## Measured Benchmark

Measured on Apple M5 Pro (`1920x1080`, `30 fps`, `BT.709`, H.264 High profile, 60 shots across 40 procedural slides, 9,000 frames = 5 minutes of video):

| Mode | Wall time | Throughput | Peak RAM | Output |
|---|---:|---:|---:|---:|
| 1 stream (`make demo`) | `32.46 s` | `277.3 fps` | `241 MB` | `155.9 MB` (`4.36 Mbps`) |
| 2 parallel chunks (`make bench`) | `32.52 s` | `276.8 fps` | `~480 MB` | `9,000` frames |

One stream already saturates 100% of the single hardware video encode engine on an M-series Pro chip (`~280 fps`). On Max or Ultra chips with dual Media Engines, `--frames START-END` chunking scales across both encoders.

## Requirements

- macOS on Apple Silicon with Xcode Command Line Tools (`swiftc`).
- Optional: `ffmpeg` only if running the 2-stream concat benchmark (`make bench`).

## Quickstart

```sh
# Build, generate 40 procedural slides + a 5-minute JSON timeline, and render out/demo-5min.mp4
make demo

# Run 1-stream vs 2-stream parallel benchmark
make bench
```

Render your own timeline:

```sh
make build
./bin/metalcut path/to/timeline.json out/video.mp4
./bin/metalcut path/to/timeline.json out/chunk-0.mp4 --frames 0-4499
```

## Timeline Format

```json
{
  "fps": 30,
  "width": 1920,
  "height": 1080,
  "duration": 15.0,
  "bitrateMbps": 8.0,
  "shots": [
    {
      "image": "slides/slide-01.png",
      "start": 0.0,
      "end": 5.0,
      "motion": "scroll-down",
      "fullFrame": false,
      "fadeFrames": 0
    },
    {
      "image": "slides/slide-02.png",
      "start": 5.0,
      "end": 10.0,
      "motion": "zoom-in",
      "fullFrame": true,
      "fadeFrames": 8
    }
  ]
}
```

Supported `motion` values: `"scroll-down"`, `"scroll-up"`, `"zoom-in"`, `"zoom-out"`, `"pan-left"`, `"pan-right"`, `"still"`. Optional `"crop": [x, y, w, h]` uses normalized coordinates (`0..1`).

## License

MIT
