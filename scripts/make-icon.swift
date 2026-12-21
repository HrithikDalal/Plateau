// Draws Plateau's app icon in the bold look's language: a flat-topped mesa in saturated sandstone
// strata, its bright flat top (with the app's limit tick) being the level Plateau holds, under a teal
// sky where contour lines ripple out from a low sun, as they do behind the app's battery readout.
// Writes Resources/Plateau.icns through an .iconset and iconutil.
//
//   swift scripts/make-icon.swift                 (from the project folder; `make icon` runs it)
//   swift scripts/make-icon.swift --preview DIR   (PNGs at several sizes, for review; writes nothing else)
//
// Colours are the app's palette (docs/design-language.md): plateau teal, ochre, ember, cream.
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// One contour ring around `c`: a closed, gently wobbling loop. Neighbouring rings share the wobble,
/// drifting a little with `k`, so they run roughly parallel, as contours do (the app's ContourField).
func ring(centre c: CGPoint, radius r0: CGFloat, k: Double) -> CGPath {
    let path = CGMutablePath()
    let steps = 360
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2 * .pi
        let wobble = 1 + 0.08 * sin(3 * t + k * 0.9) + 0.05 * sin(5 * t - k * 0.45) + 0.02 * sin(11 * t + k)
        let r = r0 * CGFloat(wobble)
        let p = CGPoint(x: c.x + r * CGFloat(cos(t)) * 1.2, y: c.y + r * CGFloat(sin(t)))
        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    return path
}

/// One icon at `px` pixels square, on Apple's grid: an 824/1024 rounded square, centred.
func draw(px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = s * 100 / 1024
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = tile.width * 0.225
    let shape = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let small = px <= 32, medium = px <= 64

    // Drop shadow under the tile, as macOS icons have.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: rgb(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(rgb(0x15625D)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let w = tile.width, x0 = tile.minX, y0 = tile.minY
    func p(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: x0 + fx * w, y: y0 + fy * w) }

    // Sky: the plateau teal, bright behind the sun, deep at the horizon's far side.
    let sky = CGGradient(colorsSpace: cs, colors: [rgb(0x5CC6B8), rgb(0x1F8A84), rgb(0x0D4744)] as CFArray,
                         locations: [0, 0.5, 1])!
    ctx.drawRadialGradient(sky, startCenter: p(0.80, 0.82), startRadius: 0, endCenter: p(0.80, 0.82),
                           endRadius: w * 1.05, options: [.drawsAfterEndLocation])

    // Contours rippling out from the sun, as behind the app's battery readout. Every fourth is bolder.
    let sunAt = p(0.80, 0.82)
    let rings = small ? 3 : medium ? 6 : 13
    let gap = w * (small ? 0.20 : medium ? 0.12 : 0.072)
    for k in 1...rings {
        let index = small || k % 4 == 0
        let fade = 1 - CGFloat(k) / CGFloat(rings + 3)
        ctx.addPath(ring(centre: sunAt, radius: w * 0.10 + gap * CGFloat(k), k: Double(k)))
        ctx.setStrokeColor(rgb(0xE3FAF4, (index ? 0.50 : 0.26) * (0.35 + 0.65 * fade)))
        let base = w * (small ? 0.035 : medium ? 0.014 : 0.0075)
        ctx.setLineWidth(max(1, index ? base * 2 : base))
        ctx.strokePath()
    }

    // The sun: a warm glow and a cream disc.
    let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFFE7A8, 0.9), rgb(0xFFE7A8, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: sunAt, startRadius: 0, endCenter: sunAt, endRadius: w * 0.17, options: [])
    ctx.addEllipse(in: CGRect(x: sunAt.x - w * 0.065, y: sunAt.y - w * 0.065, width: w * 0.13, height: w * 0.13))
    ctx.setFillColor(rgb(0xFFF4D6)); ctx.fillPath()

    // The mesa: a wide flat top, steep layered cliffs, then a talus slope to the plain.
    let top: CGFloat = 0.50, foot: CGFloat = 0.25, plain: CGFloat = 0.10
    let mesa = CGMutablePath()
    mesa.move(to: p(-0.02, plain))
    mesa.addLine(to: p(0.10, foot))
    mesa.addLine(to: p(0.15, top))
    mesa.addLine(to: p(0.85, top))
    mesa.addLine(to: p(0.90, foot))
    mesa.addLine(to: p(1.02, plain))
    mesa.addLine(to: p(1.02, -0.02))
    mesa.addLine(to: p(-0.02, -0.02))
    mesa.closeSubpath()

    // Its shadow on the sky, so it stands forward.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.5))
    ctx.addPath(mesa); ctx.setFillColor(rgb(0x9A4A2E)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(mesa); ctx.clip()
    // Strata, top to bottom, saturated: amber, ochre, ember, rust.
    let few: [(CGFloat, UInt32)] = [(top, 0xF2B24A), (0.40, 0xD9683F), (0.32, 0xB04A35)]
    let many: [(CGFloat, UInt32)] = [(top, 0xF6BE55), (0.465, 0xE39A3A), (0.425, 0xD9683F), (0.385, 0xC8553D), (0.34, 0xB04A35),
           (0.295, 0xA0472F)]
    let bands = small ? few : many
    for (i, (yTop, hex)) in bands.enumerated() {
        let yBottom = i + 1 < bands.count ? bands[i + 1].0 : foot
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: x0 - 1, y: y0 + yBottom * w, width: w + 2, height: (yTop - yBottom) * w + 0.5))
    }
    // Below the cliffs, one smooth slope of fallen rock down to a dark plain.
    let talus = CGGradient(colorsSpace: cs, colors: [rgb(0x8E4A2F), rgb(0x6A3826), rgb(0x3F241B)] as CFArray,
                           locations: [0, 0.6, 1])!
    ctx.saveGState()
    ctx.clip(to: CGRect(x: x0 - 1, y: y0 - w * 0.05, width: w + 2, height: (foot + 0.05) * w + 0.5))
    ctx.drawLinearGradient(talus, start: p(0.5, foot), end: p(0.5, 0.0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
    // The cliff foot, a thin line of shadow where the rock meets the slope.
    ctx.setFillColor(rgb(0x000000, 0.18))
    ctx.fill(CGRect(x: x0 - 1, y: y0 + foot * w - max(1, w * 0.008), width: w + 2, height: max(1, w * 0.008)))
    // Light from the sun on the right: the left face in shade.
    let light = CGGradient(colorsSpace: cs, colors: [rgb(0x000000, 0.28), rgb(0x000000, 0), rgb(0xFFFFFF, 0.14)] as CFArray,
                           locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(light, start: p(0.0, 0.3), end: p(1.0, 0.3), options: [])
    ctx.restoreGState()

    // The flat top, bright: the level Plateau holds, with a short tick at its right end, the limit
    // marker the app draws on every battery bar.
    let lw = max(1.5, w * (small ? 0.06 : medium ? 0.035 : 0.022))
    ctx.setStrokeColor(rgb(0xFFF6E0))
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.move(to: p(0.155, top)); ctx.addLine(to: p(0.845, top)); ctx.strokePath()
    if !small {
        ctx.move(to: p(0.845, top - 0.032)); ctx.addLine(to: p(0.845, top + 0.040)); ctx.strokePath()
    }

    ctx.restoreGState()

    // A fine inner edge so the tile holds its shape on dark backgrounds.
    ctx.addPath(shape); ctx.setStrokeColor(rgb(0xFFFFFF, 0.18)); ctx.setLineWidth(max(1, s / 512)); ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for px in [1024, 256, 64, 32, 16] { try draw(px: px).write(to: dir.appendingPathComponent("icon-\(px).png")) }
    print("previews in \(dir.path)")
    exit(0)
}
let set = URL(fileURLWithPath: fm.temporaryDirectory.path).appendingPathComponent("Plateau-\(getpid()).iconset")
try? fm.removeItem(at: set)
try fm.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(px: base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(px: base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = URL(fileURLWithPath: "Resources/Plateau.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", set.path, "-o", out.path]
try task.run(); task.waitUntilExit()
// A preview next to it for docs and review.
try draw(px: 512).write(to: URL(fileURLWithPath: "docs/screenshots/app-icon.png"))
try? fm.removeItem(at: set)
print(task.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed: \(task.terminationStatus)")
exit(task.terminationStatus)
