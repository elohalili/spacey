import AppKit
import CPrivate

/// Matches saved windows to live ones and puts each back on its display, Space and frame.
final class Restorer {
    struct Settings {
        var stepDelay: TimeInterval = 0.25       // pause between synthetic events
        var spaceSwitchTimeout: TimeInterval = 2 // max wait for a Space animation
    }

    var settings = Settings()
    var cancelled = false
    let scanner: WindowScanner

    init(scanner: WindowScanner) { self.scanner = scanner }

    // MARK: Matching

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static func score(_ s: SavedWindow, _ w: LiveWindow) -> Double {
        guard s.bundleID == w.bundleID else { return -1 }
        var sc = 0.0
        if !s.title.isEmpty && s.title == w.title { sc += 1000 }
        else {
            let a = words(s.title), b = words(w.title)
            if !a.isEmpty || !b.isEmpty { sc += 400 * Double(a.intersection(b).count) / Double(max(a.union(b).count, 1)) }
        }
        let dw = abs(s.frame.width - w.frame.width), dh = abs(s.frame.height - w.frame.height)
        sc += max(0, 200 - (dw + dh) / 4)
        let dist = hypot(s.frame.minX - w.frame.minX, s.frame.minY - w.frame.minY)
        sc += max(0, 100 - dist / 20)
        return sc
    }

    /// Greedy best-score assignment. Every pair shares the same app.
    static func match(_ saved: [SavedWindow], _ live: [LiveWindow]) -> [(SavedWindow, LiveWindow)] {
        var candidates: [(Double, Int, Int)] = []
        for (i, s) in saved.enumerated() {
            for (j, w) in live.enumerated() {
                let sc = score(s, w)
                if sc >= 0 { candidates.append((sc, i, j)) }
            }
        }
        candidates.sort { $0.0 > $1.0 }
        var usedS = Set<Int>(), usedL = Set<Int>(), out: [(SavedWindow, LiveWindow)] = []
        for (_, i, j) in candidates where !usedS.contains(i) && !usedL.contains(j) {
            usedS.insert(i); usedL.insert(j)
            out.append((saved[i], live[j]))
        }
        return out
    }

    /// Saved display -> current display (UUID first, then built-in/external role).
    static func mapDisplays(_ saved: [SavedDisplay], _ now: [DisplayInfo]) -> [String: DisplayInfo] {
        var out: [String: DisplayInfo] = [:]
        var free = now
        for s in saved {
            if let i = free.firstIndex(where: { $0.uuid == s.uuid }) { out[s.uuid] = free.remove(at: i) }
        }
        for s in saved where out[s.uuid] == nil {
            if let i = free.firstIndex(where: { $0.isBuiltin == s.isBuiltin }) ?? (free.isEmpty ? nil : 0) {
                out[s.uuid] = free.remove(at: i)
            } else if let main = now.first {
                out[s.uuid] = main
            }
        }
        return out
    }

    // MARK: Space switching

    private func display(_ uuid: String) -> DisplayInfo? { Spaces.displays().first { $0.uuid == uuid } }

    private func displayOf(space sid: UInt64) -> DisplayInfo? {
        Spaces.displays().first { d in d.spaces.contains { $0.id == sid } }
    }

    private func waitForSpaceChange(_ d: DisplayInfo, from old: UInt64) -> Bool {
        let end = Date().addingTimeInterval(settings.spaceSwitchTimeout)
        while Date() < end {
            if Spaces.currentSpace(of: d) != old {
                usleep(useconds_t(settings.stepDelay * 1_000_000))  // let the animation settle
                return true
            }
            usleep(50_000)
        }
        return false
    }

    /// Press the Space shortcut once on display `d`; returns false if nothing moved.
    private func step(_ d: DisplayInfo, right: Bool) -> Bool {
        let hk = Input.spaceHotkey(right: right)
        let before = Spaces.currentSpace(of: d)
        Input.press(hk)
        return waitForSpaceChange(d, from: before)
    }

    /// Makes `spaceID` the visible Space on its display using the keyboard shortcuts.
    @discardableResult
    func switchTo(space spaceID: UInt64) -> Bool {
        guard let d = displayOf(space: spaceID) else { return false }
        for _ in 0..<12 {
            guard let fresh = display(d.uuid) else { return false }
            let curID = Spaces.currentSpace(of: fresh)
            if curID == spaceID { return true }
            guard let cur = fresh.position(of: curID), let target = fresh.position(of: spaceID) else { return false }
            // Keyboard shortcuts act on the display under the cursor.
            let c = Input.cursor
            if !fresh.bounds.contains(c) { Input.warp(CGPoint(x: fresh.bounds.midX, y: fresh.bounds.midY)); usleep(100_000) }
            if !step(fresh, right: target > cur) {
                Log.info("  space shortcut did not switch display \(fresh.uuid.prefix(8)); check System Settings > Keyboard > Shortcuts > Mission Control")
                return false
            }
        }
        return Spaces.currentSpace(of: d) == spaceID
    }

    // MARK: Moving one window

    private func currentSpaces(_ wid: CGWindowID) -> [UInt64] { Spaces.spaces(forWindows: [wid])[wid] ?? [] }

    private func raise(_ w: LiveWindow) {
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        // Custom-titlebar apps (Chrome, Spotify) only start a drag in their focused window.
        AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(w.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let activate = { _ = NSRunningApplication(processIdentifier: w.pid)?.activate() }
        if Thread.isMainThread { activate() } else { DispatchQueue.main.sync(execute: activate) }
        usleep(150_000)
    }

    private static let rejectedRoles: Set<String> = [
        "AXButton", "AXRadioButton", "AXTab", "AXTextField", "AXTextArea", "AXPopUpButton", "AXMenuButton",
        "AXCheckBox", "AXLink", "AXComboBox", "AXSearchField", "AXSlider", "AXMenuBar", "AXMenuBarItem",
        "AXSegmentedControl", "AXIncrementor"]

    /// Candidate title-bar points, most likely draggable first.
    private func grabCandidates(_ w: LiveWindow, frame f: CGRect) -> [CGPoint] {
        var ys: [CGFloat] = [f.minY + 12, f.minY + 22, f.minY + 8]
        if let zoom: AXUIElement = AX.attr(w.element, kAXZoomButtonAttribute), let zf = AX.frame(zoom) {
            ys.insert(zf.midY, at: 0)   // tall unified toolbars (macOS 26) put buttons lower
        }
        let xs: [CGFloat] = [f.midX, f.minX + f.width * 0.35, f.minX + f.width * 0.65, f.maxX - 120,
                             f.minX + f.width * 0.8, f.minX + 100]
        var out: [CGPoint] = []
        for y in ys { for x in xs where x > f.minX + 80 && x < f.maxX - 30 { out.append(CGPoint(x: x, y: y)) } }

        // Empty window-frame area around the traffic-light buttons: draggable in every app.
        var gaps: [CGPoint] = []
        let btns: [CGRect] = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].compactMap {
            (AX.attr(w.element, $0) as AXUIElement?).flatMap { AX.frame($0) }
        }.sorted { $0.minX < $1.minX }
        if let first = btns.first, let last = btns.last {
            let minY = f.minY + 6   // stay below the top resize edge
            let between = zip(btns, btns.dropFirst()).map { ($0.maxX + $1.minX) / 2 }
            let aboveY = max(minY, first.minY - 4), belowY = first.maxY + 4
            var raw: [CGPoint] = []
            raw += between.map { CGPoint(x: $0, y: first.midY) }               // between buttons
            raw.append(CGPoint(x: first.minX - 5, y: first.midY))              // left of close
            raw += between.map { CGPoint(x: $0, y: aboveY) }                   // above gaps
            raw.append(CGPoint(x: first.midX, y: aboveY))                      // above buttons
            raw.append(CGPoint(x: last.midX, y: aboveY))
            raw += between.map { CGPoint(x: $0, y: belowY) }                   // below gaps
            raw.append(CGPoint(x: first.midX, y: belowY))
            raw.append(CGPoint(x: first.minX - 5, y: belowY))
            gaps = raw.filter { $0.x > f.minX + 3 && $0.y >= minY }
        }

        if !gaps.isEmpty { return gaps }
        let sys = AXUIElementCreateSystemWide()   // never click around inside apps that have real buttons
        return out.filter { p in
            var el: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return true }
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            if Self.rejectedRoles.contains(role) { return false }
            let owner: AXUIElement? = role == kAXWindowRole ? el : AX.attr(el, kAXWindowAttribute)
            if let owner, let id = AX.windowID(owner), id != w.wid { return false }
            return true
        }
    }

    /// Presses the title bar and verifies with a short drag that the window follows.
    /// Returns the point now held down, or nil (button released) if no candidate worked.
    private func grab(_ w: LiveWindow, frame: CGRect) -> CGPoint? {
        for (n, p) in grabCandidates(w, frame: frame).prefix(12).enumerated() {
            if n > 0 { usleep(800_000) }   // longer than the double-click interval
            Input.releaseModifiers()
            Input.hover(to: p)
            Input.mouse(.leftMouseDown, at: p, window: w.wid)
            usleep(150_000)
            for i in 1...6 { Input.mouse(.leftMouseDragged, at: CGPoint(x: p.x + CGFloat(i * 5), y: p.y), window: w.wid); usleep(25_000) }
            usleep(150_000)
            let moved = (WS.bounds(w.wid)?.minX ?? frame.minX) - frame.minX
            var el: AXUIElement?
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el)
            Log.info("    try \(n) \(p) role=\(el.flatMap { AX.attr($0, kAXRoleAttribute) as String? } ?? "?") moved=\(moved) visible=\(Spaces.displays().contains { Spaces.currentSpace(of: $0) == (w.spaceIDs.first ?? 0) })")
            if moved > 3 {
                // Drag back so the window ends where it started, still held.
                for i in (0..<6).reversed() { Input.mouse(.leftMouseDragged, at: CGPoint(x: p.x + CGFloat(i * 5), y: p.y), window: w.wid); usleep(25_000) }
                usleep(100_000)
                Log.info("    grabbed at candidate \(n) \(p)")
                return p
            }
            Input.mouse(.leftMouseUp, at: CGPoint(x: p.x + 30, y: p.y), window: w.wid)
            usleep(150_000)
            if abs(moved) > 1 { AX.setPosition(w.element, frame.origin); usleep(100_000) }
        }
        return nil
    }

    /// Puts window `w` on user space `index` of display `target`.
    func move(_ w: LiveWindow, to target: DisplayInfo, spaceIndex index: Int) -> Bool {
        guard let targetSpace = target.userSpaces[safe: index] else { return false }
        var spaces = currentSpaces(w.wid)
        if spaces == [targetSpace.id] { return true }
        guard spaces.count == 1, let here = spaces.first else {
            Log.info("  \(w.appName): on \(spaces.count) spaces, skipping")
            return false
        }

        // 1. Show the window's current Space so it can be grabbed.
        if !switchTo(space: here) { raise(w) }
        guard Spaces.displays().contains(where: { Spaces.currentSpace(of: $0) == here }) else {
            Log.info("  \(w.appName): could not reach its current space"); return false
        }

        // 2. Bring it onto the target display, fully visible, so the title bar is grabbable.
        let area = Geometry.visibleFrame(of: target.id)
        var frame = AX.frame(w.element) ?? w.frame
        if !area.contains(frame) {
            frame = Geometry.clamp(frame, into: area)
            AX.setFrame(w.element, frame)
            usleep(200_000)
            frame = AX.frame(w.element) ?? frame
        }
        spaces = currentSpaces(w.wid)
        if spaces == [targetSpace.id] { return true }
        guard let fresh = display(target.uuid), let from = spaces.first, let fromPos = fresh.position(of: from),
              let toPos = fresh.position(of: targetSpace.id) else {
            Log.info("  \(w.appName): not on target display after reposition"); return false
        }
        if Spaces.currentSpace(of: fresh) != from { switchTo(space: from) }

        // 3. Hold the title bar and walk the Spaces; the window travels with the cursor.
        raise(w)
        let saved = Input.cursor
        guard let p = grab(w, frame: AX.frame(w.element) ?? frame) else {
            Log.info("  \(w.appName) \"\(w.title.prefix(40))\": no draggable title-bar point found")
            Input.warp(saved)
            return false
        }
        let right = toPos > fromPos
        for _ in 0..<abs(toPos - fromPos) {
            let ok = step(fresh, right: right)
            Log.info("    step \(right ? "right" : "left"): switched=\(ok) now=\(Spaces.currentSpace(of: fresh)) window=\(currentSpaces(w.wid))")
            if !ok { break }
        }
        Input.mouse(.leftMouseUp, at: p, window: w.wid)
        usleep(200_000)
        Input.warp(saved)

        let ok = currentSpaces(w.wid) == [targetSpace.id]
        Log.info("  \(w.appName) \"\(w.title.prefix(40))\": space \(fromPos)->\(toPos) \(ok ? "ok" : "FAILED")")
        return ok
    }

    // MARK: Full restore

    struct Report: CustomStringConvertible {
        var matched = 0, unmatched = 0, moved = 0, failed = 0, alreadyOK = 0
        var description: String {
            "matched \(matched), moved \(moved), already ok \(alreadyOK), failed \(failed), not found \(unmatched)"
        }
    }

    func restore(_ snap: Snapshot) -> Report {
        cancelled = false
        var report = Report()
        let live = scanner.scan()
        let displays = Spaces.displays()
        let dmap = Self.mapDisplays(snap.displays, displays)
        let pairs = Self.match(snap.windows, live)
        report.matched = pairs.count
        report.unmatched = snap.windows.count - pairs.count
        Log.info("restore: snapshot \(snap.date) — \(snap.windows.count) saved, \(live.count) live, \(pairs.count) matched")

        for d in snap.displays {
            if let now = dmap[d.uuid], now.userSpaces.count < d.userSpaceCount {
                Log.info("  display \(now.uuid.prefix(8)) has \(now.userSpaces.count) spaces, snapshot had \(d.userSpaceCount): add spaces in Mission Control")
            }
        }

        let originalCursor = Input.cursor
        typealias Plan = (saved: SavedWindow, live: LiveWindow, display: DisplayInfo, index: Int)
        let plans: [Plan] = pairs.compactMap { s, w in
            guard let d = dmap[s.displayUUID], !d.userSpaces.isEmpty else { return nil }
            return (s, w, d, min(s.spaceIndex, d.userSpaces.count - 1))
        }

        // Phase 1: Spaces. Order by target so the Space walks stay short.
        for p in plans.sorted(by: { ($0.display.uuid, $0.index) < ($1.display.uuid, $1.index) }) {
            if cancelled { Log.info("restore cancelled"); break }
            let target = p.display.userSpaces[p.index].id
            if currentSpaces(p.live.wid) == [target] { report.alreadyOK += 1; continue }
            if move(p.live, to: p.display, spaceIndex: p.index) { report.moved += 1 } else { report.failed += 1 }
        }

        // Phase 2: frames, translated if the display moved, and always kept on screen.
        for p in plans where !cancelled {
            var f = p.saved.frame
            if let sd = snap.displays.first(where: { $0.uuid == p.saved.displayUUID }) {
                f.origin.x += p.display.bounds.minX - sd.bounds.minX
                f.origin.y += p.display.bounds.minY - sd.bounds.minY
            }
            f = Geometry.clamp(f, into: Geometry.visibleFrame(of: p.display.id))
            AX.setFrame(p.live.element, f)
            if let now = AX.frame(p.live.element), abs(now.minX - f.minX) > 4 || abs(now.minY - f.minY) > 4 {
                // Some apps ignore AX while their Space is hidden: show it and retry.
                switchTo(space: p.display.userSpaces[p.index].id)
                AX.setFrame(p.live.element, f)
            }
        }

        // Phase 3: return each display to the Space the user was on.
        for d in snap.displays where !cancelled {
            if let now = dmap[d.uuid], let idx = d.currentUserIndex, let s = now.userSpaces[safe: idx] {
                switchTo(space: s.id)
            }
        }
        Input.warp(originalCursor)
        rescueOffscreen()
        Log.info("restore done: \(report)")
        return report
    }

    /// Pulls any window whose title bar is unreachable back onto the main display.
    @discardableResult
    func rescueOffscreen() -> Int {
        var n = 0
        let main = Geometry.visibleFrame(of: CGMainDisplayID())
        for w in scanner.scan() where !Geometry.titleBarVisible(w.frame) {
            // Prefer the display that holds the window's Space.
            let d = w.spaceIDs.first.flatMap { displayOf(space: $0) }
            let area = d.map { Geometry.visibleFrame(of: $0.id) } ?? main
            var f = Geometry.clamp(w.frame, into: area)
            f.origin.x = area.midX - f.width / 2
            f.origin.y = area.midY - f.height / 2
            AX.setFrame(w.element, f)
            Log.info("  rescued off-screen window \(w.appName) \"\(w.title.prefix(40))\"")
            n += 1
        }
        return n
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
