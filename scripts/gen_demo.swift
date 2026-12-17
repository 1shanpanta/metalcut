import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// Generates 40 self-contained procedural editorial slides + a 5-minute (9,000-frame, 60-shot)
// timeline JSON so anyone on macOS can benchmark metalcut with zero external assets.

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "demo-assets"
let slidesDir = (outDir as NSString).appendingPathComponent("slides")
try FileManager.default.createDirectory(atPath: slidesDir, withIntermediateDirectories: true)

struct Palette {
    let bgA: (CGFloat, CGFloat, CGFloat)
    let bgB: (CGFloat, CGFloat, CGFloat)
    let accent: (CGFloat, CGFloat, CGFloat)
    let ink: (CGFloat, CGFloat, CGFloat)
}

let palettes: [Palette] = [
    Palette(bgA: (0.08, 0.11, 0.17), bgB: (0.16, 0.24, 0.36), accent: (0.95, 0.45, 0.25), ink: (0.96, 0.97, 0.98)),
    Palette(bgA: (0.12, 0.08, 0.16), bgB: (0.28, 0.16, 0.34), accent: (0.30, 0.85, 0.72), ink: (0.97, 0.96, 0.99)),
    Palette(bgA: (0.06, 0.14, 0.13), bgB: (0.13, 0.30, 0.26), accent: (0.96, 0.78, 0.24), ink: (0.95, 0.98, 0.97)),
    Palette(bgA: (0.16, 0.10, 0.08), bgB: (0.34, 0.20, 0.14), accent: (0.45, 0.78, 0.98), ink: (0.98, 0.96, 0.94)),
    Palette(bgA: (0.09, 0.10, 0.12), bgB: (0.20, 0.22, 0.27), accent: (0.94, 0.34, 0.48), ink: (0.96, 0.96, 0.98)),
]

let cs = CGColorSpaceCreateDeviceRGB()

func drawText(_ ctx: CGContext, text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: CGFloat, color: (CGFloat, CGFloat, CGFloat)) {
    let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
    let cgColor = CGColor(colorSpace: cs, components: [color.0, color.1, color.2, 1.0])!
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor
    ]
    let attrStr = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrStr)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}

func makeSlide(index: Int, width: Int, height: Int, path: String) {
    let p = palettes[index % palettes.count]
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Gradient background
    let colors = [
        CGColor(colorSpace: cs, components: [p.bgA.0, p.bgA.1, p.bgA.2, 1.0])!,
        CGColor(colorSpace: cs, components: [p.bgB.0, p.bgB.1, p.bgB.2, 1.0])!
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: CGFloat(width), y: CGFloat(height)),
        options: []
    )

    // Subtle geometric grid
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.08])!)
    ctx.setLineWidth(1.0)
    let step = 80
    for gx in stride(from: 0, to: width, by: step) {
        ctx.move(to: CGPoint(x: gx, y: 0))
        ctx.addLine(to: CGPoint(x: gx, y: height))
    }
    for gy in stride(from: 0, to: height, by: step) {
        ctx.move(to: CGPoint(x: 0, y: gy))
        ctx.addLine(to: CGPoint(x: width, y: gy))
    }
    ctx.strokePath()

    // Layered procedural shapes for crisp visual detail during motion
    for k in 0..<5 {
        let seed = Double((index + 1) * 37 + k * 73)
        let cx = CGFloat((sin(seed) * 0.4 + 0.5) * Double(width))
        let cy = CGFloat((cos(seed * 1.3) * 0.4 + 0.5) * Double(height))
        let r = CGFloat(90 + (k * 45) % 180)
        let alpha = CGFloat(0.14 + Double(k) * 0.05)
        ctx.setFillColor(CGColor(colorSpace: cs, components: [p.accent.0, p.accent.1, p.accent.2, alpha])!)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    // Accent bars and framing card
    ctx.setFillColor(CGColor(colorSpace: cs, components: [p.accent.0, p.accent.1, p.accent.2, 0.9])!)
    ctx.fill(CGRect(x: 64, y: CGFloat(height) - 180, width: 120, height: 10))
    ctx.fill(CGRect(x: 64, y: 120, width: CGFloat(width - 128), height: 4))

    // Labels
    let num = String(format: "SLIDE %02d", index + 1)
    let dim = "\(width) x \(height)"
    drawText(ctx, text: num, x: 64, y: CGFloat(height) - 140, size: 72, weight: 700, color: p.ink)
    drawText(ctx, text: "METAL + VIDEOTOOLBOX", x: 64, y: CGFloat(height) - 245, size: 30, weight: 600, color: p.accent)
    drawText(ctx, text: dim, x: 64, y: 150, size: 28, weight: 500, color: p.ink)

    // Mid-height focal marker so vertical scrolling is obvious
    let midY = CGFloat(height) * 0.48
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [p.ink.0, p.ink.1, p.ink.2, 0.35])!)
    ctx.setLineWidth(3.0)
    ctx.stroke(CGRect(x: 64, y: midY - 70, width: CGFloat(width - 128), height: 140))
    drawText(ctx, text: String(format: "FRAME BLOCK #%02d", index + 1), x: 96, y: midY - 14, size: 40, weight: 700, color: p.ink)

    let cgImg = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cgImg, nil)
    CGImageDestinationFinalize(dest)
}

let slideCount = 40
var slidePaths: [(String, Bool)] = []
for i in 0..<slideCount {
    let isWide = (i % 4 == 0)
    let w = isWide ? 1600 : 800
    let h = isWide ? 1000 : (i % 2 == 0 ? 1600 : 1200)
    let rel = String(format: "slides/slide-%02d.png", i + 1)
    let full = (outDir as NSString).appendingPathComponent(rel)
    makeSlide(index: i, width: w, height: h, path: full)
    slidePaths.append((rel, isWide))
}

let motions = ["scroll-down", "zoom-out", "scroll-up", "zoom-in"]
let shotCount = 60
let shotDur = 5.0 // 60 * 5s = 300s (5 minutes, 9,000 frames @ 30fps)
var shots: [[String: Any]] = []
for i in 0..<shotCount {
    let (rel, isWide) = slidePaths[i % slidePaths.count]
    shots.append([
        "image": rel,
        "start": Double(i) * shotDur,
        "end": Double(i + 1) * shotDur,
        "motion": motions[i % motions.count],
        "fullFrame": isWide,
        "fadeFrames": (i % 5 == 0 && i > 0) ? 8 : 0
    ])
}

let plan: [String: Any] = [
    "fps": 30,
    "width": 1920,
    "height": 1080,
    "duration": Double(shotCount) * shotDur,
    "bitrateMbps": 8.0,
    "shots": shots
]

let jsonData = try JSONSerialization.data(withJSONObject: plan, options: [.prettyPrinted, .sortedKeys])
let planPath = (outDir as NSString).appendingPathComponent("demo-plan.json")
try jsonData.write(to: URL(fileURLWithPath: planPath))
print("Generated \(slideCount) procedural PNG slides and 5-minute timeline (\(shotCount) shots, 9000 frames) in \(outDir)/")
