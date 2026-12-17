import Foundation
import Metal
import MetalPerformanceShaders
import CoreVideo
import CoreGraphics
import ImageIO
import AVFoundation

// MARK: - Timeline Schema

struct CropBox: Decodable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(Double.self)
        y = try c.decode(Double.self)
        w = try c.decode(Double.self)
        h = try c.decode(Double.self)
    }
}

struct ShotSpec: Decodable {
    let image: String
    let start: Double
    let end: Double
    let motion: String?       // "scroll-down" | "scroll-up" | "zoom-in" | "zoom-out" | "pan-left" | "pan-right" | "still"
    let fullFrame: Bool?      // true fills 16:9 frame; false uses centered column over blurred backdrop
    let crop: CropBox?
    let fadeFrames: Int?      // optional crossfade into this shot
}

struct TimelineSpec: Decodable {
    let fps: Int
    let width: Int
    let height: Int
    let duration: Double
    let bitrateMbps: Double?
    let shots: [ShotSpec]
}

// MARK: - GPU Uniforms & Shader

struct FrameUniforms {
    var frameSize: SIMD2<Float>
    var panelOrigin: SIMD2<Float>
    var panelSize: SIMD2<Float>
    var uvOrigin: SIMD2<Float>
    var uvSize: SIMD2<Float>
    var backdropSize: SIMD2<Float>
    var isWide: UInt32
    var hasPrev: UInt32
    var prevOrigin: SIMD2<Float>
    var prevSize: SIMD2<Float>
    var prevUvOrigin: SIMD2<Float>
    var prevUvSize: SIMD2<Float>
    var prevBackdropSize: SIMD2<Float>
    var prevIsWide: UInt32
    var alpha: Float
}

let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float2 frameSize;
    float2 panelOrigin;
    float2 panelSize;
    float2 uvOrigin;
    float2 uvSize;
    float2 backdropSize;
    uint isWide;
    uint hasPrev;
    float2 prevOrigin;
    float2 prevSize;
    float2 prevUvOrigin;
    float2 prevUvSize;
    float2 prevBackdropSize;
    uint prevIsWide;
    float alpha;
};

struct VSOut {
    float4 position [[position]];
    float2 uv;
};

vertex VSOut vs_main(uint vid [[vertex_id]]) {
    float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    VSOut o;
    o.position = float4(pos[vid], 0.0, 1.0);
    o.uv = float2((pos[vid].x + 1.0) * 0.5, (1.0 - pos[vid].y) * 0.5);
    return o;
}

float3 adjustTone(float3 c, float brightness, float sat) {
    c *= brightness;
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    return clamp(mix(float3(luma), c, sat), 0.0, 1.0);
}

float3 renderShot(
    float2 uv,
    float2 px,
    float2 frameSize,
    float2 panelOrigin,
    float2 panelSize,
    float2 uvOrigin,
    float2 uvSize,
    float2 backdropSize,
    uint isWide,
    texture2d<float> panelTex,
    texture2d<float> blurTex,
    sampler s
) {
    float3 col = float3(0.0);

    if (isWide == 0u) {
        float frameAspect = frameSize.x / frameSize.y;
        float imgAspect = backdropSize.x / max(1.0, backdropSize.y);
        float2 buv = (uv - 0.5) / 1.15;
        if (imgAspect > frameAspect) {
            buv.x *= frameAspect / imgAspect;
        } else {
            buv.y *= imgAspect / frameAspect;
        }
        buv += 0.5;
        col = adjustTone(blurTex.sample(s, buv).rgb, 0.68, 0.85);

        float2 halfSz = panelSize * 0.5;
        float2 center = panelOrigin + halfSz;
        float2 d = abs(px - center) - halfSz;
        float outsideDist = length(max(d, 0.0));
        if (outsideDist > 0.0 && outsideDist < 65.0) {
            float shadow = 0.50 * exp(-(outsideDist * outsideDist) / (2.0 * 24.0 * 24.0));
            col *= (1.0 - shadow);
        }
    }

    float2 rel = (px - panelOrigin) / panelSize;
    if (rel.x >= 0.0 && rel.x <= 1.0 && rel.y >= 0.0 && rel.y <= 1.0) {
        float2 puv = uvOrigin + rel * uvSize;
        float4 pcol = panelTex.sample(s, puv);
        col = mix(col, pcol.rgb, pcol.a);
    }

    return col;
}

fragment float4 fs_main(
    VSOut in [[stage_in]],
    constant FrameUniforms &u [[buffer(0)]],
    texture2d<float> panelTex [[texture(0)]],
    texture2d<float> blurTex [[texture(1)]],
    texture2d<float> prevPanelTex [[texture(2)]],
    texture2d<float> prevBlurTex [[texture(3)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 px = in.uv * u.frameSize;

    float3 cur = renderShot(
        in.uv, px, u.frameSize,
        u.panelOrigin, u.panelSize, u.uvOrigin, u.uvSize, u.backdropSize, u.isWide,
        panelTex, blurTex, s
    );

    if (u.hasPrev != 0u && u.alpha < 0.999) {
        float3 prev = renderShot(
            in.uv, px, u.frameSize,
            u.prevOrigin, u.prevSize, u.prevUvOrigin, u.prevUvSize, u.prevBackdropSize, u.prevIsWide,
            prevPanelTex, prevBlurTex, s
        );
        return float4(mix(prev, cur, u.alpha), 1.0);
    }

    return float4(cur, 1.0);
}
"""

// MARK: - Streaming LRU Texture Cache

struct LoadedImage {
    let tex: MTLTexture
    let blurTex: MTLTexture
    let width: Double
    let height: Double
}

final class TextureCache {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let maxEntries: Int
    private let lock = NSLock()
    private var entries: [String: LoadedImage] = [:]
    private var order: [String] = []
    private let prefetchQueue = DispatchQueue(label: "metalcut.prefetch", qos: .userInitiated)
    private var inFlight: Set<String> = []
    var loadCount: Int = 0

    init(device: MTLDevice, queue: MTLCommandQueue, maxEntries: Int = 8) {
        self.device = device
        self.queue = queue
        self.maxEntries = maxEntries
    }

    func prefetch(path: String) {
        lock.lock()
        let skip = entries[path] != nil || inFlight.contains(path)
        if !skip { inFlight.insert(path) }
        lock.unlock()
        if skip { return }

        prefetchQueue.async { [weak self] in
            guard let self = self else { return }
            let loaded = self.decodeAndBlur(path: path)
            self.lock.lock()
            self.inFlight.remove(path)
            if let img = loaded {
                self.insertLocked(path: path, img: img)
            }
            self.lock.unlock()
        }
    }

    func get(path: String) -> LoadedImage {
        lock.lock()
        if let hit = entries[path] {
            if let idx = order.firstIndex(of: path) {
                order.remove(at: idx)
                order.append(path)
            }
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let img = decodeAndBlur(path: path) else {
            fatalError("Failed to decode image: \(path)")
        }
        lock.lock()
        insertLocked(path: path, img: img)
        lock.unlock()
        return img
    }

    private func insertLocked(path: String, img: LoadedImage) {
        if entries[path] == nil {
            loadCount += 1
        }
        entries[path] = img
        if let idx = order.firstIndex(of: path) { order.remove(at: idx) }
        order.append(path)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    private func decodeAndBlur(path: String) -> LoadedImage? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let w = cgImg.width
        let h = cgImg.height
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: h * bytesPerRow)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &raw, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: cs, bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        raw.withUnsafeBytes { ptr in
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr.baseAddress!, bytesPerRow: bytesPerRow)
        }

        // Pre-blur backdrop once on GPU (downscale + MPS Gaussian blur)
        let bw = max(32, min(256, w / 3))
        let bh = max(32, min(256, h / 3))
        let smallDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: bw, height: bh, mipmapped: false)
        smallDesc.usage = [.shaderRead, .shaderWrite]
        guard let smallTex = device.makeTexture(descriptor: smallDesc),
              let blurTex = device.makeTexture(descriptor: smallDesc),
              let cb = queue.makeCommandBuffer() else {
            return LoadedImage(tex: tex, blurTex: tex, width: Double(w), height: Double(h))
        }
        let scaler = MPSImageBilinearScale(device: device)
        scaler.encode(commandBuffer: cb, sourceTexture: tex, destinationTexture: smallTex)
        let blur = MPSImageGaussianBlur(device: device, sigma: 8.0)
        blur.edgeMode = .clamp
        blur.encode(commandBuffer: cb, sourceTexture: smallTex, destinationTexture: blurTex)
        cb.commit()
        cb.waitUntilCompleted()

        return LoadedImage(tex: tex, blurTex: blurTex, width: Double(w), height: Double(h))
    }
}

// MARK: - Camera Geometry

struct ShotGeometry {
    let origin: SIMD2<Float>
    let size: SIMD2<Float>
    let uvOrigin: SIMD2<Float>
    let uvSize: SIMD2<Float>
    let backdropSize: SIMD2<Float>
    let isWide: UInt32
}

func computeGeometry(
    shot: ShotSpec,
    imgW: Double,
    imgH: Double,
    localFrame: Int,
    durationInFrames: Int,
    frameW: Double,
    frameH: Double
) -> ShotGeometry {
    let columnWidth = 860.0
    let travelPx = 220.0
    let zoomIn = 1.10
    let zoomOut = 1.08
    let maxFit = 1.6

    let motion = shot.crop != nil ? "still" : (shot.motion ?? "scroll-down")
    let wide = (shot.fullFrame == true) && (shot.crop == nil)

    let viewW = shot.crop != nil ? imgW * shot.crop!.w : imgW
    let viewH = shot.crop != nil ? imgH * shot.crop!.h : imgH

    let pans = wide && (motion == "pan-left" || motion == "pan-right" || motion == "scroll-down" || motion == "scroll-up")
    let scrolls = !wide && (motion == "scroll-down" || motion == "scroll-up")

    var width = wide ? frameW + (pans ? travelPx : 0.0) : columnWidth
    let need = scrolls ? frameH + travelPx : frameH
    let natural = (viewH * width) / max(1.0, viewW)
    if natural < need {
        width *= min(need / max(1.0, natural), wide ? 3.0 : maxFit)
    }

    let t = durationInFrames > 0 ? min(1.0, max(0.0, Double(localFrame) / Double(durationInFrames))) : 0.0
    let sideways = pans ? min(travelPx, width - frameW) : 0.0
    let panRight = (motion == "pan-right" || motion == "scroll-up")
    let fromX = panRight ? -sideways / 2.0 : sideways / 2.0
    let toX = panRight ? sideways / 2.0 : -sideways / 2.0
    let x = fromX + (toX - fromX) * t

    let shown = (viewH * width) / max(1.0, viewW)
    let room = max(0.0, shown - frameH)
    let travel = scrolls ? min(travelPx, room) : 0.0

    let startY = room > 0.0 ? (wide ? (room - travel) * 0.5 : 0.0) : 0.0
    let top = room > 0.0 ? 0.0 : (frameH - shown) / 2.0
    let scrollUp = (motion == "scroll-up")
    let fromY = scrollUp ? startY + travel : startY
    let toY = scrollUp ? startY : startY + travel
    let y = fromY + (toY - fromY) * t

    let fromScale = motion == "zoom-in" ? 1.0 : (motion == "zoom-out" ? zoomOut : 1.0)
    let toScale = motion == "zoom-in" ? zoomIn : 1.0
    let scale = fromScale + (toScale - fromScale) * t

    let originY = room > 0.0 ? startY + frameH * 0.5 : shown * 0.5
    let baseLeft = (frameW - width) * 0.5
    let anchorX = baseLeft + width * 0.5 + x
    let anchorY = top + originY - y

    let finalW = width * scale
    let finalH = shown * scale
    let finalLeft = anchorX - (width * 0.5) * scale
    let finalTop = anchorY - originY * scale

    let uvOrigin = shot.crop.map { SIMD2<Float>(Float($0.x), Float($0.y)) } ?? SIMD2<Float>(0, 0)
    let uvSize = shot.crop.map { SIMD2<Float>(Float($0.w), Float($0.h)) } ?? SIMD2<Float>(1, 1)

    return ShotGeometry(
        origin: SIMD2<Float>(Float(finalLeft), Float(finalTop)),
        size: SIMD2<Float>(Float(finalW), Float(finalH)),
        uvOrigin: uvOrigin,
        uvSize: uvSize,
        backdropSize: SIMD2<Float>(Float(imgW), Float(imgH)),
        isWide: wide ? 1 : 0
    )
}

func currentRSSMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kerr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return kerr == KERN_SUCCESS ? Double(info.resident_size) / (1024.0 * 1024.0) : 0.0
}

// MARK: - CLI Entrypoint

func parseArgs() -> (plan: String, out: String, startFrame: Int?, endFrame: Int?, quiet: Bool) {
    let args = CommandLine.arguments
    var plan = ""
    var out = ""
    var startFrame: Int?
    var endFrame: Int?
    var quiet = false
    var i = 1
    while i < args.count {
        let a = args[i]
        if a == "--frames", i + 1 < args.count {
            let parts = args[i + 1].split(separator: "-")
            if parts.count == 2, let s = Int(parts[0]), let e = Int(parts[1]) {
                startFrame = s
                endFrame = e
            }
            i += 2
        } else if a == "--quiet" {
            quiet = true
            i += 1
        } else if plan.isEmpty {
            plan = a
            i += 1
        } else if out.isEmpty {
            out = a
            i += 1
        } else {
            i += 1
        }
    }
    if plan.isEmpty || out.isEmpty {
        fputs("Usage: metalcut <timeline.json> <output.mp4> [--frames START-END] [--quiet]\n", stderr)
        exit(1)
    }
    return (plan, out, startFrame, endFrame, quiet)
}

let cfg = parseArgs()
let t0 = CFAbsoluteTimeGetCurrent()

let planURL = URL(fileURLWithPath: cfg.plan)
let baseDir = planURL.deletingLastPathComponent()
let timeline = try JSONDecoder().decode(TimelineSpec.self, from: Data(contentsOf: planURL))
let totalTimelineFrames = Int(ceil(timeline.duration * Double(timeline.fps)))
let rangeStart = max(0, cfg.startFrame ?? 0)
let rangeEnd = min(totalTimelineFrames - 1, cfg.endFrame ?? (totalTimelineFrames - 1))
let renderCount = max(0, rangeEnd - rangeStart + 1)

guard renderCount > 0 else {
    fputs("Error: empty frame range \(rangeStart)-\(rangeEnd)\n", stderr)
    exit(1)
}

guard let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue() else {
    fatalError("No Metal device available")
}

let library = try device.makeLibrary(source: metalShaderSource, options: nil)
let pdesc = MTLRenderPipelineDescriptor()
pdesc.vertexFunction = library.makeFunction(name: "vs_main")
pdesc.fragmentFunction = library.makeFunction(name: "fs_main")
pdesc.colorAttachments[0].pixelFormat = .bgra8Unorm
let pipeline = try device.makeRenderPipelineState(descriptor: pdesc)

var texCacheOpt: CVMetalTextureCache?
CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &texCacheOpt)
guard let cvTexCache = texCacheOpt else { fatalError("CVMetalTextureCacheCreate failed") }

struct ResolvedShot {
    let spec: ShotSpec
    let imagePath: String
    let fromFrame: Int
    let untilFrame: Int
    let fadeFrames: Int
}

var shots: [ResolvedShot] = []
for (idx, s) in timeline.shots.enumerated() {
    let f = Int(round(s.start * Double(timeline.fps)))
    let u = (idx == timeline.shots.count - 1)
        ? totalTimelineFrames
        : min(totalTimelineFrames, Int(round(s.end * Double(timeline.fps))))
    if u > f {
        let resolvedPath = s.image.hasPrefix("/")
            ? s.image
            : baseDir.appendingPathComponent(s.image).path
        shots.append(ResolvedShot(
            spec: s,
            imagePath: resolvedPath,
            fromFrame: f,
            untilFrame: u,
            fadeFrames: idx > 0 ? max(0, s.fadeFrames ?? 0) : 0
        ))
    }
}

guard !shots.isEmpty else { fatalError("Timeline has no valid shots") }

let outURL = URL(fileURLWithPath: cfg.out)
try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: outURL)

let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
let bitrate = Int((timeline.bitrateMbps ?? 8.0) * 1_000_000.0)
let videoSettings: [String: Any] = [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: timeline.width,
    AVVideoHeightKey: timeline.height,
    AVVideoColorPropertiesKey: [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
    ],
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: bitrate,
        AVVideoExpectedSourceFrameRateKey: timeline.fps,
        AVVideoMaxKeyFrameIntervalKey: timeline.fps * 2,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoAllowFrameReorderingKey: true
    ]
]
let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
input.expectsMediaDataInRealTime = false

let pbAttrs: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: timeline.width,
    kCVPixelBufferHeightKey as String: timeline.height,
    kCVPixelBufferMetalCompatibilityKey as String: true,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
]
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pbAttrs)
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
guard let pool = adaptor.pixelBufferPool else { fatalError("PixelBufferPool unavailable") }

let cache = TextureCache(device: device, queue: queue, maxEntries: 8)
let encodeQueue = DispatchQueue(label: "metalcut.encode")
let inFlightSem = DispatchSemaphore(value: 6)
let encodeGroup = DispatchGroup()

var shotCursor = 0
while shotCursor + 1 < shots.count && shots[shotCursor + 1].fromFrame <= rangeStart {
    shotCursor += 1
}
cache.prefetch(path: shots[shotCursor].imagePath)
if shotCursor + 1 < shots.count { cache.prefetch(path: shots[shotCursor + 1].imagePath) }

if !cfg.quiet {
    print("GPU: \(device.name) | frames \(rangeStart)-\(rangeEnd) (\(renderCount) frames @ \(timeline.width)x\(timeline.height) \(timeline.fps)fps)")
}

let tRender = CFAbsoluteTimeGetCurrent()
var peakRSS = currentRSSMB()

for outIdx in 0..<renderCount {
    let frame = rangeStart + outIdx
    while shotCursor + 1 < shots.count && shots[shotCursor + 1].fromFrame <= frame {
        shotCursor += 1
        if shotCursor + 1 < shots.count {
            cache.prefetch(path: shots[shotCursor + 1].imagePath)
        }
        if shotCursor + 2 < shots.count {
            cache.prefetch(path: shots[shotCursor + 2].imagePath)
        }
    }

    let curShot = shots[shotCursor]
    let curImg = cache.get(path: curShot.imagePath)
    let curLocal = max(0, frame - curShot.fromFrame)
    let curDur = max(1, curShot.untilFrame - curShot.fromFrame)
    let curGeo = computeGeometry(
        shot: curShot.spec, imgW: curImg.width, imgH: curImg.height,
        localFrame: curLocal, durationInFrames: curDur,
        frameW: Double(timeline.width), frameH: Double(timeline.height)
    )

    var prevImg = curImg
    var prevGeo = curGeo
    var hasPrev: UInt32 = 0
    var alpha: Float = 1.0

    if curShot.fadeFrames > 0 && curLocal < curShot.fadeFrames && shotCursor > 0 {
        let pShot = shots[shotCursor - 1]
        prevImg = cache.get(path: pShot.imagePath)
        let pDur = max(1, pShot.untilFrame - pShot.fromFrame)
        let pLocal = min(pDur, max(0, frame - pShot.fromFrame))
        prevGeo = computeGeometry(
            shot: pShot.spec, imgW: prevImg.width, imgH: prevImg.height,
            localFrame: pLocal, durationInFrames: pDur,
            frameW: Double(timeline.width), frameH: Double(timeline.height)
        )
        hasPrev = 1
        alpha = Float(curLocal) / Float(curShot.fadeFrames)
    }

    var uniforms = FrameUniforms(
        frameSize: SIMD2<Float>(Float(timeline.width), Float(timeline.height)),
        panelOrigin: curGeo.origin,
        panelSize: curGeo.size,
        uvOrigin: curGeo.uvOrigin,
        uvSize: curGeo.uvSize,
        backdropSize: curGeo.backdropSize,
        isWide: curGeo.isWide,
        hasPrev: hasPrev,
        prevOrigin: prevGeo.origin,
        prevSize: prevGeo.size,
        prevUvOrigin: prevGeo.uvOrigin,
        prevUvSize: prevGeo.uvSize,
        prevBackdropSize: prevGeo.backdropSize,
        prevIsWide: prevGeo.isWide,
        alpha: alpha
    )

    inFlightSem.wait()

    var pbOpt: CVPixelBuffer?
    let st = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt)
    guard st == kCVReturnSuccess, let pb = pbOpt else {
        fatalError("CVPixelBufferPoolCreatePixelBuffer failed at frame \(frame)")
    }

    var cvTexOpt: CVMetalTexture?
    CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, cvTexCache, pb, nil, .bgra8Unorm,
        timeline.width, timeline.height, 0, &cvTexOpt
    )
    guard let cvTex = cvTexOpt, let outTex = CVMetalTextureGetTexture(cvTex) else {
        fatalError("CVMetalTexture creation failed")
    }

    guard let cb = queue.makeCommandBuffer() else { fatalError("CommandBuffer failed") }
    let rpd = MTLRenderPassDescriptor()
    rpd.colorAttachments[0].texture = outTex
    rpd.colorAttachments[0].loadAction = .dontCare
    rpd.colorAttachments[0].storeAction = .store

    let enc = cb.makeRenderCommandEncoder(descriptor: rpd)!
    enc.setRenderPipelineState(pipeline)
    enc.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
    enc.setFragmentTexture(curImg.tex, index: 0)
    enc.setFragmentTexture(curImg.blurTex, index: 1)
    enc.setFragmentTexture(prevImg.tex, index: 2)
    enc.setFragmentTexture(prevImg.blurTex, index: 3)
    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    enc.endEncoding()

    let pts = CMTime(value: CMTimeValue(outIdx), timescale: CMTimeScale(timeline.fps))
    encodeGroup.enter()
    cb.addCompletedHandler { _ in
        _ = cvTex
        encodeQueue.async {
            while !input.isReadyForMoreMediaData {
                usleep(200)
            }
            if !adaptor.append(pb, withPresentationTime: pts) {
                fputs("Append failed at frame \(frame): \(writer.error?.localizedDescription ?? "unknown")\n", stderr)
            }
            inFlightSem.signal()
            encodeGroup.leave()
        }
    }
    cb.commit()

    if !cfg.quiet && outIdx > 0 && outIdx % 1500 == 0 {
        let now = CFAbsoluteTimeGetCurrent()
        let rss = currentRSSMB()
        if rss > peakRSS { peakRSS = rss }
        print(String(format: "  %d/%d frames | %.1f fps | RSS %.0f MB", outIdx, renderCount, Double(outIdx) / (now - tRender), rss))
    }
}

encodeGroup.wait()
input.markAsFinished()
let finishSem = DispatchSemaphore(value: 0)
writer.finishWriting { finishSem.signal() }
finishSem.wait()

let tEnd = CFAbsoluteTimeGetCurrent()
let totalSec = tEnd - t0
let finalRSS = currentRSSMB()
if finalRSS > peakRSS { peakRSS = finalRSS }

if !cfg.quiet {
    let mb = ((try? FileManager.default.attributesOfItem(atPath: cfg.out)[.size] as? NSNumber)?.doubleValue ?? 0) / (1024.0 * 1024.0)
    print(String(format: "Done: %d frames in %.2fs (%.1f fps) | peak RSS %.0f MB | decoded %d textures | %.1f MB -> %@",
                 renderCount, totalSec, Double(renderCount) / totalSec, peakRSS, cache.loadCount, mb, cfg.out))
}
