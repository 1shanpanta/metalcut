# Timeline Format and CLI

## CLI usage

```sh
./bin/metalcut <timeline.json> <output.mp4> [--frames START-END] [--quiet]
```

- `<timeline.json>`: path to the declarative timeline file. Relative image paths inside the JSON are resolved relative to the directory containing `<timeline.json>`.
- `<output.mp4>`: destination MP4 file (parent directories are created automatically).
- `--frames START-END`: inclusive 0-based frame range to render (for example `--frames 0-4499`). Output timestamps always start at `0` so chunks can be concatenated losslessly.
- `--quiet`: suppresses progress output.

## JSON schema

```json
{
  "fps": 30,
  "width": 1920,
  "height": 1080,
  "duration": 300.0,
  "bitrateMbps": 8.0,
  "shots": [
    {
      "image": "slides/slide-01.png",
      "start": 0.0,
      "end": 5.0,
      "motion": "scroll-down",
      "fullFrame": false,
      "crop": null,
      "fadeFrames": 0
    }
  ]
}
```

### Top-level fields

| Field | Type | Required | Notes |
|---|---|---|---|
| `fps` | `int` | yes | Output frame rate (e.g. `30` or `60`). |
| `width` | `int` | yes | Output width in pixels (e.g. `1920`). |
| `height` | `int` | yes | Output height in pixels (e.g. `1080`). |
| `duration` | `number` | yes | Total duration in seconds (`ceil(duration * fps)` frames). |
| `bitrateMbps` | `number` | no | Target H.264 average bitrate in Mbps (default `8.0`). |
| `shots` | `Shot[]` | yes | Ordered list of shots. |

### Shot fields

| Field | Type | Required | Notes |
|---|---|---|---|
| `image` | `string` | yes | Absolute path or path relative to `timeline.json`. Supports PNG, JPEG, WebP, HEIC (anything `CGImageSource` decodes). |
| `start` | `number` | yes | Start time in seconds. |
| `end` | `number` | yes | End time in seconds. |
| `motion` | `string` | no | Default `"scroll-down"`. See [shader-and-camera.md](shader-and-camera.md). |
| `fullFrame` | `bool` | no | Default `false` (centered column over blurred backdrop). |
| `crop` | `[x, y, w, h]` | no | Normalized crop rectangle in `0..1`. Forces `"still"` motion. |
| `fadeFrames` | `int` | no | Crossfade duration in frames from the previous shot (default `0`, hard cut). |

## Chunked rendering and muxing audio

`metalcut` outputs video-only H.264 MP4 files (`BT.709`, High profile). To join chunks or attach an audio track without re-encoding video:

```sh
# Lossless chunk concat
printf "file '%s'\nfile '%s'\n" "$(pwd)/out/chunk-0.mp4" "$(pwd)/out/chunk-1.mp4" > out/concat.txt
ffmpeg -y -f concat -safe 0 -i out/concat.txt -c copy out/video.mp4

# Mux audio track without re-encoding video
ffmpeg -y -i out/video.mp4 -i audio.wav -c:v copy -c:a aac -b:a 192k -shortest out/final.mp4
```
