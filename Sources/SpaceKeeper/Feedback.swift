import AppKit

/// "Don't touch" banner shown on every screen while a restore runs.
/// Click-through, on all Spaces, at the bottom of each screen so it never covers a title bar.
final class RestoreHUD {
    private var panels: [NSPanel] = []
    private var labels: [NSTextField] = []
    private var icons: [NSImageView] = []

    func show(_ text: String, symbol: String = "hand.raised.fill") {
        dismiss(animated: false)
        for screen in NSScreen.screens {
            let size = CGSize(width: 520, height: 76)
            let v = screen.visibleFrame
            let rect = CGRect(x: v.midX - size.width / 2, y: v.minY + 60, width: size.width, height: size.height)
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

            let bg = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
            bg.material = .hudWindow
            bg.state = .active
            bg.blendingMode = .behindWindow
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 18
            bg.layer?.masksToBounds = true

            let icon = NSImageView(frame: CGRect(x: 22, y: 18, width: 40, height: 40))
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 30, weight: .semibold))
            icon.contentTintColor = .systemYellow

            let label = NSTextField(labelWithString: text)
            label.frame = CGRect(x: 76, y: 14, width: size.width - 96, height: 48)
            label.font = .systemFont(ofSize: 16, weight: .semibold)
            label.textColor = .labelColor
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byWordWrapping

            bg.addSubview(icon)
            bg.addSubview(label)
            panel.contentView = bg
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
            panels.append(panel); labels.append(label); icons.append(icon)
        }
    }

    func update(_ text: String, symbol: String? = nil, tint: NSColor? = nil) {
        labels.forEach { $0.stringValue = text }
        if let symbol {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 30, weight: .semibold))
            icons.forEach { $0.image = img }
        }
        if let tint { icons.forEach { $0.contentTintColor = tint } }
    }

    func dismiss(after delay: TimeInterval = 0, animated: Bool = true) {
        let old = panels
        panels = []; labels = []; icons = []
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard animated else { old.forEach { $0.orderOut(nil) }; return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; old.forEach { $0.animator().alphaValue = 0 } },
                                                 completionHandler: { old.forEach { $0.orderOut(nil) } })
        }
    }
}

/// Menu bar icon states: idle, working, and a bouncing thumbs-up when done.
final class StatusIcon {
    private weak var button: NSStatusBarButton?
    private var timer: Timer?
    static let idleSymbol = "rectangle.3.group"

    init(button: NSStatusBarButton?) {
        self.button = button
        set(Self.idleSymbol)
    }

    private func image(_ symbol: String, size: CGFloat = 15) -> NSImage? {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "SpaceKeeper")?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        img?.isTemplate = true
        return img
    }

    func set(_ symbol: String) {
        timer?.invalidate()
        button?.image = image(symbol)
    }

    func working() { set("hourglass") }

    /// Pops the symbol in with a bounce, holds it, then returns to idle.
    func celebrate(_ symbol: String = "hand.thumbsup.fill", hold: TimeInterval = 5) {
        timer?.invalidate()
        let sizes: [CGFloat] = [6, 9, 12, 15, 18, 20, 18, 15, 13, 15, 17, 15, 14, 15]
        var i = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.045, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if i < sizes.count {
                self.button?.image = self.image(symbol, size: sizes[i])
                i += 1
            } else {
                t.invalidate()
                self.timer = Timer.scheduledTimer(withTimeInterval: hold, repeats: false) { [weak self] _ in
                    self?.set(Self.idleSymbol)
                }
            }
        }
    }
}
