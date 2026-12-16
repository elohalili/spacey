import Foundation

/// One-time carry-over from the app's old name (SpaceKeeper, bundle id local.spacekeeper).
/// The per-app tricks Spacey learns (which apps accept AX moves, where to grab them) live in
/// UserDefaults under the bundle id, so the rename silently threw them away.
enum Migration {
    private static let oldDomain = "local.spacekeeper"
    private static let doneKey = "migrated.spacekeeper"

    static func run() {
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: doneKey) else { return }
        defer { ud.set(true, forKey: doneKey) }

        if let old = ud.persistentDomain(forName: oldDomain), !old.isEmpty {
            // Learned facts from the old app win: they were earned over many good runs, while anything
            // learned since the rename may come from runs without Accessibility access.
            for key in ud.dictionaryRepresentation().keys where key.hasPrefix("mem.") { ud.removeObject(forKey: key) }
            var copied = 0
            for (key, value) in old where key.hasPrefix("mem.") || key.hasPrefix("cost.")
                || ["autoSave", "autoRestore", "endOnSavedSpaces"].contains(key) {
                ud.set(value, forKey: key)
                copied += 1
            }
            Log.info("migration: copied \(copied) settings from \(oldDomain)")
        }

        // Snapshots saved under the old folder.
        let fm = FileManager.default
        let oldDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpaceKeeper/snapshots")
        guard let files = try? fm.contentsOfDirectory(at: oldDir, includingPropertiesForKeys: nil) else { return }
        var moved = 0
        for f in files where !fm.fileExists(atPath: SnapshotStore.dir.appendingPathComponent(f.lastPathComponent).path) {
            if (try? fm.copyItem(at: f, to: SnapshotStore.dir.appendingPathComponent(f.lastPathComponent))) != nil { moved += 1 }
        }
        if moved > 0 { Log.info("migration: copied \(moved) snapshots from SpaceKeeper") }
    }
}
