import AppKit

/// The Spacey mark: a three-armed spiral galaxy with sparkle stars around it.
/// Geometry lives in "glyph space": a square from -1 to 1 on both axes, y up, galaxy at the origin.
/// Everything (menu bar icon, HUD, app icon) is drawn from these paths, so they always match.
enum Galaxy {
    /// Outer radius of the spiral arms in glyph space.
    static let radius: CGFloat = 0.64
    /// Direction the arms wind outward (+1 = counter-clockwise). The galaxy spins the other way so arms trail.
    static let winding: CGFloat = 1

    struct Star { let x: CGFloat, y: CGFloat, r: CGFloat }
    static let stars: [Star] = [
        Star(x: 0.04, y: 0.90, r: 0.13),
        Star(x: -0.80, y: 0.50, r: 0.085),
        Star(x: -0.66, y: -0.68, r: 0.075),
        Star(x: 0.70, y: -0.74, r: 0.11),
    ]

    /// Maps glyph space into a square of `side` points whose origin is at the bottom-left.
    static func transform(side: CGFloat) -> CGAffineTransform {
        CGAffineTransform(translationX: side / 2, y: side / 2).scaledBy(x: side / 2, y: side / 2)
    }

    /// Spiral arms plus the core, in glyph space.
    static func armsPath() -> CGPath {
        let path = CGMutablePath()
        let R = radius
        path.addEllipse(in: CGRect(x: -0.16 * R, y: -0.16 * R, width: 0.32 * R, height: 0.32 * R))

        let arms = 3
        let sweep: CGFloat = 2.45          // radians each arm travels while unwinding
        let r0 = 0.44 * R, r1 = 1.0 * R    // root and tip radius
        let wMax = 0.235 * R               // half-width at the thickest point
        let knee: CGFloat = 0.20           // where the rounded root reaches full width
        let steps = 64
        for i in 0..<arms {
            let phi = CGFloat(i) * 2 * .pi / CGFloat(arms) + 0.35
            var outer: [CGPoint] = [], inner: [CGPoint] = []
            for k in 0...steps {
                let s = CGFloat(k) / CGFloat(steps)
                let theta = phi + winding * s * sweep
                let rr = r0 + (r1 - r0) * pow(s, 1.15)
                let hw: CGFloat
                if s < knee {
                    let e = (knee - s) / knee
                    hw = wMax * sqrt(max(0, 1 - e * e))          // elliptical, rounded root
                } else {
                    hw = wMax * pow(cos((s - knee) / (1 - knee) * .pi / 2), 1.1)   // taper to a point
                }
                outer.append(CGPoint(x: (rr + hw) * cos(theta), y: (rr + hw) * sin(theta)))
                inner.append(CGPoint(x: (rr - hw) * cos(theta), y: (rr - hw) * sin(theta)))
            }
            path.move(to: outer[0])
            for p in outer.dropFirst() { path.addLine(to: p) }
            for p in inner.reversed() { path.addLine(to: p) }
            path.closeSubpath()
        }
        return path
    }

    /// A four-pointed sparkle, in glyph space.
    static func sparklePath(_ s: Star) -> CGPath {
        let p = CGMutablePath()
        let r = s.r, c = r * 0.14
        let pts = [CGPoint(x: 0, y: r), CGPoint(x: r, y: 0), CGPoint(x: 0, y: -r), CGPoint(x: -r, y: 0)]
        let ctrl = [CGPoint(x: c, y: c), CGPoint(x: c, y: -c), CGPoint(x: -c, y: -c), CGPoint(x: -c, y: c)]
        p.move(to: pts[0])
        for i in 0..<4 { p.addQuadCurve(to: pts[(i + 1) % 4], control: ctrl[i]) }
        p.closeSubpath()
        var t = CGAffineTransform(translationX: s.x, y: s.y)
        return p.copy(using: &t)!
    }

    /// Arms in a layer of `side` points, centred.
    static func armsPath(side: CGFloat) -> CGPath {
        var t = transform(side: side)
        return armsPath().copy(using: &t)!
    }

    static func sparklePath(_ s: Star, side: CGFloat) -> CGPath {
        var t = transform(side: side)
        return sparklePath(s).copy(using: &t)!
    }
}

// MARK: - Palette

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

enum Cosmos {
    static let deep = NSColor(hex: 0x070A1F)
    static let indigo = NSColor(hex: 0x2B1D63)
    static let violet = NSColor(hex: 0xB48CFF)
    static let lavender = NSColor(hex: 0xD9CCFF)
    static let cyan = NSColor(hex: 0x7FD3FF)
    static let mint = NSColor(hex: 0x7CFFC4)
    static let amber = NSColor(hex: 0xFFC46B)
    static let coral = NSColor(hex: 0xFF8A6B)
}

// MARK: - App icon

enum AppIcon {
    /// Renders the app icon (macOS squircle grid: 824/1024 content, rest is margin for the shadow).
    static func render(size px: Int) -> CGImage? {
        let S = CGFloat(px)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let u = S / 1024
        let card = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
        let shape = CGPath(roundedRect: card, cornerWidth: 185 * u, cornerHeight: 185 * u, transform: nil)

        // Drop shadow under the card.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 24 * u, color: NSColor(white: 0, alpha: 0.45).cgColor)
        ctx.addPath(shape); ctx.setFillColor(Cosmos.deep.cgColor); ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()

        // Deep-space background.
        let bg = CGGradient(colorsSpace: nil, colors: [NSColor(hex: 0x33227A).cgColor, NSColor(hex: 0x141238).cgColor,
                                                        Cosmos.deep.cgColor] as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: card.minX, y: card.maxY), end: CGPoint(x: card.maxX, y: card.minY), options: [])

        // Nebula glow behind the galaxy.
        let mid = CGPoint(x: card.midX, y: card.midY)
        func glow(_ c: NSColor, _ at: CGPoint, _ r: CGFloat) {
            let g = CGGradient(colorsSpace: nil, colors: [c.cgColor, c.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: at, startRadius: 0, endCenter: at, endRadius: r, options: [])
        }
        glow(NSColor(hex: 0x9B5CFF, alpha: 0.55), CGPoint(x: mid.x - 40 * u, y: mid.y + 30 * u), 420 * u)
        glow(NSColor(hex: 0x3CB8FF, alpha: 0.30), CGPoint(x: mid.x + 120 * u, y: mid.y - 110 * u), 360 * u)

        // Starfield (deterministic).
        var seed: UInt64 = 0x5EACE
        func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
        for _ in 0..<90 {
            let p = CGPoint(x: card.minX + rnd() * card.width, y: card.minY + rnd() * card.height)
            let r = (0.8 + rnd() * 2.6) * u
            ctx.setFillColor(NSColor(white: 1, alpha: 0.25 + rnd() * 0.6).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }

        // The mark, filling ~90% of the card.
        let side = card.width * 0.90
        ctx.translateBy(x: card.midX - side / 2, y: card.midY - side / 2)
        let arms = Galaxy.armsPath(side: side)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 40 * u, color: Cosmos.violet.withAlphaComponent(0.9).cgColor)
        ctx.addPath(arms); ctx.setFillColor(Cosmos.lavender.cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(arms); ctx.clip()
        let ag = CGGradient(colorsSpace: nil, colors: [NSColor.white.cgColor, Cosmos.lavender.cgColor, Cosmos.cyan.cgColor] as CFArray,
                            locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(ag, start: CGPoint(x: 0, y: side), end: CGPoint(x: side, y: 0), options: [])
        ctx.restoreGState()

        ctx.setShadow(offset: .zero, blur: 22 * u, color: NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        for s in Galaxy.stars { ctx.addPath(Galaxy.sparklePath(s, side: side)); ctx.fillPath() }
        ctx.restoreGState()

        // Hairline rim.
        ctx.addPath(CGPath(roundedRect: card.insetBy(dx: u, dy: u), cornerWidth: 184 * u, cornerHeight: 184 * u, transform: nil))
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor)
        ctx.setLineWidth(2 * u)
        ctx.strokePath()
        return ctx.makeImage()
    }

    /// Monochrome mark (as shown in the menu bar), for previews.
    static func renderGlyph(size px: Int) -> CGImage? {
        let S = CGFloat(px)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
        ctx.setFillColor(NSColor(hex: 0x1E2A3A).cgColor)
        ctx.addPath(Galaxy.armsPath(side: S)); ctx.fillPath()
        for s in Galaxy.stars { ctx.addPath(Galaxy.sparklePath(s, side: S)); ctx.fillPath() }
        return ctx.makeImage()
    }

    static func writePNG(_ img: CGImage, to url: URL) -> Bool {
        let rep = NSBitmapImageRep(cgImage: img)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    /// Writes a complete .iconset folder for `iconutil`.
    static func writeIconset(to dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let img = render(size: base * scale) else { return false }
                let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
                guard writePNG(img, to: dir.appendingPathComponent(name)) else { return false }
            }
        }
        return true
    }
}
