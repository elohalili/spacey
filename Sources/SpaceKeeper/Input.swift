import AppKit

/// Synthetic mouse / keyboard events. Requires the Accessibility permission.
enum Input {
    struct Hotkey { let keyCode: CGKeyCode; let flags: CGEventFlags; let enabled: Bool }

    /// The user's "Move left/right a space" shortcuts (symbolic hotkeys 79 / 81).
    static func spaceHotkey(right: Bool) -> Hotkey {
        let id = right ? "81" : "79"
        let defaultKey: CGKeyCode = right ? 124 : 123
        let defaultFlags: UInt64 = 0x840000 // control + fn (arrow keys carry fn)
        let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") as? [String: Any]
        guard let entry = all?[id] as? [String: Any] else {
            return Hotkey(keyCode: defaultKey, flags: CGEventFlags(rawValue: defaultFlags), enabled: true)
        }
        let enabled = (entry["enabled"] as? Bool) ?? true
        if let params = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber], params.count == 3 {
            return Hotkey(keyCode: CGKeyCode(params[1].intValue),
                          flags: CGEventFlags(rawValue: params[2].uint64Value), enabled: enabled)
        }
        return Hotkey(keyCode: defaultKey, flags: CGEventFlags(rawValue: defaultFlags), enabled: enabled)
    }

    private static let source = CGEventSource(stateID: .hidSystemState)

    static func press(_ hk: Hotkey) {
        let down = CGEvent(keyboardEventSource: source, virtualKey: hk.keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: hk.keyCode, keyDown: false)
        down?.flags = hk.flags
        up?.flags = hk.flags
        down?.post(tap: .cghidEventTap)
        usleep(20_000)
        up?.post(tap: .cghidEventTap)
        releaseModifiers()
    }

    /// Tells the system no modifier is held, so a later left click is not read as Ctrl-click (= right click).
    static func releaseModifiers() {
        let e = CGEvent(source: nil)
        e?.type = .flagsChanged
        e?.flags = []
        e?.post(tap: .cghidEventTap)
    }

    /// Moves the cursor in small steps, like a real hand, so apps update their hover state.
    static func hover(to p: CGPoint) {
        for i in 0..<6 {
            mouse(.mouseMoved, at: CGPoint(x: p.x - CGFloat(30 - i * 5), y: p.y + CGFloat(20 - i * 4)))
            usleep(30_000)
        }
        mouse(.mouseMoved, at: p)
        usleep(250_000)
    }

    static func mouse(_ type: CGEventType, at p: CGPoint, window: CGWindowID? = nil) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.flags = []   // never carry Control from the Space shortcut: Ctrl+click is a right click
        if type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged {
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            e.setDoubleValueField(.mouseEventPressure, value: type == .leftMouseUp ? 0 : 1)
        }
        if let window {
            // kCGMouseEventWindowUnderMousePointer(ThatCanHandleThisEvent): lets Chromium/Electron route the drag.
            e.setIntegerValueField(CGEventField(rawValue: 91)!, value: Int64(window))
            e.setIntegerValueField(CGEventField(rawValue: 92)!, value: Int64(window))
        }
        e.post(tap: .cghidEventTap)
    }

    static var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func warp(_ p: CGPoint) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
        // A move event makes the window server treat this display as active.
        mouse(.mouseMoved, at: p)
    }
}

enum Geometry {
    /// Visible frame (no menu bar / Dock) of a display, in top-left global coordinates.
    static func visibleFrame(of display: CGDirectDisplayID) -> CGRect {
        let primaryH = CGDisplayBounds(CGMainDisplayID()).height
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }) else { return CGDisplayBounds(display) }
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: primaryH - v.maxY, width: v.width, height: v.height)
    }

    /// Moves/shrinks `r` so it fits inside `area`.
    static func clamp(_ r: CGRect, into area: CGRect) -> CGRect {
        var out = r
        out.size.width = min(r.width, area.width)
        out.size.height = min(r.height, area.height)
        out.origin.x = min(max(r.minX, area.minX), area.maxX - out.width)
        out.origin.y = min(max(r.minY, area.minY), area.maxY - out.height)
        return out
    }

    /// True when the title bar strip is reachable on some display.
    static func titleBarVisible(_ r: CGRect) -> Bool {
        let bar = CGRect(x: r.minX, y: r.minY, width: r.width, height: 30)
        return Spaces.activeDisplayIDs().contains {
            let i = visibleFrame(of: $0).intersection(bar)
            return !i.isNull && i.width >= 100 && i.height >= 20
        }
    }
}
