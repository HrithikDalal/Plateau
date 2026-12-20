// Draws Plateau's app icon: a flat-topped mesa in sandstone strata under a teal sky, the flat top
// being the held charge level. Writes Resources/Plateau.icns through an .iconset and iconutil.
//
//   swift scripts/make-icon.swift        (from the project folder; `make icon` runs it)
//
// Colours are the app's palette (docs/design-language.md): plateau, ochre, ember, stone.
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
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

    // Drop shadow under the tile, as macOS icons have.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: rgb(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(rgb(0x1F8A84)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let w = tile.width, x0 = tile.minX, y0 = tile.minY
    func p(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: x0 + fx * w, y: y0 + fy * w) }

    // Sky: deep teal at the top to a pale glow at the horizon.
    let sky = CGGradient(colorsSpace: cs, colors: [rgb(0x9ED9CF), rgb(0x3BA79E), rgb(0x165F5B)] as CFArray,
                         locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(sky, start: p(0.5, 0.30), end: p(0.5, 1.0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    // A low sun above the mesa's right shoulder.
    let sun = CGGradient(colorsSpace: cs, colors: [rgb(0xFFF1C9, 0.95), rgb(0xFFF1C9, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(sun, startCenter: p(0.70, 0.70), startRadius: 0, endCenter: p(0.70, 0.70), endRadius: w * 0.20, options: [])

    // The mesa: a wide flat top, short steep cliffs of layered rock, then a talus slope to the plain.
    let top: CGFloat = 0.58, cliffFoot: CGFloat = 0.33, plain: CGFloat = 0.12
    let cliffs = CGMutablePath()
    cliffs.move(to: p(0.13, cliffFoot))
    cliffs.addLine(to: p(0.17, top))
    cliffs.addLine(to: p(0.83, top))
    cliffs.addLine(to: p(0.87, cliffFoot))
    cliffs.closeSubpath()

    ctx.saveGState()
    ctx.addPath(cliffs); ctx.clip()
    // Strata, top to bottom: sandstone layers in the palette's warm colours.
    let bands: [(CGFloat, UInt32)] = [(top, 0xE8AE52), (0.54, 0xC0831F), (0.50, 0xDB7C40), (0.455, 0xC8553D),
                                      (0.41, 0xB0623A), (0.37, 0x9A5C3B)]
    for (i, (yTop, hex)) in bands.enumerated() {
        let yBottom = i + 1 < bands.count ? bands[i + 1].0 : cliffFoot - 0.01
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: x0 - 1, y: y0 + yBottom * w, width: w + 2, height: (yTop - yBottom) * w + 0.5))
    }
    let light = CGGradient(colorsSpace: cs, colors: [rgb(0x000000, 0.20), rgb(0x000000, 0), rgb(0xFFFFFF, 0.16)] as CFArray,
                           locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(light, start: p(0.13, 0.4), end: p(0.87, 0.4), options: [])
    ctx.restoreGState()

    // The plain in front.
    let floor = CGGradient(colorsSpace: cs, colors: [rgb(0x7A5038), rgb(0x5C3D2C)] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.clip(to: CGRect(x: x0, y: y0, width: w, height: (plain + 0.03) * w))
    ctx.drawLinearGradient(floor, start: p(0.5, plain), end: p(0.5, 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Talus: the slope of fallen rock below the cliffs.
    let talus = CGMutablePath()
    talus.move(to: p(-0.02, plain))
    talus.addLine(to: p(0.13, cliffFoot))
    talus.addLine(to: p(0.87, cliffFoot))
    talus.addLine(to: p(1.02, plain))
    talus.closeSubpath()
    ctx.saveGState()
    ctx.addPath(talus); ctx.clip()
    let slope = CGGradient(colorsSpace: cs, colors: [rgb(0xB9784A), rgb(0x94613F)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(slope, start: p(0.5, cliffFoot), end: p(0.5, plain), options: [])
    ctx.drawLinearGradient(light, start: p(0.0, 0.3), end: p(1.0, 0.3), options: [])
    ctx.restoreGState()

    // The flat top, drawn bright: the level Plateau holds.
    ctx.setStrokeColor(rgb(0xFFF6E0))
    // Thicker at small sizes, so the flat top still reads in the Dock's smallest sizes and in lists.
    ctx.setLineWidth(max(1.5, w * (px <= 64 ? 0.05 : 0.02)))
    ctx.setLineCap(.round)
    ctx.move(to: p(0.175, top)); ctx.addLine(to: p(0.825, top)); ctx.strokePath()

    ctx.restoreGState()

    // A fine inner edge so the tile holds its shape on dark backgrounds.
    ctx.addPath(shape); ctx.setStrokeColor(rgb(0xFFFFFF, 0.18)); ctx.setLineWidth(max(1, s / 512)); ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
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
