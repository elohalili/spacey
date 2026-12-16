import AppKit
import QuartzCore

// MARK: - Menu bar icon

/// The galaxy in the menu bar: still when idle, spinning while Spacey works,
/// then a thumbs-up (or warning) before it settles back.
final class StatusIcon {
    let view = GalaxyView(style: .menuBar)

    init(button: NSStatusBarButton?) {
        guard let button else { return }
        button.image = nil
        button.title = ""
        button.setAccessibilityLabel("Spacey")
        view.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            view.widthAnchor.constraint(equalToConstant: 20),
            view.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    func working() { view.startWorking() }

    func finish(success: Bool, badgeShown: (() -> Void)? = nil) {
        view.finish(success: success, hold: success ? 2.4 : 4, badgeShown: badgeShown)
    }
}

// MARK: - Restore HUD

/// "Don't touch" card shown on every screen while a restore runs.
/// Click-through, on all Spaces, near the bottom of each screen so it never covers a title bar.
final class RestoreHUD {
    private var cards: [HUDCard] = []

    func show(title: String, subtitle: String) {
        dismiss(animated: false)
        for screen in NSScreen.screens {
            let card = HUDCard(screen: screen)
            card.set(title: title, subtitle: subtitle, animated: false)
            card.present()
            card.galaxy.startWorking()
            cards.append(card)
        }
    }

    /// Swaps the text, plays the badge animation, and fades the card away a little after the badge lands.
    func finish(success: Bool, title: String, subtitle: String, linger: TimeInterval = 2.6) {
        let current = cards
        for card in current {
            card.galaxy.finish(success: success, returnToIdle: false, badgeShown: { [weak self, weak card] in
                card?.complete(success: success)
                card?.set(title: title, subtitle: subtitle, animated: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + linger) {
                    guard let self, let card, self.cards.contains(where: { $0 === card }) else { return }
                    self.cards.removeAll { $0 === card }
                    card.close(animated: true)
                }
            })
        }
    }

    func dismiss(animated: Bool = true) {
        cards.forEach { $0.close(animated: animated) }
        cards = []
    }
}

/// One floating card: deep-space glass with a nebula glow, star dust, a gradient rim,
/// the animated galaxy, two lines of text and a shimmering progress line.
private final class HUDCard {
    static let size = CGSize(width: 500, height: 96)
    let galaxy = GalaxyView(style: .cosmic)
    private let panel: NSPanel
    private let finalFrame: CGRect
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let barTrack = CALayer()
    private let shimmer = CAGradientLayer()
    private let barFill = CAGradientLayer()

    init(screen: NSScreen) {
        let size = Self.size
        let v = screen.visibleFrame
        finalFrame = CGRect(x: v.midX - size.width / 2, y: v.minY + 56, width: size.width, height: size.height)
        panel = NSPanel(contentRect: finalFrame.offsetBy(dx: 0, dy: -18), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        build(size)
    }

    private func build(_ size: CGSize) {
        let radius: CGFloat = 24
        let bounds = CGRect(origin: .zero, size: size)

        // Frosted glass base, rounded with a mask image (keeps the blur's edges clean).
        let glass = NSVisualEffectView(frame: bounds)
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.maskImage = NSImage(size: size, flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }

        let overlay = NSView(frame: bounds)
        overlay.wantsLayer = true
        let root = overlay.layer!
        root.cornerRadius = radius
        root.cornerCurve = .continuous
        root.masksToBounds = true

        // Deep-space tint.
        let tint = CAGradientLayer()
        tint.frame = bounds
        tint.colors = [NSColor(hex: 0x1B1446, alpha: 0.86).cgColor, NSColor(hex: 0x0B0D24, alpha: 0.92).cgColor,
                       NSColor(hex: 0x10254A, alpha: 0.86).cgColor]
        tint.startPoint = CGPoint(x: 0, y: 1); tint.endPoint = CGPoint(x: 1, y: 0)
        root.addSublayer(tint)

        // Nebula glows: violet behind the galaxy, cyan far right.
        func nebula(_ c: NSColor, _ center: CGPoint, _ r: CGFloat) {
            let g = CAGradientLayer()
            g.type = .radial
            g.colors = [c.cgColor, c.withAlphaComponent(0).cgColor]
            g.startPoint = CGPoint(x: 0.5, y: 0.5); g.endPoint = CGPoint(x: 1, y: 1)
            g.frame = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            root.addSublayer(g)
        }
        nebula(NSColor(hex: 0x8E5BFF, alpha: 0.42), CGPoint(x: 48, y: size.height / 2), 90)
        nebula(NSColor(hex: 0x3CB8FF, alpha: 0.16), CGPoint(x: size.width - 40, y: 10), 120)

        // Star dust.
        let dust = CAShapeLayer()
        let dots = CGMutablePath()
        var seed: UInt64 = 0xC05305
        func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
        for _ in 0..<38 {
            let r = 0.35 + rnd() * 0.75
            dots.addEllipse(in: CGRect(x: rnd() * size.width, y: rnd() * size.height, width: 2 * r, height: 2 * r))
        }
        dust.path = dots
        dust.fillColor = NSColor(white: 1, alpha: 0.42).cgColor
        root.addSublayer(dust)

        // Gradient rim.
        let rim = CAGradientLayer()
        rim.frame = bounds
        rim.colors = [Cosmos.violet.withAlphaComponent(0.75).cgColor, Cosmos.cyan.withAlphaComponent(0.35).cgColor,
                      NSColor(white: 1, alpha: 0.08).cgColor]
        rim.startPoint = CGPoint(x: 0, y: 1); rim.endPoint = CGPoint(x: 1, y: 0)
        let rimShape = CAShapeLayer()
        rimShape.path = CGPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerWidth: radius - 0.75,
                               cornerHeight: radius - 0.75, transform: nil)
        rimShape.fillColor = nil
        rimShape.strokeColor = NSColor.white.cgColor
        rimShape.lineWidth = 1.5
        rim.mask = rimShape
        root.addSublayer(rim)

        // Progress line: a faint track with a light sweeping across it.
        let barX: CGFloat = 92, barW = size.width - barX - 28
        barTrack.frame = CGRect(x: barX, y: 18, width: barW, height: 3)
        barTrack.cornerRadius = 1.5
        barTrack.masksToBounds = true
        barTrack.backgroundColor = NSColor(white: 1, alpha: 0.10).cgColor
        shimmer.frame = CGRect(x: -barW * 0.45, y: 0, width: barW * 0.45, height: 3)
        shimmer.colors = [Cosmos.violet.withAlphaComponent(0).cgColor, Cosmos.violet.cgColor, Cosmos.cyan.cgColor,
                          Cosmos.cyan.withAlphaComponent(0).cgColor]
        shimmer.startPoint = CGPoint(x: 0, y: 0.5); shimmer.endPoint = CGPoint(x: 1, y: 0.5)
        barFill.frame = CGRect(x: 0, y: 0, width: barW, height: 3)
        barFill.anchorPoint = CGPoint(x: 0, y: 0.5)
        barFill.position = CGPoint(x: 0, y: 1.5)
        barFill.startPoint = CGPoint(x: 0, y: 0.5); barFill.endPoint = CGPoint(x: 1, y: 0.5)
        barFill.opacity = 0
        barTrack.addSublayer(shimmer)
        barTrack.addSublayer(barFill)
        root.addSublayer(barTrack)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -barW * 0.25; sweep.toValue = barW * 1.25
        sweep.duration = 1.6; sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shimmer.add(sweep, forKey: "sweep")

        // Galaxy.
        galaxy.frame = CGRect(x: 20, y: (size.height - 56) / 2, width: 56, height: 56)
        overlay.addSubview(galaxy)

        // Text.
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.frame = CGRect(x: barX, y: 52, width: barW, height: 22)
        subtitleLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        subtitleLabel.textColor = NSColor(white: 1, alpha: 0.68)
        subtitleLabel.frame = CGRect(x: barX, y: 30, width: barW, height: 18)
        for l in [titleLabel, subtitleLabel] {
            l.lineBreakMode = .byTruncatingTail
            l.wantsLayer = true
            overlay.addSubview(l)
        }

        glass.addSubview(overlay)
        panel.contentView = glass
    }

    func set(title: String, subtitle: String, animated: Bool) {
        guard animated else { titleLabel.stringValue = title; subtitleLabel.stringValue = subtitle; return }
        // Soft cross-fade with a small rise.
        for (label, text) in [(titleLabel, title), (subtitleLabel, subtitle)] {
            guard let layer = label.layer else { label.stringValue = text; continue }
            let t = CATransition()
            t.type = .push
            t.subtype = .fromBottom
            t.duration = 0.45
            t.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            layer.add(t, forKey: "text")
            label.stringValue = text
        }
    }

    func complete(success: Bool) {
        let colors = success ? [Cosmos.mint.cgColor, Cosmos.cyan.cgColor] : [Cosmos.amber.cgColor, Cosmos.coral.cgColor]
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1))
        barFill.colors = colors
        barFill.opacity = 1
        shimmer.opacity = 0
        CATransaction.commit()
        let grow = CABasicAnimation(keyPath: "transform.scale.x")
        grow.fromValue = 0; grow.toValue = 1
        grow.duration = 0.9
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
        barFill.add(grow, forKey: "grow")
    }

    func present() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.55
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(finalFrame, display: true)
        }
    }

    func close(animated: Bool) {
        guard animated else { panel.orderOut(nil); return }
        let panel = self.panel
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.45
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.85, 0.4)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(finalFrame.offsetBy(dx: 0, dy: -14), display: true)
        }, completionHandler: { panel.orderOut(nil) })
    }
}
