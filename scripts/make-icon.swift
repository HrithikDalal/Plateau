// Draws Plateau's app icon in the bold look's language: the charge curve, a bright line that rises
// and then levels off flat (the plateau: the limit Plateau holds), with a glowing dot where it levels
// off and the limit's level carried across the sky as a dashed line. The hill under the curve is in
// saturated sandstone strata, under a teal sky where contour lines ripple out from a low sun, as they
// do behind the app's battery readout. Writes Resources/Plateau.icns through an .iconset and iconutil.
// The other variants (the earlier mesa, batteries, other curves) are kept for `--compare`.
//
//   swift scripts/make-icon.swift                 (from the project folder; `make icon` runs it)
//   swift scripts/make-icon.swift --preview DIR   (PNGs at several sizes, for review; writes nothing else)
//   swift scripts/make-icon.swift --compare FILE [v1,v2,…]   (variants side by side in one PNG)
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
func draw(px: Int, variant: String = defaultVariant) -> Data {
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

    let strataFew: [UInt32] = [0xF2B24A, 0xD9683F, 0xB04A35]
    let strataMany: [UInt32] = [0xF6BE55, 0xE39A3A, 0xD9683F, 0xC8553D, 0xB04A35, 0xA0472F]
    let strata = small ? strataFew : strataMany
    /// Horizontal bands of `strata` filling `rect` from its top down (the clip decides the shape).
    func bands(in rect: CGRect) {
        let h = rect.height / CGFloat(strata.count)
        for (i, hex) in strata.enumerated() {
            ctx.setFillColor(rgb(hex))
            ctx.fill(CGRect(x: rect.minX, y: rect.maxY - h * CGFloat(i + 1) - 0.5, width: rect.width, height: h + 1))
        }
    }
    let cream = rgb(0xFFF6E0)
    let lw = max(1.5, w * (small ? 0.06 : medium ? 0.035 : 0.022))

    switch variant {
    case "battery":
        // A battery on its side, filled to 80% with the strata; the limit tick where the fill stops.
        let stroke = max(1.5, w * (small ? 0.07 : medium ? 0.045 : 0.032))
        let body = CGRect(x: x0 + 0.13 * w, y: y0 + 0.15 * w, width: 0.64 * w, height: 0.34 * w)
        let bodyPath = CGPath(roundedRect: body, cornerWidth: w * 0.075, cornerHeight: w * 0.075, transform: nil)
        let nub = CGRect(x: body.maxX + stroke * 0.2, y: body.midY - w * 0.065, width: w * 0.06, height: w * 0.13)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.55))
        ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x0D4744, 0.75)); ctx.fillPath()
        ctx.restoreGState()
        let inner = body.insetBy(dx: stroke * 1.35, dy: stroke * 1.35)
        let level = inner.minX + inner.width * 0.80
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: w * 0.035, cornerHeight: w * 0.035, transform: nil)); ctx.clip()
        ctx.clip(to: CGRect(x: inner.minX, y: inner.minY, width: level - inner.minX, height: inner.height))
        bands(in: inner)
        ctx.restoreGState()
        ctx.addPath(bodyPath); ctx.setStrokeColor(cream); ctx.setLineWidth(stroke); ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: nub, cornerWidth: w * 0.025, cornerHeight: w * 0.025, transform: nil))
        ctx.setFillColor(cream); ctx.fillPath()
        ctx.setLineCap(.round); ctx.setLineWidth(lw)
        ctx.move(to: CGPoint(x: level, y: body.minY - w * 0.045)); ctx.addLine(to: CGPoint(x: level, y: body.maxY + w * 0.045))
        ctx.strokePath()
    case let v where v.hasPrefix("curve") && v != "curve-battery":
        // The charge curve: rising, then levelling off flat at the limit; the hill under it in strata.
        // Options, joined by "-": bold (steeper, higher, thicker), dot (a glowing dot where it levels
        // off), limit (the level carried across the sky, dashed), bands (three stripes, not six).
        let opts = Set(v.split(separator: "-").map(String.init))
        let bold = opts.contains("bold")
        let knee: CGFloat = bold ? 0.46 : 0.50, flat: CGFloat = bold ? 0.56 : 0.52
        let curve = CGMutablePath()
        curve.move(to: p(-0.05, bold ? 0.06 : 0.10))
        curve.addCurve(to: p(knee, flat), control1: p(bold ? 0.24 : 0.22, bold ? 0.06 : 0.10), control2: p(bold ? 0.24 : 0.28, flat))
        curve.addLine(to: p(1.05, flat))
        let hill = curve.mutableCopy()!
        hill.addLine(to: p(1.05, -0.05)); hill.addLine(to: p(-0.05, -0.05)); hill.closeSubpath()
        if opts.contains("limit") && !small {
            // The limit's level carried across the sky, faint and dashed.
            ctx.saveGState()
            ctx.setStrokeColor(rgb(0xFFF6E0, 0.55)); ctx.setLineWidth(max(1, lw * 0.45)); ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [w * 0.025, w * 0.03])
            ctx.move(to: p(-0.02, flat)); ctx.addLine(to: p(knee - 0.04, flat)); ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.5))
        ctx.addPath(hill); ctx.setFillColor(rgb(0x9A4A2E)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(hill); ctx.clip()
        let bandRect = CGRect(x: x0 - 1, y: y0 - 0.05 * w, width: w + 2, height: (flat + 0.05) * w)
        if opts.contains("bands") {
            let h = bandRect.height / 3
            for (i, hex) in [UInt32(0xF2B24A), 0xD9683F, 0xA0472F].enumerated() {
                ctx.setFillColor(rgb(hex))
                ctx.fill(CGRect(x: bandRect.minX, y: bandRect.maxY - h * CGFloat(i + 1) - 0.5, width: bandRect.width, height: h + 1))
            }
        } else {
            bands(in: bandRect)
        }
        let shade = CGGradient(colorsSpace: cs, colors: [rgb(0x000000, 0), rgb(0x000000, 0.35)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(shade, start: p(0.5, flat), end: p(0.5, 0.0), options: [])
        ctx.restoreGState()
        ctx.addPath(curve); ctx.setStrokeColor(cream); ctx.setLineWidth(lw * (bold ? 1.8 : 1.3)); ctx.setLineCap(.round); ctx.strokePath()
        if opts.contains("dot") {
            let c = p(knee, flat), r = w * (small ? 0.06 : bold ? 0.052 : 0.035)
            let halo = CGGradient(colorsSpace: cs, colors: [rgb(0xFFF6E0, 0.8), rgb(0xFFF6E0, 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(halo, startCenter: c, startRadius: 0, endCenter: c, endRadius: r * 3, options: [])
            ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); ctx.setFillColor(cream); ctx.fillPath()
        } else if !bold && !opts.contains("limit") && !small {
            ctx.setLineWidth(lw)
            ctx.move(to: p(knee, flat - 0.045)); ctx.addLine(to: p(knee, flat + 0.055)); ctx.strokePath()
        }
    case "upright":
        // A battery standing up, filled to 80% with the strata; a flat cream line across it at the limit.
        let stroke = max(1.5, w * (small ? 0.07 : medium ? 0.045 : 0.032))
        let body = CGRect(x: x0 + 0.31 * w, y: y0 + 0.11 * w, width: 0.38 * w, height: 0.62 * w)
        let bodyPath = CGPath(roundedRect: body, cornerWidth: w * 0.08, cornerHeight: w * 0.08, transform: nil)
        let nub = CGRect(x: body.midX - w * 0.07, y: body.maxY + stroke * 0.2, width: w * 0.14, height: w * 0.055)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.55))
        ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x0D4744, 0.75)); ctx.fillPath()
        ctx.restoreGState()
        let inner = body.insetBy(dx: stroke * 1.35, dy: stroke * 1.35)
        let level = inner.minY + inner.height * 0.80
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: w * 0.04, cornerHeight: w * 0.04, transform: nil)); ctx.clip()
        bands(in: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: level - inner.minY))
        ctx.restoreGState()
        ctx.addPath(bodyPath); ctx.setStrokeColor(cream); ctx.setLineWidth(stroke); ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: nub, cornerWidth: w * 0.02, cornerHeight: w * 0.02, transform: nil))
        ctx.setFillColor(cream); ctx.fillPath()
        ctx.setLineCap(.round); ctx.setLineWidth(lw)
        ctx.move(to: CGPoint(x: body.minX - w * 0.06, y: level)); ctx.addLine(to: CGPoint(x: body.maxX + w * 0.06, y: level))
        ctx.strokePath()
    case "upright-curve", "side-curve":
        // A battery whose striped fill rises along the charge curve, then runs flat at the limit.
        let upright = variant == "upright-curve"
        let stroke = max(1.5, w * (small ? 0.07 : medium ? 0.045 : 0.032))
        let body = upright ? CGRect(x: x0 + 0.29 * w, y: y0 + 0.11 * w, width: 0.42 * w, height: 0.62 * w)
                           : CGRect(x: x0 + 0.11 * w, y: y0 + 0.14 * w, width: 0.68 * w, height: 0.40 * w)
        let corner = w * 0.08
        let bodyPath = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let nub = upright ? CGRect(x: body.midX - w * 0.07, y: body.maxY + stroke * 0.2, width: w * 0.14, height: w * 0.055)
                          : CGRect(x: body.maxX + stroke * 0.2, y: body.midY - w * 0.07, width: w * 0.055, height: w * 0.14)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.55))
        ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x0D4744, 0.75)); ctx.fillPath()
        ctx.restoreGState()
        let inner = body.insetBy(dx: stroke * 1.35, dy: stroke * 1.35)
        func q(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: inner.minX + fx * inner.width, y: inner.minY + fy * inner.height) }
        let flat: CGFloat = upright ? 0.80 : 0.78, knee: CGFloat = upright ? 0.62 : 0.55, startY: CGFloat = upright ? 0.30 : 0.12
        let curve = CGMutablePath()
        curve.move(to: q(-0.05, startY))
        curve.addCurve(to: q(knee, flat), control1: q(knee * 0.45, startY), control2: q(knee * 0.55, flat))
        curve.addLine(to: q(1.05, flat))
        let fill = curve.mutableCopy()!
        fill.addLine(to: q(1.05, -0.05)); fill.addLine(to: q(-0.05, -0.05)); fill.closeSubpath()
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: w * 0.04, cornerHeight: w * 0.04, transform: nil)); ctx.clip()
        ctx.addPath(fill); ctx.clip()
        bands(in: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * flat))
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: w * 0.04, cornerHeight: w * 0.04, transform: nil)); ctx.clip()
        ctx.addPath(curve); ctx.setStrokeColor(cream); ctx.setLineWidth(lw); ctx.setLineCap(.round); ctx.strokePath()
        ctx.restoreGState()
        ctx.addPath(bodyPath); ctx.setStrokeColor(cream); ctx.setLineWidth(stroke); ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: nub, cornerWidth: w * 0.02, cornerHeight: w * 0.02, transform: nil))
        ctx.setFillColor(cream); ctx.fillPath()
    case "curve-battery":
        // The charge curve's hill, with a small upright battery standing on the flat top.
        let knee: CGFloat = 0.42, flat: CGFloat = 0.40
        let curve = CGMutablePath()
        curve.move(to: p(-0.05, 0.08))
        curve.addCurve(to: p(knee, flat), control1: p(0.18, 0.08), control2: p(0.24, flat))
        curve.addLine(to: p(1.05, flat))
        let hill = curve.mutableCopy()!
        hill.addLine(to: p(1.05, -0.05)); hill.addLine(to: p(-0.05, -0.05)); hill.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: w * 0.01), blur: w * 0.04, color: rgb(0x052625, 0.5))
        ctx.addPath(hill); ctx.setFillColor(rgb(0x9A4A2E)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(hill); ctx.clip()
        bands(in: CGRect(x: x0 - 1, y: y0 - 0.05 * w, width: w + 2, height: (flat + 0.05) * w))
        let shade = CGGradient(colorsSpace: cs, colors: [rgb(0x000000, 0), rgb(0x000000, 0.35)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(shade, start: p(0.5, flat), end: p(0.5, 0.0), options: [])
        ctx.restoreGState()
        ctx.addPath(curve); ctx.setStrokeColor(cream); ctx.setLineWidth(lw * 1.3); ctx.setLineCap(.round); ctx.strokePath()
        // The battery on the plateau.
        let stroke = max(1.5, w * (small ? 0.06 : medium ? 0.04 : 0.026))
        let body = CGRect(x: x0 + 0.56 * w, y: y0 + (flat + 0.035) * w, width: 0.22 * w, height: 0.34 * w)
        let bodyPath = CGPath(roundedRect: body, cornerWidth: w * 0.05, cornerHeight: w * 0.05, transform: nil)
        let nub = CGRect(x: body.midX - w * 0.045, y: body.maxY + stroke * 0.2, width: w * 0.09, height: w * 0.035)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.008), blur: w * 0.03, color: rgb(0x052625, 0.55))
        ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x0D4744, 0.8)); ctx.fillPath()
        ctx.restoreGState()
        let inner = body.insetBy(dx: stroke * 1.4, dy: stroke * 1.4)
        let level = inner.minY + inner.height * 0.80
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: w * 0.025, cornerHeight: w * 0.025, transform: nil)); ctx.clip()
        bands(in: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: level - inner.minY))
        ctx.restoreGState()
        ctx.addPath(bodyPath); ctx.setStrokeColor(cream); ctx.setLineWidth(stroke); ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: nub, cornerWidth: w * 0.015, cornerHeight: w * 0.015, transform: nil))
        ctx.setFillColor(cream); ctx.fillPath()
    default:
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
        ctx.setStrokeColor(rgb(0xFFF6E0))
        ctx.setLineWidth(lw)
        ctx.setLineCap(.round)
        ctx.move(to: p(0.155, top)); ctx.addLine(to: p(0.845, top)); ctx.strokePath()
        if !small {
            ctx.move(to: p(0.845, top - 0.032)); ctx.addLine(to: p(0.845, top + 0.040)); ctx.strokePath()
        }
    }

    ctx.restoreGState()

    // A fine inner edge so the tile holds its shape on dark backgrounds.
    ctx.addPath(shape); ctx.setStrokeColor(rgb(0xFFFFFF, 0.18)); ctx.setLineWidth(max(1, s / 512)); ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let defaultVariant = "curve-bold-dot-limit"
let fm = FileManager.default
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--compare"), i + 1 < args.count {
    // Every variant at 512 px and 64 px, side by side in one PNG, for choosing.
    let variants = args.count > i + 2 ? args[i + 2].split(separator: ",").map(String.init) : ["mesa", "battery", "curve", "upright"]
    let cell = 560, sheet = NSImage(size: NSSize(width: cell * variants.count, height: 700))
    sheet.lockFocus()
    NSColor(white: 0.93, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet.size).fill()
    for (n, v) in variants.enumerated() {
        let big = NSImage(data: draw(px: 512, variant: v))!, small = NSImage(data: draw(px: 64, variant: v))!
        big.draw(in: NSRect(x: n * cell + 24, y: 160, width: 512, height: 512))
        small.draw(in: NSRect(x: n * cell + 24 + 224, y: 70, width: 64, height: 64))
        let label = ["mesa": "Now: mesa", "battery": "A: battery", "curve": "B: charge curve", "upright": "C: upright battery",
                     "upright-curve": "D: upright + curve", "side-curve": "E: side + curve", "curve-battery": "F: battery on the plateau",
                     "curve-dot": "B1: dot", "curve-bold": "B2: bolder", "curve-limit": "B3: limit line", "curve-bands": "B4: fewer stripes",
                     "curve-bold-dot": "B2 + dot", "curve-bold-limit": "B2 + limit line", "curve-bold-dot-limit": "B2 + dot + limit line"][v]!
        (label as NSString).draw(at: NSPoint(x: n * cell + 150, y: 20), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 22)])
    }
    sheet.unlockFocus()
    let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 1]))
    print("wrote \(args[i + 1])")
    exit(0)
}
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
