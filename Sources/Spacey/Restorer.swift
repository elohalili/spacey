import AppKit
import CPrivate

/// What worked last time, per app: grab point, whether it needs focus, whether AX can move it across displays.
enum AppMemory {
    private static let ud = UserDefaults.standard
    private static func key(_ kind: String, _ bundle: String) -> String { "mem.\(kind).\(bundle)" }
    static func grabIndex(_ b: String) -> Int? { ud.object(forKey: key("grab", b)) as? Int }
    static func setGrabIndex(_ b: String, _ i: Int?) { ud.set(i, forKey: key("grab", b)) }
    static func needsFocus(_ b: String) -> Bool { ud.object(forKey: key("focus", b)) as? Bool ?? true }
    static func setNeedsFocus(_ b: String, _ v: Bool) { ud.set(v, forKey: key("focus", b)) }
    /// Whether the app accepts being moved to another display through Accessibility (no mouse).
    /// nil = unknown, try it. Only `axStrikes` misses in a row turn it off, so one hiccup
    /// (a busy app, a slow display) can't push an app onto the slower drag path for good.
    static let axStrikes = 2
    static func axMove(_ b: String) -> Bool? { ud.object(forKey: key("ax", b)) as? Bool }
    static func setAXMove(_ b: String, _ v: Bool) {
        if v {
            ud.set(true, forKey: key("ax", b))
            ud.removeObject(forKey: key("axfail", b))
        } else {
            let fails = ud.integer(forKey: key("axfail", b)) + 1
            ud.set(fails, forKey: key("axfail", b))
            if fails >= axStrikes { ud.set(false, forKey: key("ax", b)) } else { ud.removeObject(forKey: key("ax", b)) }
        }
    }
}

/// Matches saved windows to live ones and puts each back on its display, Space and frame.
final class Restorer {
    struct Settings {
        var stepDelay: TimeInterval = 0.25       // pause between synthetic events
        var spaceSwitchTimeout: TimeInterval = 2 // max wait for a Space animation
    }

    var settings = Settings()
    var cancelled = false
    /// True when the last carry() moved the window with AX only (no mouse).
    private(set) var lastCarryUsedAX = false
    /// Finish on the Spaces the user was viewing when the layout was saved (costs extra switches).
    var endOnSavedSpaces: Bool { UserDefaults.standard.object(forKey: "endOnSavedSpaces") as? Bool ?? true }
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
                pause(UInt32(settings.stepDelay * 1_000_000))  // let the animation settle
                return true
            }
            usleep(50_000)   // polling, not a pause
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

    /// Global "Desktop n" number of a user space (Mission Control numbers desktops across displays).
    static func desktopNumber(of spaceID: UInt64, in ds: [DisplayInfo]) -> Int? {
        var n = 0
        for d in ds {
            if let i = d.userIndex(of: spaceID) { return n + i + 1 }
            n += d.userSpaces.count
        }
        return nil
    }

    /// Number of shortcut presses to go from user space a to b on display d (1 when ⌃N jumps are enabled).
    static func stepCount(_ ds: [DisplayInfo], _ d: Int, _ a: Int, _ b: Int) -> Int {
        guard a != b, let sa = ds[d].userSpaces[safe: a], let sb = ds[d].userSpaces[safe: b],
              let pa = ds[d].position(of: sa.id), let pb = ds[d].position(of: sb.id) else { return abs(a - b) }
        if let n = desktopNumber(of: sb.id, in: ds), Input.desktopHotkey(n) != nil { return 1 }
        return abs(pa - pb)
    }

    /// One ⌃N press straight to `spaceID`, if that shortcut is enabled. Works while a window is held.
    private func jump(to spaceID: UInt64, on d: DisplayInfo) -> Bool {
        guard let n = Self.desktopNumber(of: spaceID, in: Spaces.displays()), let hk = Input.desktopHotkey(n) else { return false }
        let before = Spaces.currentSpace(of: d)
        Input.press(hk)
        return waitForSpaceChange(d, from: before) && Spaces.currentSpace(of: d) == spaceID
    }

    /// Makes `spaceID` the visible Space on its display (⌃N jump if enabled, else ⌃←/→ steps).
    @discardableResult
    func switchTo(space spaceID: UInt64) -> Bool {
        guard let d = displayOf(space: spaceID) else { return false }
        if Spaces.currentSpace(of: d) == spaceID { return true }
        if jump(to: spaceID, on: d) { return true }
        for _ in 0..<12 {
            guard let fresh = display(d.uuid) else { return false }
            let curID = Spaces.currentSpace(of: fresh)
            if curID == spaceID { return true }
            guard let cur = fresh.position(of: curID), let target = fresh.position(of: spaceID) else { return false }
            // Keyboard shortcuts act on the display under the cursor.
            let c = Input.cursor
            if !fresh.bounds.contains(c) { Input.warp(CGPoint(x: fresh.bounds.midX, y: fresh.bounds.midY)); pause(100_000) }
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
        guard AppMemory.needsFocus(w.bundleID) else { return }
        // A background app can't activate others with NSRunningApplication.activate() (macOS 14+
        // cooperative activation); AXFrontmost works for any trusted process.
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        // Custom-titlebar apps (Chrome, Spotify) only start a drag in their focused window.
        AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(w.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let activate = { _ = NSRunningApplication(processIdentifier: w.pid)?.activate() }
        if Thread.isMainThread { activate() } else { DispatchQueue.main.sync(execute: activate) }
        pause(250_000)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
        let focused: AXUIElement? = AX.attr(app, kAXFocusedWindowAttribute)
        if !front || focused.flatMap({ AX.windowID($0) }) != w.wid {
            Log.info("    focus: frontmost=\(front) focusedWindow=\(focused.flatMap { AX.windowID($0) } ?? 0) want=\(w.wid)")
        }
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

    /// Read-only: what sits under each grab candidate of `w` (no clicks). For the `grabinfo` command.
    func describeGrab(_ w: LiveWindow) -> String {
        let d = w.spaceIDs.count == 1 ? w.spaceIDs.first.flatMap { displayOf(space: $0) } : nil
        var lines = ["\(w.appName) wid=\(w.wid) frame=\(w.frame) space-display=\(d.map { $0.isBuiltin ? "built-in" : "external" } ?? "?")"
                     + " titleBarOnItsDisplay=\(Geometry.titleBarVisible(w.frame, on: d?.id))"
                     + " remembered=\(AppMemory.grabIndex(w.bundleID).map(String.init) ?? "-") needsFocus=\(AppMemory.needsFocus(w.bundleID))"]
        let sys = AXUIElementCreateSystemWide()
        for (i, p) in grabCandidates(w, frame: AX.frame(w.element) ?? w.frame).enumerated() {
            var el: AXUIElement?
            AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el)
            let role = el.flatMap { AX.attr($0, kAXRoleAttribute) as String? } ?? "none"
            let owner: AXUIElement? = el.flatMap { role == kAXWindowRole ? $0 : AX.attr($0, kAXWindowAttribute) }
            var pid: pid_t = 0
            if let el { AXUIElementGetPid(el, &pid) }
            let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?"
            let wid = owner.flatMap { AX.windowID($0) }
            lines.append("  [\(i)] \(p): \(role) in \(app) window \(wid.map(String.init) ?? "?")\(wid == w.wid ? "" : "  <- NOT this window")")
        }
        return lines.joined(separator: "\n")
    }

    /// Presses the title bar and verifies with a short drag that the window follows.
    /// Returns the point now held down, or nil (button released) if no candidate worked.
    /// Result of pressing on a window: where the button is held, and whether it was verified.
    struct Grip { let point: CGPoint; let verified: Bool }

    /// Presses the window frame. Fast path: reuse the point that worked last time for this app,
    /// no test wiggle (the drop is verified instead). Otherwise test candidates with a 30 px drag.
    private func grab(_ w: LiveWindow, frame: CGRect, maxTries: Int, used: inout Int) -> Grip? {
        let candidates = grabCandidates(w, frame: frame)
        if let k = AppMemory.grabIndex(w.bundleID), let p = candidates[safe: k] {
            used += 1
            Input.releaseModifiers()
            Input.hover(to: p)
            Input.mouse(.leftMouseDown, at: p, window: w.wid)
            pause(120_000)
            return Grip(point: p, verified: false)
        }
        for (n, p) in candidates.prefix(maxTries).enumerated() {
            used += 1
            if n > 0 { pause(800_000) }   // keep attempts apart so they never read as a double-click
            Input.releaseModifiers()
            Input.hover(to: p)
            Input.mouse(.leftMouseDown, at: p, window: w.wid)
            pause(150_000)
            for i in 1...6 { Input.mouse(.leftMouseDragged, at: CGPoint(x: p.x + CGFloat(i * 5), y: p.y), window: w.wid); pause(25_000) }
            pause(150_000)
            let moved = (WS.bounds(w.wid)?.minX ?? frame.minX) - frame.minX
            if moved > 3 {
                // Drag back so the window ends where it started, still held.
                for i in (0..<6).reversed() { Input.mouse(.leftMouseDragged, at: CGPoint(x: p.x + CGFloat(i * 5), y: p.y), window: w.wid); pause(25_000) }
                pause(60_000)
                var el: AXUIElement?
                AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el)
                let role = el.flatMap { AX.attr($0, kAXRoleAttribute) as String? } ?? "?"
                AppMemory.setGrabIndex(w.bundleID, n)
                // Plain window frame under the cursor = AppKit handles the drag, no focus needed.
                AppMemory.setNeedsFocus(w.bundleID, role != kAXWindowRole)
                Log.info("    learned grab for \(w.appName): candidate \(n), role \(role)")
                return Grip(point: p, verified: true)
            }
            Input.mouse(.leftMouseUp, at: CGPoint(x: p.x + 30, y: p.y), window: w.wid)
            pause(150_000)
            Log.info("    grab \(w.appName) candidate \(n) at \(p): moved \(moved), frame now \(WS.bounds(w.wid).map { "\($0)" } ?? "?")")
            if abs(moved) > 1 { AX.setPosition(w.element, frame.origin); pause(100_000) }
        }
        return nil
    }

    private func dragPath(_ a: CGPoint, _ b: CGPoint, wid: CGWindowID, steps: Int = 12) {
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            Input.mouse(.leftMouseDragged, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), window: wid)
            pause(15_000)
        }
    }

    /// Puts window `w` on user space `index` of display `target`, ending near `desired`.
    /// Max attempts per window: grab points tried plus carries that didn't land.
    static let maxTries = 3

    func move(_ w: LiveWindow, to target: DisplayInfo, spaceIndex index: Int, desired: CGRect? = nil) -> Bool {
        var used = 0
        while used < Self.maxTries {
            if attemptMove(w, to: target, spaceIndex: index, desired: desired, budget: Self.maxTries - used, used: &used) { return true }
            if used < Self.maxTries { Log.info("    retrying \(w.appName) (try \(used + 1)/\(Self.maxTries))") }
        }
        Log.info("  \(w.appName) \"\(w.title.prefix(40))\": giving up after \(Self.maxTries) tries")
        return false
    }

    private func attemptMove(_ w: LiveWindow, to target: DisplayInfo, spaceIndex index: Int, desired: CGRect?,
                             budget: Int, used: inout Int) -> Bool {
        guard let targetSpace = target.userSpaces[safe: index] else { return false }
        let spaces = currentSpaces(w.wid)
        if spaces == [targetSpace.id] { return true }
        guard spaces.count == 1, let here = spaces.first, let source = displayOf(space: here) else {
            Log.info("  \(w.appName): on \(spaces.count) spaces, skipping")
            used = Self.maxTries   // can't be fixed by retrying
            return false
        }

        // 1. Show the window's current Space so it can be grabbed.
        if !switchTo(space: here) { raise(w) }
        guard Spaces.currentSpace(of: source) == here else {
            Log.info("  \(w.appName): could not reach its current space"); used += 1; return false
        }

        let ok = carry(w, from: source, to: target, walkTo: targetSpace.id, drop: desired, budget: budget, used: &used)
            && currentSpaces(w.wid) == [targetSpace.id]
        Log.info("  \(w.appName) \"\(w.title.prefix(40))\": -> display \(target.isBuiltin ? "built-in" : "external") space \(index) \(ok ? "ok" : "FAILED (now \(currentSpaces(w.wid)))")")
        return ok
    }

    /// Core gesture. `w` must be on the visible Space of `source`. Holds it, drags it onto `target`
    /// if that is another display (it lands on target's visible Space), walks `target` to `walkTo`
    /// while holding, drops, then applies `drop` as the exact frame. Returns false if it couldn't grab.
    func carry(_ w: LiveWindow, from source: DisplayInfo, to target: DisplayInfo, walkTo: UInt64?,
               drop: CGRect?, budget: Int, used: inout Int) -> Bool {
        lastCarryUsedAX = false
        var frame = AX.frame(w.element) ?? w.frame

        // Shortcut: plain display change with an app that accepts AX repositioning (no mouse at all).
        if source.uuid != target.uuid && walkTo == nil && AppMemory.axMove(w.bundleID) != false {
            let area = Geometry.visibleFrame(of: target.id)
            let dest = Geometry.clamp(drop ?? CGRect(origin: CGPoint(x: area.minX + 40, y: area.minY), size: frame.size), into: area)
            let targetSpace = Spaces.currentSpace(of: target)
            AX.setFrame(w.element, dest)
            pause(150_000)
            let landed = currentSpaces(w.wid) == [targetSpace] && (WS.bounds(w.wid).map { target.bounds.intersects($0) } ?? false)
            AppMemory.setAXMove(w.bundleID, landed)
            Log.info("    AX move for \(w.appName): \(landed ? "ok" : "missed") -> \(AppMemory.axMove(w.bundleID).map { "\($0)" } ?? "will retry")")
            if landed { used += 1; lastCarryUsedAX = true; return true }
            AX.setFrame(w.element, frame)   // undo whatever half-move happened
            pause(100_000)
            frame = AX.frame(w.element) ?? frame
        }

        // Make sure its title bar is reachable on the display that shows its Space.
        if !Geometry.titleBarVisible(frame, on: source.id) {
            Log.info("    \(w.appName): title bar not on its Space's display, pulling it back")
            frame = Geometry.clamp(frame, into: Geometry.visibleFrame(of: source.id))
            AX.setFrame(w.element, frame)
            pause(200_000)
            frame = AX.frame(w.element) ?? frame
        }

        raise(w)
        let saved = Input.cursor
        let before = used
        guard let grip = grab(w, frame: frame, maxTries: max(budget, 1), used: &used) else {
            Log.info("  \(w.appName) \"\(w.title.prefix(40))\": no draggable title-bar point found")
            Input.warp(saved)
            return false
        }
        if used == before { used += 1 }
        var p = grip.point

        if source.uuid != target.uuid {
            // Drag it to the other display by hand; it lands on that display's visible Space.
            let area = Geometry.visibleFrame(of: target.id)
            let dest = Geometry.clamp(drop ?? CGRect(origin: CGPoint(x: area.minX + 40, y: area.minY), size: frame.size), into: area)
            var q = CGPoint(x: dest.minX + (p.x - frame.minX), y: dest.minY + (p.y - frame.minY))
            q.x = min(max(q.x, area.minX + 10), area.maxX - 10)
            q.y = min(max(q.y, area.minY + 5), area.maxY - 10)
            dragPath(p, q, wid: w.wid)
            pause(150_000)
            p = q
        } else if !grip.verified {
            // Same display, unverified grip: a few pixels of movement start the window drag.
            for i in 1...3 { Input.mouse(.leftMouseDragged, at: CGPoint(x: p.x + CGFloat(i * 3), y: p.y), window: w.wid); pause(15_000) }
            p.x += 9
            pause(60_000)
        }

        // Walk the target display to `walkTo` while holding: one ⌃N jump if enabled, else ⌃←/→ steps.
        if let walkTo, let fresh = display(target.uuid), Spaces.currentSpace(of: fresh) != walkTo {
            if !jump(to: walkTo, on: fresh),
               let toPos = fresh.position(of: walkTo), let fromPos = fresh.position(of: Spaces.currentSpace(of: fresh)) {
                let right = toPos > fromPos
                for _ in 0..<abs(toPos - fromPos) { if !step(fresh, right: right) { break } }
            }
        }
        Input.mouse(.leftMouseUp, at: p, window: w.wid)
        pause(150_000)
        if let drop { AX.setFrame(w.element, drop) }   // visible now: exact frame is cheap
        Input.warp(saved)

        // An unverified (remembered) grip that didn't take: forget it so the next try re-learns.
        if !grip.verified {
            let expected = walkTo ?? Spaces.currentSpace(of: target)
            if currentSpaces(w.wid) != [expected] {
                Log.info("    remembered grab for \(w.appName) didn't take; re-learning")
                AppMemory.setGrabIndex(w.bundleID, nil)
            }
        }
        return true
    }

    // MARK: Planned execution

    /// Where a managed window must end up.
    struct Goal {
        let live: LiveWindow
        let display: DisplayInfo
        let index: Int
        let frame: CGRect
    }

    /// Location of a window as (display index, user-space index), or nil if sticky / fullscreen / gone.
    private func locate(_ wid: CGWindowID, in ds: [DisplayInfo]) -> PLoc? {
        let sp = currentSpaces(wid)
        guard sp.count == 1 else { return nil }
        for (i, d) in ds.enumerated() { if let u = d.userIndex(of: sp[0]) { return PLoc(d: i, s: u) } }
        return nil
    }

    /// Plans with `Planner`, executes action by action, and replans from live state whenever
    /// reality deviates (failed grab, window moved by an app, etc.). Max 3 tries per window.
    func executePlanned(_ goals: [Goal], finalViews: [String: Int]) {
        var tries: [CGWindowID: Int] = [:]
        let byWid = Dictionary(uniqueKeysWithValues: goals.map { ($0.live.wid, $0) })
        var parkCount = 0

        for round in 0..<40 {
            if cancelled { Log.info("restore cancelled"); return }
            let ds = Spaces.displays()
            let idx = Dictionary(uniqueKeysWithValues: ds.enumerated().map { ($1.uuid, $0) })
            var locs: [UInt32: PLoc] = [:], targets: [UInt32: PLoc] = [:]
            for g in goals where (tries[g.live.wid] ?? 0) < Self.maxTries {
                guard let di = idx[g.display.uuid], let l = locate(g.live.wid, in: ds) else { continue }
                locs[g.live.wid] = l
                targets[g.live.wid] = PLoc(d: di, s: g.index)
            }
            let views = ds.map { $0.userIndex(of: Spaces.currentSpace(of: $0)) ?? 0 }
            var input = PlanInput(
                views: views,
                finalViews: ds.map { finalViews[$0.uuid] },
                locs: locs, targets: targets,
                steps: { d, a, b in Self.stepCount(ds, d, a, b) },
                spaceCounts: ds.map { $0.userSpaces.count })
            for wid in locs.keys { if let g = byWid[wid], AppMemory.axMove(g.live.bundleID) != false { input.dragCost[wid] = 0.15 } }

            let t0 = Date()
            guard let plan = Planner(input).solve() else {
                Log.info("planner: no plan found, falling back to one-by-one moves")
                for (wid, t) in targets where locs[wid] != t {
                    if let g = byWid[wid] { _ = move(g.live, to: g.display, spaceIndex: g.index, desired: g.frame) }
                }
                return
            }
            if plan.actions.isEmpty { return }
            Log.info(String(format: "plan (round %d, %.0f ms, est %.1f s): ", round, Date().timeIntervalSince(t0) * 1000, plan.cost)
                     + plan.actions.map { "\($0)" }.joined(separator: "; "))

            var deviated = false
            for action in plan.actions {
                if cancelled { return }
                let start = Date()
                switch action {
                case let .drag(wid, to, park):
                    guard let g = byWid[wid], let from = locate(wid, in: ds) else { deviated = true; break }
                    let src = ds[from.d], dst = ds[to.d]
                    let dstSpace = dst.userSpaces[to.s].id
                    // Preconditions: both Spaces visible (the plan should already guarantee this).
                    if Spaces.currentSpace(of: src) != src.userSpaces[from.s].id { switchTo(space: src.userSpaces[from.s].id) }
                    if Spaces.currentSpace(of: dst) != dstSpace { switchTo(space: dstSpace) }
                    var drop = g.frame
                    if park {
                        // Cascade parked windows on the other display so their title bars stay grabbable.
                        let area = Geometry.visibleFrame(of: dst.id)
                        let size = CGSize(width: min(g.live.frame.width, area.width * 0.6), height: min(g.live.frame.height, area.height * 0.6))
                        drop = CGRect(origin: CGPoint(x: area.minX + 20 + CGFloat(parkCount % 8) * 40,
                                                      y: area.minY + CGFloat(parkCount % 8) * 40), size: size)
                        parkCount += 1
                    }
                    var used = tries[wid] ?? 0
                    let grabbed = carry(g.live, from: src, to: dst, walkTo: nil, drop: drop,
                                        budget: Self.maxTries - used, used: &used)
                    tries[wid] = used
                    let ok = grabbed && currentSpaces(wid) == [dstSpace]
                    if grabbed && !lastCarryUsedAX { PlanCosts.observe(drag: Date().timeIntervalSince(start)) }
                    Log.info("  \(park ? "park" : "drag") \(g.live.appName) \"\(g.live.title.prefix(30))\" -> \(dst.isBuiltin ? "built-in" : "external") s\(to.s): \(ok ? "ok" : "FAILED")")
                    if !ok { deviated = true }

                case let .view(d, x, carrying):
                    let disp = ds[d]
                    let spaceID = disp.userSpaces[x].id
                    if let wid = carrying, let g = byWid[wid], let from = locate(wid, in: ds) {
                        var used = tries[wid] ?? 0
                        let isGoal = g.display.uuid == disp.uuid && g.index == x
                        let grabbed = carry(g.live, from: ds[from.d], to: disp, walkTo: spaceID,
                                            drop: isGoal ? g.frame : nil, budget: Self.maxTries - used, used: &used)
                        tries[wid] = used
                        let ok = grabbed && currentSpaces(wid) == [spaceID]
                        Log.info("  view \(disp.isBuiltin ? "built-in" : "external") -> s\(x) carrying \(g.live.appName): \(ok ? "ok" : "FAILED")")
                        if !ok { deviated = true }
                    } else {
                        let steps = input.steps(d, views[d], x)
                        let ok = switchTo(space: spaceID)
                        if ok && steps > 0 { PlanCosts.observe(step: Date().timeIntervalSince(start) / Double(steps)) }
                        Log.info("  view \(disp.isBuiltin ? "built-in" : "external") -> s\(x): \(ok ? "ok" : "FAILED")")
                        if !ok { deviated = true }
                    }
                }
                if deviated { break }
            }
            if !deviated { return }   // plan completed as designed
            Log.info("  deviation: replanning from live state")
        }
    }

    /// Dry run: prints the plan for restoring `snap` from the current layout. Moves nothing.
    func dryRun(_ snap: Snapshot) -> String {
        let live = scanner.scan()
        let ds = Spaces.displays()
        let dmap = Self.mapDisplays(snap.displays, ds)
        let idx = Dictionary(uniqueKeysWithValues: ds.enumerated().map { ($1.uuid, $0) })
        var locs: [UInt32: PLoc] = [:], targets: [UInt32: PLoc] = [:], names: [UInt32: String] = [:]
        for (sw, lw) in Self.match(snap.windows, live) {
            guard let d = dmap[sw.displayUUID], let di = idx[d.uuid], !d.userSpaces.isEmpty,
                  let l = locate(lw.wid, in: ds) else { continue }
            locs[lw.wid] = l
            targets[lw.wid] = PLoc(d: di, s: min(sw.spaceIndex, d.userSpaces.count - 1))
            names[lw.wid] = lw.appName
        }
        var finals: [Int?] = Array(repeating: nil, count: ds.count)
        for d in snap.displays { if let now = dmap[d.uuid], let i = idx[now.uuid] { finals[i] = d.currentUserIndex } }
        var input = PlanInput(views: ds.map { $0.userIndex(of: Spaces.currentSpace(of: $0)) ?? 0 }, finalViews: finals,
                              locs: locs, targets: targets,
                              steps: { d, a, b in Self.stepCount(ds, d, a, b) },
                              spaceCounts: ds.map { $0.userSpaces.count })
        let bundles = Dictionary(uniqueKeysWithValues: live.map { ($0.wid, $0.bundleID) })
        for wid in locs.keys { if let b = bundles[wid], AppMemory.axMove(b) != false { input.dragCost[wid] = 0.15 } }
        var out = ds.enumerated().map { "d\($0) = \($1.isBuiltin ? "built-in" : "external"), viewing s\(input.views[$0])" }.joined(separator: "\n") + "\n"
        for (w, l) in locs.sorted(by: { $0.key < $1.key }) where l != targets[w] {
            out += "  \(names[w] ?? "?") \(w): \(l) -> \(targets[w]!)\n"
        }
        let t0 = Date()
        guard let plan = Planner(input).solve() else { return out + "no plan" }
        let naive = locs.filter { $0.value != targets[$0.key] }.count
        out += String(format: "plan: %d actions, est %.1f s (%.0f ms to compute; %d windows to move)\n",
                      plan.actions.count, plan.cost, Date().timeIntervalSince(t0) * 1000, naive)
        for a in plan.actions {
            switch a {
            case let .drag(w, to, park): out += "  \(park ? "park" : "drag") \(names[w] ?? "?") -> \(to)\n"
            case let .view(d, x, c): out += "  view d\(d) -> s\(x)" + (c.map { " carrying \(names[$0] ?? "?")" } ?? "") + "\n"
            }
        }
        return out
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

        func desiredFrame(_ p: Plan) -> CGRect {
            var f = p.saved.frame
            if let sd = snap.displays.first(where: { $0.uuid == p.saved.displayUUID }) {
                f.origin.x += p.display.bounds.minX - sd.bounds.minX
                f.origin.y += p.display.bounds.minY - sd.bounds.minY
            }
            return Geometry.clamp(f, into: Geometry.visibleFrame(of: p.display.id))
        }

        // Phase 1: plan the cheapest sequence of Space switches / drags and execute it.
        var finalViews: [String: Int] = [:]
        if endOnSavedSpaces {
            for d in snap.displays { if let now = dmap[d.uuid], let i = d.currentUserIndex { finalViews[now.uuid] = i } }
        }
        let goals = plans.map { Goal(live: $0.live, display: $0.display, index: $0.index, frame: desiredFrame($0)) }
        let initiallyOK = Set(plans.filter { currentSpaces($0.live.wid) == [$0.display.userSpaces[$0.index].id] }.map { $0.live.wid })
        report.alreadyOK = initiallyOK.count
        executePlanned(goals, finalViews: finalViews)
        for p in plans where !initiallyOK.contains(p.live.wid) {
            if currentSpaces(p.live.wid) == [p.display.userSpaces[p.index].id] { report.moved += 1 } else { report.failed += 1 }
        }

        // Phase 2: exact frames, only for windows that are on their target Space
        // (moving a window onto another display via AX would drop it on the wrong Space).
        for p in plans where !cancelled {
            let targetSpace = p.display.userSpaces[p.index].id
            guard currentSpaces(p.live.wid) == [targetSpace] else { continue }
            let f = desiredFrame(p)
            AX.setFrame(p.live.element, f)
            if let now = AX.frame(p.live.element), !Geometry.titleBarVisible(now) {
                // Only worth a Space switch if the window would otherwise be unreachable.
                switchTo(space: targetSpace)
                AX.setFrame(p.live.element, f)
            }
        }

        // Phase 3: return each display to the Space the user was on (if enabled).
        for d in snap.displays where !cancelled && endOnSavedSpaces {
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
        for w in scanner.scan() {
            // Prefer the display that holds the window's Space: the window is only drawn there.
            let d = w.spaceIDs.count == 1 ? w.spaceIDs.first.flatMap { displayOf(space: $0) } : nil
            guard !Geometry.titleBarVisible(w.frame, on: d?.id) else { continue }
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
