import AppKit
import CPrivate

/// A physical display plus its ordered list of Spaces, as Mission Control sees it.
struct DisplayInfo {
    let id: CGDirectDisplayID
    let uuid: String
    /// Identifier as SkyLight knows it ("Main" when displays share Spaces).
    let cgsIdent: String
    let isBuiltin: Bool
    let bounds: CGRect          // global, top-left origin (same as AX/CG)
    /// All spaces on this display in Mission Control order (includes fullscreen spaces).
    let spaces: [SpaceInfo]
    let currentSpaceID: UInt64

    /// Spaces the user created (type 0), in order. Snapshot indexes refer to this list.
    var userSpaces: [SpaceInfo] { spaces.filter { $0.isUser } }

    func userIndex(of spaceID: UInt64) -> Int? { userSpaces.firstIndex { $0.id == spaceID } }
    func position(of spaceID: UInt64) -> Int? { spaces.firstIndex { $0.id == spaceID } }
}

struct SpaceInfo {
    let id: UInt64
    let type: Int     // 0 = desktop, 4 = fullscreen app
    var isUser: Bool { type == 0 }
}

enum Spaces {
    static let cid = CGSMainConnectionID()

    static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    static func uuid(for display: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String
    }

    /// Current displays with their spaces.
    static func displays() -> [DisplayInfo] {
        let raw = (CGSCopyManagedDisplaySpaces(cid) as? [[String: Any]]) ?? []
        let ids = activeDisplayIDs()
        var result: [DisplayInfo] = []

        for entry in raw {
            let ident = entry["Display Identifier"] as? String ?? ""
            // "Main" appears when "Displays have separate Spaces" is off: one space set for the main display.
            let did: CGDirectDisplayID? = ident == "Main"
                ? CGMainDisplayID()
                : ids.first { uuid(for: $0)?.caseInsensitiveCompare(ident) == .orderedSame }
            guard let did else { continue }

            let spaces: [SpaceInfo] = ((entry["Spaces"] as? [[String: Any]]) ?? []).compactMap {
                guard let sid = ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value
                        ?? ($0["id64"] as? NSNumber)?.uint64Value else { return nil }
                return SpaceInfo(id: sid, type: ($0["type"] as? NSNumber)?.intValue ?? 0)
            }
            let current = ((entry["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? 0

            result.append(DisplayInfo(
                id: did,
                uuid: ident == "Main" ? (uuid(for: did) ?? ident) : ident,
                cgsIdent: ident,
                isBuiltin: CGDisplayIsBuiltin(did) != 0,
                bounds: CGDisplayBounds(did),
                spaces: spaces,
                currentSpaceID: current))
        }
        return result
    }

    /// Live current space for one display (cheaper than rebuilding everything).
    static func currentSpace(of display: DisplayInfo) -> UInt64 {
        CGSManagedDisplayGetCurrentSpace(cid, display.cgsIdent as CFString)
    }

    /// Spaces containing each window id.
    static func spaces(forWindows wids: [CGWindowID]) -> [CGWindowID: [UInt64]] {
        var out: [CGWindowID: [UInt64]] = [:]
        for wid in wids {
            let arr = [NSNumber(value: wid)] as CFArray
            let ids = (CGSCopySpacesForWindows(cid, SK_ALL_SPACES_MASK, arr) as? [NSNumber]) ?? []
            out[wid] = ids.map { $0.uint64Value }
        }
        return out
    }

    static func dump() -> String {
        var s = ""
        for d in displays() {
            s += "Display \(d.uuid) builtin=\(d.isBuiltin) bounds=\(d.bounds) current=\(d.currentSpaceID)\n"
            for (i, sp) in d.spaces.enumerated() {
                s += "  [\(i)] space \(sp.id) type=\(sp.type)\(sp.id == d.currentSpaceID ? "  <- current" : "")\n"
            }
        }
        return s
    }
}
