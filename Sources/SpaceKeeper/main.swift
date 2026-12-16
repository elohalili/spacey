import AppKit
import ServiceManagement

// MARK: - CLI (handy for testing from a terminal)

let args = CommandLine.arguments.dropFirst()
if let cmd = args.first {
    let scanner = WindowScanner()
    switch cmd {
    case "dump":
        print(Spaces.dump())
        exit(0)
    case "scan":
        if !AXIsProcessTrusted() { print("warning: Accessibility not granted to this process; results will be empty") }
        let displays = Spaces.displays()
        for w in scanner.scan() {
            let loc = w.spaceIDs.map { sid -> String in
                for d in displays { if let i = d.position(of: sid) { return "\(d.isBuiltin ? "builtin" : "ext")#\(i)" } }
                return "?\(sid)"
            }.joined(separator: ",")
            print("\(w.wid)\t\(loc)\t\(w.appName)\t\"\(w.title.prefix(50))\"\t\(w.frame)")
        }
        exit(0)
    case "save":
        let s = Snapshot.capture(scanner.scan(), manual: true)
        print(SnapshotStore.save(s) ? "saved: \(s.summary)" : "nothing saved")
        exit(0)
    case "restore":
        guard let s = SnapshotStore.latest() else { print("no snapshot"); exit(1) }
        print(Restorer(scanner: scanner).restore(s))
        exit(0)
    case "probe":
        // probe <wid> <spaceIndex>: move one window to a user space on its current display
        guard args.count >= 3, let wid = UInt32(args[args.startIndex + 1]), let idx = Int(args[args.startIndex + 2]),
              let w = scanner.scan().first(where: { $0.wid == wid }),
              let d = Spaces.displays().first(where: { d in w.spaceIDs.contains { d.position(of: $0) != nil } })
        else { print("usage: probe <wid> <spaceIndex>"); exit(1) }
        print(Restorer(scanner: scanner).move(w, to: d, spaceIndex: idx))
        exit(0)
    case "plan":
        guard let s = SnapshotStore.latest() else { print("no snapshot"); exit(1) }
        print(Restorer(scanner: scanner).dryRun(s))
        exit(0)
    case "xdisp":
        // xdisp <wid>: move a window to the other display's visible Space (tests AX vs drag).
        let a = Array(args)
        guard a.count >= 2, let wid = UInt32(a[1]), let w = scanner.scan().first(where: { $0.wid == wid }),
              let sid = w.spaceIDs.first, let src = Spaces.displays().first(where: { $0.userIndex(of: sid) != nil }),
              let dst = Spaces.displays().first(where: { $0.uuid != src.uuid }) else { print("usage: xdisp <wid>"); exit(1) }
        let r = Restorer(scanner: scanner)
        r.switchTo(space: sid)
        var used = 0
        let t0 = Date()
        let ok = r.carry(w, from: src, to: dst, walkTo: nil, drop: nil, budget: 3, used: &used)
        let now = Spaces.spaces(forWindows: [wid])[wid] ?? []
        print(String(format: "%@ -> %@: grabbed=%@ landed=%@ %.2fs ax=%@", w.appName, dst.isBuiltin ? "built-in" : "external",
                     "\(ok)", "\(now == [Spaces.currentSpace(of: dst)])", Date().timeIntervalSince(t0),
                     "\(AppMemory.axMove(w.bundleID).map { "\($0)" } ?? "?")"))
        exit(0)
    case "rescue":
        print("rescued \(Restorer(scanner: scanner).rescueOffscreen())")
        exit(0)
    case "-h", "--help", "help":
        print("usage: SpaceKeeper [dump|scan|save|plan|restore|rescue]   (no args: menu bar app)")
        exit(0)
    default:
        break // Finder/launchd may pass -psn_... etc.
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let scanner = WindowScanner()
    private lazy var restorer = Restorer(scanner: scanner)
    private let work = DispatchQueue(label: "spacekeeper.work")   // all scans/moves run here, serially
    private var statusItem: NSStatusItem!
    private var icon: StatusIcon!
    private let hud = RestoreHUD()
    private var timer: Timer?
    private var busy = false               // restoring: no autosave
    private var status = "Starting…"
    private var spaceChangeWork: DispatchWorkItem?

    private let defaults = UserDefaults.standard
    /// Off by default: only "Save layout now" writes snapshots.
    private var autoSave: Bool {
        get { defaults.object(forKey: "autoSave") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "autoSave") }
    }
    private var autoRestore: Bool {
        get { defaults.object(forKey: "autoRestore") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoRestore") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        icon = StatusIcon(button: statusItem.button)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        Log.info("launch: trusted=\(trusted) boot=\(System.bootTime) uptime=\(Int(-System.bootTime.timeIntervalSinceNow))s")

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        ws.addObserver(self, selector: #selector(willPowerOff), name: NSWorkspace.willPowerOffNotification, object: nil)
        ws.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)

        let uptime = -System.bootTime.timeIntervalSinceNow
        if autoRestore && uptime < 15 * 60, let snap = SnapshotStore.latest(before: System.bootTime) {
            autoRestoreAfterLogin(snap)
        } else {
            startAutosave()
        }
    }

    // MARK: Autosave

    private func startAutosave() {
        timer?.invalidate()
        guard autoSave else { setStatus(Self.lastSaveStatus()); return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.autosave() }
        autosave()
    }

    private func autosave(manual: Bool = false, sync: Bool = false) {
        let job = { [self] in
            guard !busy || manual, AXIsProcessTrusted() else { return }
            let snap = Snapshot.capture(scanner.scan(), manual: manual)
            if SnapshotStore.save(snap) || manual {
                setStatus("Saved \(Self.time(snap.date)) — \(snap.windows.count) windows")
            }
        }
        if sync { work.sync(execute: job) } else { work.async(execute: job) }
    }

    @objc private func spaceChanged() {
        guard autoSave else { return }
        // Debounce: moving windows between Spaces fires many of these.
        spaceChangeWork?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.autosave() }
        spaceChangeWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    @objc private func willPowerOff() {
        guard autoSave else { return }
        Log.info("power off: saving final snapshot and freezing autosave")
        autosave(sync: true)
        // Apps quitting during shutdown would otherwise overwrite the good snapshot.
        busy = true
        timer?.invalidate()
    }
    @objc private func willSleep() { if autoSave { autosave(sync: true) } }

    // MARK: Restore

    /// Waits for apps to reopen their windows, then restores the pre-boot layout.
    private func autoRestoreAfterLogin(_ snap: Snapshot) {
        busy = true
        setStatus("Waiting for apps to reopen…")
        work.async { [self] in
            let start = Date()
            var lastCount = -1, stable = 0
            while Date().timeIntervalSince(start) < 150 {
                sleep(3)
                guard AXIsProcessTrusted() else { continue }
                let count = Restorer.match(snap.windows, scanner.scan()).count
                stable = (count == lastCount && count > 0) ? stable + 1 : 0
                lastCount = count
                if count == snap.windows.count || (stable >= 4 && Date().timeIntervalSince(start) > 20) { break }
            }
            Log.info("auto-restore: starting after \(Int(Date().timeIntervalSince(start)))s, \(lastCount)/\(snap.windows.count) windows present")
            performRestore(snap) { [self] in startAutosave() }
        }
    }

    private func runRestore(_ snap: Snapshot) {
        guard !busy else { return }
        busy = true
        performRestore(snap)
    }

    /// Runs on the work queue: warn, count down, restore, then celebrate (or warn) when done.
    private func performRestore(_ snap: Snapshot, then: (() -> Void)? = nil) {
        let ui = { (block: @escaping () -> Void) in DispatchQueue.main.async(execute: block) }
        let job = { [self] in
            ui { [self] in
                icon.working()
                hud.show("Restoring windows — don't touch the mouse or keyboard…")
            }
            usleep(500_000)   // half a second to let go of the mouse
            setStatus("Restoring…")
            let report = restorer.restore(snap)
            setStatus("Restored \(Self.time(Date())) — \(report.description)")
            ui { [self] in
                let ok = report.failed == 0 && !restorer.cancelled
                if ok {
                    hud.update("Done — \(report.moved) moved, \(report.alreadyOK) already in place. You can use the mouse again.",
                               symbol: "hand.thumbsup.fill", tint: .systemGreen)
                    NSSound(named: "Glass")?.play()
                    icon.celebrate()
                } else {
                    hud.update(restorer.cancelled ? "Restore cancelled." :
                               "Done with problems — \(report.failed) window(s) not moved. See the log.",
                               symbol: "exclamationmark.triangle.fill", tint: .systemOrange)
                    NSSound(named: "Basso")?.play()
                    icon.celebrate("exclamationmark.triangle.fill", hold: 8)
                }
                hud.dismiss(after: 3)
                busy = false
                then?()
            }
        }
        if Thread.isMainThread { work.async(execute: job) } else { job() }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let st = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        st.isEnabled = false
        menu.addItem(st)
        if !AXIsProcessTrusted() {
            menu.addItem(item("⚠️ Grant Accessibility permission…", #selector(openAccessibility)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Save layout now", #selector(saveNow), "s"))
        menu.addItem(item(busy ? "Cancel restore" : "Restore latest layout", busy ? #selector(cancel) : #selector(restoreLatest), "r"))

        let history = NSMenuItem(title: "Restore from…", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (_, snap) in SnapshotStore.all().prefix(15) {
            let it = item("\(Self.dateTime(snap.date))\(snap.manual ? " ★" : "") — \(snap.summary)", #selector(restoreSpecific(_:)))
            it.representedObject = snap.date
            sub.addItem(it)
        }
        history.submenu = sub
        history.isEnabled = !busy
        menu.addItem(history)
        menu.addItem(item("Rescue off-screen windows", #selector(rescue)))
        menu.addItem(.separator())

        let asv = item("Auto-save every 30 s", #selector(toggleAutoSave))
        asv.state = autoSave ? .on : .off
        menu.addItem(asv)
        let es = item("End on saved Spaces", #selector(toggleEndOnSaved))
        es.state = restorer.endOnSavedSpaces ? .on : .off
        menu.addItem(es)
        let ar = item("Auto-restore after login", #selector(toggleAutoRestore))
        ar.state = autoRestore ? .on : .off
        menu.addItem(ar)
        let li = item("Launch at login", #selector(toggleLogin))
        li.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(li)
        menu.addItem(.separator())
        menu.addItem(item("Open snapshots folder", #selector(openSnapshots)))
        menu.addItem(item("Open log", #selector(openLog)))
        menu.addItem(item("Quit SpaceKeeper", #selector(quit), "q"))
    }

    private func item(_ title: String, _ sel: Selector, _ key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func saveNow() { autosave(manual: true) }
    @objc private func cancel() { restorer.cancelled = true }
    @objc private func restoreLatest() {
        if let s = SnapshotStore.latest() { runRestore(s) } else { setStatus("No snapshot yet") }
    }
    @objc private func restoreSpecific(_ sender: NSMenuItem) {
        guard let date = sender.representedObject as? Date,
              let s = SnapshotStore.all().first(where: { $0.1.date == date })?.1 else { return }
        runRestore(s)
    }
    @objc private func rescue() {
        work.async { [self] in
            let n = restorer.rescueOffscreen()
            setStatus("Rescued \(n) window\(n == 1 ? "" : "s")")
        }
    }
    @objc private func toggleAutoRestore() { autoRestore.toggle() }
    @objc private func toggleEndOnSaved() { defaults.set(!restorer.endOnSavedSpaces, forKey: "endOnSavedSpaces") }
    @objc private func toggleAutoSave() { autoSave.toggle(); startAutosave() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { setStatus("Login item error: \(error.localizedDescription)") }
    }
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openSnapshots() { NSWorkspace.shared.open(SnapshotStore.dir) }
    @objc private func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc private func quit() { if autoSave { autosave(sync: true) }; NSApp.terminate(nil) }

    private func setStatus(_ s: String) {
        DispatchQueue.main.async { self.status = s }
        Log.info("status: \(s)")
    }

    private static func lastSaveStatus() -> String {
        guard let s = SnapshotStore.latest() else { return "No saved layout yet" }
        return "Saved layout: \(dateTime(s.date)) — \(s.windows.count) windows"
    }

    private static func time(_ d: Date) -> String { DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short) }
    private static func dateTime(_ d: Date) -> String { DateFormatter.localizedString(from: d, dateStyle: .short, timeStyle: .short) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
