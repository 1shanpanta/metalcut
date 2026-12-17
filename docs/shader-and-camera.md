# Shader and Camera Math

Every shot's motion and framing is computed per frame in `computeGeometry` (`src/metalcut.swift`) and passed to the Metal fragment shader as one compact `FrameUniforms` struct.

## Layout modes

`metalcut` supports two framing modes per shot:

- **Column mode (`fullFrame: false`, default):** places the image in a centered `860 px` column over a blurred copy of itself with a soft drop shadow (`65 px` falloff, `0.50` peak alpha). If the image is shorter than the frame height (plus scroll travel when scrolling), its width scales up to `1.6x` to cover the vertical span.
- **Full-frame mode (`fullFrame: true`):** skips the blurred backdrop and shadow, scaling the image to fill the entire `1920x1080` frame (up to `3.0x` fit) and panning sideways when horizontal motion is requested.

## Camera motions

All motion is linear from `t = 0.0` (first frame of shot) to `t = 1.0` (last frame of shot), with `travelPx = 220`:

| `motion` | Column mode (`fullFrame: false`) | Full-frame mode (`fullFrame: true`) |
|---|---|---|
| `scroll-down` | Scrolls vertically downward by up to `220 px` | Pans left-to-right by up to `220 px` |
| `scroll-up` | Scrolls vertically upward by up to `220 px` | Pans right-to-left by up to `220 px` |
| `pan-left` | Static | Pans right-to-left by up to `220 px` |
| `pan-right` | Static | Pans left-to-right by up to `220 px` |
| `zoom-in` | Linear scale `1.00 -> 1.10` around frame center | Linear scale `1.00 -> 1.10` around frame center |
| `zoom-out` | Linear scale `1.08 -> 1.00` around frame center | Linear scale `1.08 -> 1.00` around frame center |
| `still` | Static | Static |

When `crop` is present (`[x, y, w, h]` in normalized `0..1` coordinates), motion is forced to `still` so the camera never pushes the cropped region past the screen edge.

## Fragment shader pipeline

For each output pixel `px = in.uv * frameSize`:

1. **Backdrop (column mode only):** computes aspect-fill UVs (`object-fit: cover`), applies `1.15x` zoom to hide blur edges, samples `blurTex`, and applies brightness (`0.68`) and saturation (`0.85`) adjustment.
2. **Analytic box shadow (column mode only):** calculates signed Euclidean distance outside `panelOrigin .. panelOrigin + panelSize` and darkens the backdrop with `0.50 * exp(-d^2 / (2 * 24^2))`.
3. **Foreground:** maps `px` into normalized local coordinates `rel = (px - panelOrigin) / panelSize`. Inside `[0, 1]^2`, remaps into `uvOrigin + rel * uvSize` and samples `panelTex`.
4. **Crossfade:** when `hasPrev == 1` and `alpha < 1.0`, evaluates the previous shot with its own geometry and textures and mixes `mix(prev, cur, alpha)`.
