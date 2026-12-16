import AppKit

struct SavedDisplay: Codable, Equatable {
    let uuid: String
    let isBuiltin: Bool
    let bounds: CGRect
    let userSpaceCount: Int
    let currentUserIndex: Int?
}

struct SavedWindow: Codable, Equatable {
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect
    let displayUUID: String
    let spaceIndex: Int        // index among the display's user (non-fullscreen) spaces
}

struct Snapshot: Codable {
    let date: Date
    let manual: Bool
    let displays: [SavedDisplay]
    let windows: [SavedWindow]

    var summary: String {
        let byDisplay = Dictionary(grouping: windows, by: \.displayUUID)
        return displays.map { d in
            "\(d.isBuiltin ? "built-in" : "external"): \(byDisplay[d.uuid]?.count ?? 0) windows / \(d.userSpaceCount) spaces"
        }.joined(separator: ", ")
    }

    static func capture(_ live: [LiveWindow], manual: Bool = false) -> Snapshot {
        let displays = Spaces.displays()
        var loc: [UInt64: (String, Int)] = [:]
        for d in displays {
            for (i, s) in d.userSpaces.enumerated() { loc[s.id] = (d.uuid, i) }
        }
        let windows: [SavedWindow] = live.compactMap { w in
            // Skip windows on all Spaces (sticky), unknown, or in fullscreen spaces.
            guard w.spaceIDs.count == 1, let (uuid, idx) = loc[w.spaceIDs[0]] else { return nil }
            return SavedWindow(bundleID: w.bundleID, appName: w.appName, title: w.title,
                               frame: w.frame, displayUUID: uuid, spaceIndex: idx)
        }
        let saved = displays.map { d in
            SavedDisplay(uuid: d.uuid, isBuiltin: d.isBuiltin, bounds: d.bounds,
                         userSpaceCount: d.userSpaces.count,
                         currentUserIndex: d.userIndex(of: d.currentSpaceID))
        }
        return Snapshot(date: Date(), manual: manual, displays: saved, windows: windows)
    }
}

enum SnapshotStore {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpaceKeeper/snapshots")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static let keep = 60
    private static var lastWritten: [SavedWindow] = []

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    /// Writes the snapshot unless it is empty or identical to the last one written.
    @discardableResult
    static func save(_ s: Snapshot) -> Bool {
        guard !s.windows.isEmpty else { return false }
        if !s.manual && s.windows == lastWritten { return false }
        let name = "snapshot-\(Int(s.date.timeIntervalSince1970))\(s.manual ? "-manual" : "").json"
        do {
            try encoder().encode(s).write(to: dir.appendingPathComponent(name), options: .atomic)
            lastWritten = s.windows
            prune()
            return true
        } catch {
            Log.info("save failed: \(error)")
            return false
        }
    }

    static func all() -> [(URL, Snapshot)] {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { u in (try? d.decode(Snapshot.self, from: Data(contentsOf: u))).map { (u, $0) } }
            .sorted { $0.1.date > $1.1.date }
    }

    /// Most recent snapshot taken before `date` (e.g. before this boot).
    static func latest(before date: Date = .distantFuture) -> Snapshot? {
        all().first { $0.1.date < date }?.1
    }

    private static func prune() {
        let snaps = all()
        // Keep the newest N automatic snapshots and the newest 10 manual ones.
        let autos = snaps.filter { !$0.1.manual }.dropFirst(keep)
        let manuals = snaps.filter { $0.1.manual }.dropFirst(10)
        for (u, _) in autos + manuals { try? FileManager.default.removeItem(at: u) }
    }
}

enum System {
    static var bootTime: Date {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        sysctl(&mib, 2, &tv, &size, nil, 0)
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
    }
}
