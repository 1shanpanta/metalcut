# Architecture

`metalcut` compiles to a single macOS Swift binary that turns a JSON timeline and image files into an H.264 MP4 using Apple's GPU (Metal) and hardware video encoder (VideoToolbox).

## Why it is fast

Browser-based programmatic video renderers run headless Chromium instances, lay out HTML/CSS on every frame, recompute CSS filters per frame, read pixels back across IPC, and encode video on CPU (`libx264`).

`metalcut` removes every one of those steps:

```mermaid
flowchart TB
    subgraph CPU["CPU (minimal work)"]
        json["Parse timeline.json"]
        prefetch["Async background prefetch<br/>(next 2 images)"]
        cg["CGImageSource decode<br/>(once per image)"]
        geo["Per-frame camera math<br/>(pure float uniforms)"]
    end

    subgraph GPU["Apple Silicon GPU (Metal)"]
        lru["Streaming LRU TextureCache<br/>(8 slots in unified memory)"]
        mps["MPSImageGaussianBlur<br/>(once per image, cached)"]
        fs["Single fullscreen fragment shader<br/>backdrop + shadow + pan/zoom + fade"]
    end

    subgraph MediaEngine["Apple Media Engine (VideoToolbox)"]
        pool["IOSurface CVPixelBufferPool<br/>(zero-copy shared memory)"]
        vt["AVAssetWriter H.264 High<br/>BT.709 hardware encoder"]
        mp4["output.mp4"]
    end

    json --> prefetch --> cg --> lru
    lru --> mps
    lru --> fs
    mps --> fs
    geo --> fs
    fs --> pool --> vt --> mp4
```

## Key design choices

### 1. Blur once per image, not once per frame
In a 5-second shot at 30 fps (150 frames), the blurred backdrop behind a column image never changes. When `TextureCache` decodes an image, it downscales it to at most `256px` and runs `MPSImageGaussianBlur` on the GPU once. Every frame in that shot samples that cached blur texture directly.

### 2. One fullscreen draw call per frame
Instead of multiple render passes or layer trees, `fs_main` runs as a single 3-vertex fullscreen triangle:
- Samples the cached blurred backdrop (`object-fit: cover` scaled by `1.15`, brightness `0.68`, saturation `0.85`).
- Computes an analytic distance-field drop shadow around the transformed foreground rectangle.
- Samples the foreground image with bilinear filtering inside its exact transformed screen rect and crop UV window.
- Blends the previous shot over the current shot during optional crossfade frames (`fadeFrames`).

### 3. Zero-copy GPU to hardware encoder
`AVAssetWriterInputPixelBufferAdaptor` allocates a `CVPixelBufferPool` with `kCVPixelBufferMetalCompatibilityKey: true` and `IOSurface` backing. `CVMetalTextureCacheCreateTextureFromImage` wraps each `CVPixelBuffer` directly as a Metal render target.

Because Apple Silicon uses unified memory, the GPU renders straight into the exact buffer that VideoToolbox reads. Zero `glReadPixels`, zero CPU color conversion, zero `ffmpeg` stdin pipe.

### 4. Bounded memory via streaming LRU + prefetch
Long timelines can reference thousands of images. `TextureCache` caps resident textures at `8` entries and prefetches the next `2` images on a background `DispatchQueue` when a shot boundary approaches. Peak RSS stays around `~240 MB` regardless of video length.

### 5. Pipelined backpressure
A `DispatchSemaphore(value: 6)` caps in-flight frames between the Metal command queue and a serial `encodeQueue`. The GPU renders frame `N+1` while VideoToolbox encodes frame `N`, keeping the hardware Media Engine fed without letting memory grow unbounded.

## Hardware scaling

Metal compositing for a single 1080p frame takes under `0.5 ms` (`2,000+ fps` theoretical). Real wall-clock throughput is bounded by the hardware H.264 encoder:
- **M-series Base / Pro chips (1 encode engine):** one `metalcut` process saturates the encoder at `~280 fps` (`1080p`).
- **M-series Max / Ultra chips (2 encode engines):** splitting a timeline into two `--frames START-END` processes and concatenating with `ffmpeg -f concat -c copy` scales across both engines.
