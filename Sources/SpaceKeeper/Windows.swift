import AppKit
import CPrivate

/// A standard app window that exists right now, on any Space.
struct LiveWindow {
    let wid: CGWindowID
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect        // global, top-left origin
    let element: AXUIElement
    let spaceIDs: [UInt64]
}

// MARK: - AX helpers

enum AX {
    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    static func point(_ el: AXUIElement, _ name: String) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ el: AXUIElement, _ name: String) -> CGSize? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = point(el, kAXPositionAttribute), let s = size(el, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    @discardableResult
    static func setFrame(_ el: AXUIElement, _ r: CGRect) -> Bool {
        var p = r.origin, s = r.size
        let pv = AXValueCreate(.cgPoint, &p)!, sv = AXValueCreate(.cgSize, &s)!
        // Size, position, size again: some apps clamp size against the old screen.
        AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sv)
        let a = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, pv)
        let b = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sv)
        return a == .success && b == .success
    }

    @discardableResult
    static func setPosition(_ el: AXUIElement, _ p: CGPoint) -> Bool {
        var p = p
        return AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!) == .success
    }

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        return _AXUIElementGetWindow(el, &wid) == .success && wid != 0 ? wid : nil
    }

    static func isStandardWindow(_ el: AXUIElement) -> Bool {
        let role: String? = attr(el, kAXRoleAttribute)
        let sub: String? = attr(el, kAXSubroleAttribute)
        return role == kAXWindowRole && sub == kAXStandardWindowSubrole
    }
}

enum WS {
    /// Window-server bounds (truth during a drag, unlike AX which the app answers).
    static func bounds(_ wid: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }
}

// MARK: - Enumeration

final class WindowScanner {
    /// wid -> AX element (or nil when we already know it is not a standard window).
    private var cache: [CGWindowID: AXUIElement?] = [:]

    /// Layer-0 window ids per pid from the window server, on all Spaces.
    private func cgWindowIDs() -> [pid_t: Set<CGWindowID>] {
        let list = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var out: [pid_t: Set<CGWindowID>] = [:]
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) >= 80, (b["Height"] ?? 0) >= 60 else { continue }
            out[pid, default: []].insert(wid)
        }
        return out
    }

    /// Brute-force AX elements for windows of `pid` living on other Spaces.
    private func remoteElements(pid: pid_t, wanted: inout Set<CGWindowID>, into found: inout [CGWindowID: AXUIElement]) {
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: pid, toByteOffset: 0, as: Int32.self)
            buf.storeBytes(of: 0, toByteOffset: 4, as: Int32.self)
            buf.storeBytes(of: 0x636f636f, toByteOffset: 8, as: Int32.self)
        }
        for elementID: UInt64 in 0..<1500 where !wanted.isEmpty {
            token.withUnsafeMutableBytes { $0.storeBytes(of: elementID, toByteOffset: 12, as: UInt64.self) }
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData) else { continue }
            guard let wid = AX.windowID(el), wanted.contains(wid) else { continue }
            wanted.remove(wid)
            found[wid] = el
        }
    }

    func scan() -> [LiveWindow] {
        let cg = cgWindowIDs()
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
        var windows: [LiveWindow] = []
        var seen = Set<CGWindowID>()

        for app in apps {
            let pid = app.processIdentifier
            guard let cgIDs = cg[pid], !cgIDs.isEmpty else { continue }

            var found: [CGWindowID: AXUIElement] = [:]
            var unknown = Set<CGWindowID>()
            for wid in cgIDs {
                if let cached = cache[wid] { if let el = cached { found[wid] = el } }
                else { unknown.insert(wid) }
            }

            if !unknown.isEmpty {
                let axApp = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(axApp, 1.0)
                let els: [AXUIElement] = AX.attr(axApp, kAXWindowsAttribute) ?? []
                for el in els { if let wid = AX.windowID(el), unknown.remove(wid) != nil { found[wid] = el } }
                var stillMissing = unknown
                if !stillMissing.isEmpty { remoteElements(pid: pid, wanted: &stillMissing, into: &found) }
                // Classify newly discovered ids once and cache the verdict.
                for wid in unknown {
                    if let el = found[wid], AX.isStandardWindow(el) { cache[wid] = .some(el) }
                    else { cache[wid] = .some(nil); found[wid] = nil }
                }
            }

            let spaceMap = Spaces.spaces(forWindows: Array(found.keys))
            for (wid, el) in found {
                let minimized: Bool = AX.attr(el, kAXMinimizedAttribute) ?? false
                guard !minimized, let frame = AX.frame(el) else { continue }
                seen.insert(wid)
                windows.append(LiveWindow(
                    wid: wid, pid: pid,
                    bundleID: app.bundleIdentifier ?? app.localizedName ?? "?",
                    appName: app.localizedName ?? "?",
                    title: AX.attr(el, kAXTitleAttribute) ?? "",
                    frame: frame, element: el,
                    spaceIDs: spaceMap[wid] ?? []))
            }
        }
        // Forget windows that no longer exist.
        let alive = Set(cg.values.flatMap { $0 })
        cache = cache.filter { alive.contains($0.key) }
        return windows.sorted { ($0.bundleID, $0.wid) < ($1.bundleID, $1.wid) }
    }
}
