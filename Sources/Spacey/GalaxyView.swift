import AppKit
import QuartzCore

/// The animated Spacey mark. Every motion is a Core Animation animation, so it runs in the
/// render server at display refresh rate and stays smooth even while the main thread is busy.
///
///  idle ──startWorking()──▶ spin up (ease in) → steady spin, twinkling stars, glow, ripples
///       ◀──finish()──────── spin down (ease out) → mark shrinks away → badge bounces in
///                           (thumb flips up) → badge drops out → mark drops back in, spinning
final class GalaxyView: NSView {
    enum Style { case menuBar, cosmic }
    let style: Style

    // Layer tree:  move ▸ glyph ▸ { ripple holder ▸ ripple, spin ▸ arms, stars }   badgeMove ▸ badgeScale ▸ badgeSpin ▸ badge
    private let moveLayer = CALayer()
    private let glyphLayer = CALayer()
    private let spinLayer = CALayer()
    private let armsFill = CAGradientLayer()
    private let armsMask = CAShapeLayer()
    private let rippleHolder = CALayer()
    private let ripple = CAShapeLayer()
    private var stars: [CAShapeLayer] = []
    private let badgeMove = CALayer()
    private let badgeScale = CALayer()
    private let badgeSpin = CALayer()
    private let badgeFill = CAGradientLayer()
    private let badgeMask = CALayer()

    private(set) var isWorking = false
    private var workStart: CFTimeInterval = 0
    private var generation = 0          // bumps on every new sequence so stale callbacks do nothing
    private var badgeSymbol = "hand.thumbsup.fill"
    private var badgeSuccess = true

    // Spin dynamics. The ease-in ramp ends at exactly the steady speed and the ease-out stop starts at it,
    // so speed never jumps. A cubic Bézier (x1,0,x2,y2) ends with slope (1-y2)/(1-x2); (x1,y1,x2,1) starts
    // with slope y1/x1. Both are 2 here, so the end/start speed is 2 × angle / duration.
    private let period: CFTimeInterval = 1.25                 // seconds per turn at full speed
    private var omega: CGFloat { 2 * .pi / CGFloat(period) }
    private var rampDuration: CFTimeInterval { CFTimeInterval(2 * CGFloat.pi / omega) }   // covers π: 2·π/ω
    private let rampTiming = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.75, 0.5)
    private let stopTiming = CAMediaTimingFunction(controlPoints: 0.25, 0.5, 0.4, 1)
    private let dir: CGFloat = -Galaxy.winding                // spin against the winding so arms trail

    private let easeInOut = CAMediaTimingFunction(name: .easeInEaseOut)
    private let easeOut = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
    private let easeIn = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.85, 0.4)

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        buildLayers()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    private func buildLayers() {
        guard let root = layer else { return }
        root.addSublayer(moveLayer)
        moveLayer.addSublayer(glyphLayer)
        glyphLayer.addSublayer(rippleHolder)
        rippleHolder.addSublayer(ripple)
        glyphLayer.addSublayer(spinLayer)
        spinLayer.addSublayer(armsFill)
        armsFill.mask = armsMask
        for s in Galaxy.stars {
            let l = CAShapeLayer()
            l.setValue(s.x, forKey: "gx"); l.setValue(s.y, forKey: "gy")
            stars.append(l)
            glyphLayer.addSublayer(l)
        }
        root.addSublayer(badgeMove)
        badgeMove.addSublayer(badgeScale)
        badgeScale.addSublayer(badgeSpin)
        badgeSpin.addSublayer(badgeFill)
        badgeFill.mask = badgeMask

        ripple.fillColor = nil
        rippleHolder.opacity = 0
        badgeScale.opacity = 0
        spinLayer.shadowOffset = .zero
        spinLayer.shadowOpacity = 0
        armsFill.startPoint = CGPoint(x: 0, y: 1); armsFill.endPoint = CGPoint(x: 1, y: 0)
        badgeFill.startPoint = CGPoint(x: 0, y: 1); badgeFill.endPoint = CGPoint(x: 1, y: 0)
    }

    // MARK: Layout & colour

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let square = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let local = CGRect(origin: .zero, size: square.size)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [moveLayer, badgeMove] { l.bounds = local; l.position = CGPoint(x: square.midX, y: square.midY) }
        for l in [glyphLayer, spinLayer, rippleHolder, ripple, armsFill, armsMask, badgeScale, badgeSpin, badgeFill] {
            l.bounds = local; l.position = CGPoint(x: side / 2, y: side / 2)
        }
        armsMask.path = Galaxy.armsPath(side: side)
        for (i, s) in Galaxy.stars.enumerated() {
            // Each star is its own layer centred on the star, so it can scale in place.
            let c = CGPoint(x: (s.x + 1) / 2 * side, y: (s.y + 1) / 2 * side)
            let r = s.r * side / 2
            stars[i].bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            stars[i].position = c
            var t = CGAffineTransform(translationX: r, y: r).scaledBy(x: side / 2, y: side / 2)
            let star = Galaxy.Star(x: 0, y: 0, r: s.r)
            stars[i].path = Galaxy.sparklePath(star).copy(using: &t)
        }
        let rr = Galaxy.radius * side / 2
        ripple.path = CGPath(ellipseIn: CGRect(x: side / 2 - rr, y: side / 2 - rr, width: 2 * rr, height: 2 * rr), transform: nil)
        ripple.lineWidth = style == .menuBar ? 1 : max(1, side * 0.025)
        spinLayer.shadowRadius = style == .menuBar ? 2.2 : side * 0.14
        layoutBadge(side: side)
        CATransaction.commit()
        applyColors()
    }

    private func layoutBadge(side: CGFloat) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let cfg = NSImage.SymbolConfiguration(pointSize: side * (style == .menuBar ? 0.66 : 0.62), weight: .semibold)
        guard let sym = NSImage(systemSymbolName: badgeSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let size = sym.size
        let px = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
        guard let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.scaleBy(x: scale, y: scale)
        sym.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        badgeMask.contents = ctx.makeImage()
        badgeMask.contentsScale = scale
        badgeMask.frame = CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColors() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        var all: [CALayer] = [moveLayer, glyphLayer, spinLayer, armsFill, armsMask, rippleHolder, ripple,
                              badgeMove, badgeScale, badgeSpin, badgeFill, badgeMask]
        all += stars
        all.forEach { $0.contentsScale = scale }
        needsLayout = true
    }

    private func applyColors() {
        var fg = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { fg = NSColor.labelColor.cgColor }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        switch style {
        case .menuBar:
            armsFill.colors = [fg, fg]
            stars.forEach { $0.fillColor = fg }
            ripple.strokeColor = fg
            spinLayer.shadowColor = fg
            badgeFill.colors = [fg, fg]
        case .cosmic:
            armsFill.colors = [NSColor.white.cgColor, Cosmos.lavender.cgColor, Cosmos.cyan.cgColor]
            stars.forEach { $0.fillColor = NSColor.white.cgColor; $0.shadowColor = NSColor.white.cgColor
                $0.shadowOpacity = 0.9; $0.shadowRadius = 3; $0.shadowOffset = .zero }
            ripple.strokeColor = Cosmos.violet.cgColor
            spinLayer.shadowColor = Cosmos.violet.cgColor
            badgeFill.colors = badgeSuccess ? [Cosmos.mint.cgColor, Cosmos.cyan.cgColor]
                                            : [Cosmos.amber.cgColor, Cosmos.coral.cgColor]
            badgeSpin.shadowColor = (badgeSuccess ? Cosmos.mint : Cosmos.amber).cgColor
            badgeSpin.shadowOpacity = 0.7; badgeSpin.shadowRadius = bounds.width * 0.1; badgeSpin.shadowOffset = .zero
        }
        CATransaction.commit()
    }

    // MARK: Animation helpers

    private func now() -> CFTimeInterval { CACurrentMediaTime() }

    private func current(_ l: CALayer, _ key: String) -> Any? {
        l.presentation()?.value(forKeyPath: key) ?? l.value(forKeyPath: key)
    }

    private func removeAll(_ l: CALayer, _ key: String) {
        for k in l.animationKeys() ?? [] where k.hasPrefix(key + "#") { l.removeAnimation(forKey: k) }
    }

    /// Animates from wherever the layer is on screen right now to `to`, replacing any running animation of `key`.
    private func go(_ l: CALayer, _ key: String, to: Any, _ dur: CFTimeInterval, _ timing: CAMediaTimingFunction,
                    from: Any? = nil) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from ?? current(l, key)
        a.toValue = to
        a.duration = dur
        a.timingFunction = timing
        CATransaction.begin(); CATransaction.setDisableActions(true)
        removeAll(l, key)
        l.setValue(to, forKeyPath: key)
        l.add(a, forKey: key + "#go")
        CATransaction.commit()
    }

    private func spring(_ l: CALayer, _ key: String, from: Any, to: Any, stiffness: CGFloat, damping: CGFloat) {
        let a = CASpringAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to
        a.mass = 1; a.stiffness = stiffness; a.damping = damping; a.initialVelocity = 0
        a.duration = a.settlingDuration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        removeAll(l, key)
        l.setValue(to, forKeyPath: key)
        l.add(a, forKey: key + "#spring")
        CATransaction.commit()
    }

    private func after(_ delay: TimeInterval, _ gen: Int, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == gen else { return }
            block()
        }
    }

    private var angle: CGFloat { (current(spinLayer, "transform.rotation.z") as? CGFloat) ?? 0 }

    // MARK: Working

    func startWorking() {
        guard !isWorking else { return }
        generation += 1
        isWorking = true
        workStart = now()

        // Bring the mark back if a finish sequence was mid-way.
        go(moveLayer, "transform.translation.y", to: 0, 0.3, easeOut)
        go(glyphLayer, "transform.scale", to: 1, 0.3, easeOut)
        go(glyphLayer, "opacity", to: 1, 0.25, easeOut)
        go(badgeScale, "opacity", to: 0, 0.2, easeOut)

        // Spin: ease in over half a turn, then steady.
        let a0 = angle
        let ramp = CABasicAnimation(keyPath: "transform.rotation.z")
        ramp.fromValue = a0; ramp.toValue = a0 + dir * .pi
        ramp.duration = rampDuration; ramp.timingFunction = rampTiming
        ramp.fillMode = .forwards; ramp.isRemovedOnCompletion = false
        let loop = CABasicAnimation(keyPath: "transform.rotation.z")
        loop.fromValue = a0 + dir * .pi; loop.toValue = a0 + dir * 3 * .pi
        loop.duration = period; loop.repeatCount = .infinity
        loop.beginTime = spinLayer.convertTime(now(), from: nil) + rampDuration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        removeAll(spinLayer, "transform.rotation.z")
        spinLayer.add(ramp, forKey: "transform.rotation.z#ramp")
        spinLayer.add(loop, forKey: "transform.rotation.z#loop")
        CATransaction.commit()

        // Glow: fade in, then breathe.
        go(spinLayer, "shadowOpacity", to: 0.55, 0.7, easeInOut)
        let breathe = CABasicAnimation(keyPath: "shadowOpacity")
        breathe.fromValue = 0.55; breathe.toValue = style == .menuBar ? 0.95 : 1.0
        breathe.duration = 0.9; breathe.autoreverses = true; breathe.repeatCount = .infinity
        breathe.timingFunction = easeInOut
        breathe.beginTime = spinLayer.convertTime(now(), from: nil) + 0.7
        spinLayer.add(breathe, forKey: "shadowOpacity#breathe")

        // Stars twinkle, each on its own beat.
        for (i, s) in stars.enumerated() {
            let t = s.convertTime(now(), from: nil) + Double(i) * 0.37
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.values = [1, 1.55, 0.7, 1]
            scale.keyTimes = [0, 0.35, 0.72, 1]
            scale.timingFunctions = [easeInOut, easeInOut, easeInOut]
            scale.duration = 1.7; scale.repeatCount = .infinity; scale.beginTime = t
            let rot = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            rot.values = [0, 0.5, -0.25, 0]
            rot.keyTimes = [0, 0.35, 0.72, 1]
            rot.timingFunctions = [easeInOut, easeInOut, easeInOut]
            rot.duration = 1.7; rot.repeatCount = .infinity; rot.beginTime = t
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0.45, 1]
            fade.keyTimes = [0, 0.35, 0.72, 1]
            fade.timingFunctions = [easeInOut, easeInOut, easeInOut]
            fade.duration = 1.7; fade.repeatCount = .infinity; fade.beginTime = t
            s.add(scale, forKey: "transform.scale#twinkle")
            s.add(rot, forKey: "transform.rotation.z#twinkle")
            s.add(fade, forKey: "opacity#twinkle")
        }

        // Ripples of light emanating from the galaxy.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        rippleHolder.removeAllAnimations()
        rippleHolder.opacity = 1
        ripple.opacity = 0
        CATransaction.commit()
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.75; grow.toValue = style == .menuBar ? 1.5 : 1.45
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0, style == .menuBar ? 0.55 : 0.8, 0]
        glow.keyTimes = [0, 0.25, 1]
        glow.timingFunctions = [easeOut, easeInOut]
        let group = CAAnimationGroup()
        group.animations = [grow, glow]
        group.duration = 1.8; group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.beginTime = ripple.convertTime(now(), from: nil) + 0.4
        ripple.add(group, forKey: "ripple")
    }

    // MARK: Finish

    /// Spins down, shows the badge (thumbs up, or a warning), then brings the mark back.
    /// `badgeShown` fires when the badge lands; with `returnToIdle` false the badge stays.
    func finish(success: Bool, hold: TimeInterval = 2.4, returnToIdle: Bool = true,
                badgeShown: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        generation += 1
        let gen = generation
        // Let the ease-in ramp complete first so the stop starts from steady speed.
        let wait = isWorking ? max(0, workStart + rampDuration - now()) : 0
        after(wait, gen) { [self] in
            let stopTime = isWorking ? spinDown() : 0
            isWorking = false
            let shrinkAt = max(0.35, stopTime - 0.6)
            after(shrinkAt, gen) { [self] in
                go(glyphLayer, "transform.scale", to: 0.3, 0.45, easeIn)
                go(glyphLayer, "opacity", to: 0, 0.4, easeIn)
            }
            after(shrinkAt + 0.32, gen) { [self] in
                showBadge(success: success)
                badgeShown?()
                guard returnToIdle else { completion?(); return }
                after(hold, gen) { [self] in
                    bringBack()
                    after(1.3, gen) { completion?() }
                }
            }
        }
    }

    /// Eases the spin out over half a turn, starting at exactly the steady speed; returns how long that takes.
    /// (Where it stops doesn't matter: the mark spins back upright when it returns.)
    private func spinDown() -> CFTimeInterval {
        let p = angle
        let distance = CGFloat.pi
        let dur = CFTimeInterval(2 * distance / omega)
        go(spinLayer, "transform.rotation.z", to: p + dir * distance, dur, stopTiming, from: p)

        go(spinLayer, "shadowOpacity", to: 0, 0.8, easeInOut)
        for s in stars {
            go(s, "transform.scale", to: 1, 0.6, easeOut)
            go(s, "transform.rotation.z", to: 0, 0.6, easeOut)
            go(s, "opacity", to: 1, 0.6, easeOut)
        }
        go(rippleHolder, "opacity", to: 0, 0.5, easeOut)
        let gen = generation
        after(0.55, gen) { [self] in ripple.removeAllAnimations() }
        return dur
    }

    private func showBadge(success: Bool) {
        badgeSuccess = success
        badgeSymbol = success ? "hand.thumbsup.fill" : "exclamationmark.triangle.fill"
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutBadge(side: bounds.width)
        badgeMove.removeAllAnimations()
        badgeMove.setValue(0, forKeyPath: "transform.translation.y")
        CATransaction.commit()
        applyColors()

        go(badgeScale, "opacity", to: 1, 0.18, easeOut, from: 0)
        // Bounce in…
        spring(badgeScale, "transform.scale", from: 0.2, to: 1, stiffness: 240, damping: 13)
        // …while the thumb flips up from pointing sideways. Warnings just tilt into place.
        spring(badgeSpin, "transform.rotation.z", from: success ? -1.9 : 0.5, to: 0, stiffness: 190, damping: 14)
    }

    private func bringBack() {
        let side = bounds.width
        // Badge drops out of view…
        go(badgeMove, "transform.translation.y", to: -side * 0.8, 0.5, easeIn, from: 0)
        go(badgeScale, "opacity", to: 0, 0.42, easeIn)
        // …as the mark drops back in from above, spinning into its upright pose.
        let gen = generation
        after(0.12, gen) { [self] in
            go(moveLayer, "transform.translation.y", to: 0, 0.85, easeOut, from: side * 0.7)
            go(glyphLayer, "transform.scale", to: 1, 0.85, easeOut, from: 0.6)
            go(glyphLayer, "opacity", to: 1, 0.5, easeOut, from: 0)
            let a = angle
            let upright = (a / (2 * .pi)).rounded() * 2 * .pi
            go(spinLayer, "transform.rotation.z", to: upright, 1.15, easeOut, from: upright - dir * 2 * .pi)
        }
    }
}
