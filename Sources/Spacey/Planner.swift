import Foundation

// Pure planning model: no AX, no events. Restorer executes the actions and replans from live state.
//
// World: every display shows exactly one of its Spaces at a time ("view").
// Primitive actions and their cost:
//   - step:   switch one display's view by one Space (Space animation, the expensive part)
//   - drag:   pick up a visible window and drop it on the *other display's visible* Space (no step)
//   - carry:  hold a visible window while a display switches; it lands on the new view (+1 drag, steps are shared)
// Search: depth-first over view changes, greedily delivering/parking at each view, with
// branch-and-bound + memoization. Plans are short (few views), so this finds the cheapest plan fast.

struct PLoc: Hashable, CustomStringConvertible {
    let d: Int   // display index
    let s: Int   // user-space index on that display
    var description: String { "d\(d)s\(s)" }
}

enum PlanAction: CustomStringConvertible {
    /// Drag a visible window to the other display's visible Space.
    case drag(UInt32, to: PLoc, park: Bool)
    /// Switch `display` to user space `to`, optionally holding a window so it rides along.
    case view(display: Int, to: Int, carrying: UInt32?)

    var description: String {
        switch self {
        case let .drag(w, to, park): return "\(park ? "park" : "drag") \(w) -> \(to)"
        case let .view(d, s, c): return "view d\(d) -> s\(s)" + (c.map { " carrying \($0)" } ?? "")
        }
    }
}

struct PlanCosts {
    var step: Double
    var drag: Double

    private static let ud = UserDefaults.standard
    /// Learned from real restores (EMA), seeded with values measured on macOS 26.
    static var learned: PlanCosts {
        PlanCosts(step: ud.object(forKey: "cost.step") as? Double ?? 0.55,
                  drag: ud.object(forKey: "cost.drag") as? Double ?? 0.5)
    }
    static func observe(step seconds: Double) { update("cost.step", seconds, clamp: 0.1...2.0) }
    static func observe(drag seconds: Double) { update("cost.drag", seconds, clamp: 0.1...3.0) }
    private static func update(_ key: String, _ v: Double, clamp: ClosedRange<Double>) {
        let old = ud.object(forKey: key) as? Double ?? v
        ud.set(min(max(old * 0.8 + v * 0.2, clamp.lowerBound), clamp.upperBound), forKey: key)
    }
}

struct PlanInput {
    var views: [Int]                 // current user-space index per display
    var finalViews: [Int?]           // where each display should end (the Space the user was on)
    var locs: [UInt32: PLoc]         // current location of each window to manage
    var targets: [UInt32: PLoc]      // where it must end
    var dragCost: [UInt32: Double] = [:]  // per-window cost of a cross-display move (AX-capable apps are ~0.1 s)
    var steps: (Int, Int, Int) -> Int  // (display, fromSpace, toSpace) -> number of Space steps
    var spaceCounts: [Int]
}

struct Plan {
    var actions: [PlanAction]
    var cost: Double
}

final class Planner {
    private let input: PlanInput
    private let costs: PlanCosts
    private var best: Plan?
    private var memo: [String: Double] = [:]
    private var nodes = 0
    private let maxNodes = 300_000
    private let maxDepth = 10

    init(_ input: PlanInput, costs: PlanCosts = .learned) {
        self.input = input
        self.costs = costs
    }

    private struct State {
        var views: [Int]
        var locs: [UInt32: PLoc]
    }

    func solve() -> Plan? {
        let start = State(views: input.views, locs: input.locs)
        dfs(start, [], 0, depth: 0)
        return best
    }

    // MARK: Helpers

    private func pending(_ s: State) -> [UInt32] {
        s.locs.keys.filter { s.locs[$0] != input.targets[$0] }.sorted()
    }

    private func visible(_ l: PLoc, _ s: State) -> Bool { s.views[l.d] == l.s }

    /// Cross-display move of one window: AX repositioning if the app allows it, else a mouse drag.
    private func dragCost(_ w: UInt32) -> Double { input.dragCost[w] ?? costs.drag }

    private func other(_ d: Int) -> Int? {
        input.views.count >= 2 ? (d == 0 ? 1 : 0) : nil   // two-display setups (the common case)
    }

    /// Cross-display drags that finish a window right now.
    private func deliver(_ s: inout State, _ acts: inout [PlanAction], _ cost: inout Double) {
        for w in pending(s) {
            guard let l = s.locs[w], let t = input.targets[w] else { continue }
            if l.d != t.d && visible(l, s) && visible(t, s) {
                s.locs[w] = t
                acts.append(.drag(w, to: t, park: false))
                cost += dragCost(w)
            }
        }
    }

    private func finish(_ s: State) -> ([PlanAction], Double) {
        var acts: [PlanAction] = [], cost = 0.0
        for (d, f) in input.finalViews.enumerated() {
            if let f, s.views[d] != f {
                cost += costs.step * Double(input.steps(d, s.views[d], f))
                acts.append(.view(display: d, to: f, carrying: nil))
            }
        }
        return (acts, cost)
    }

    private func key(_ s: State) -> String {
        s.views.map(String.init).joined(separator: ",") + "|" +
            s.locs.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value.d).\($0.value.s)" }.joined(separator: ",")
    }

    // MARK: Search

    private func dfs(_ s0: State, _ acts0: [PlanAction], _ cost0: Double, depth: Int) {
        nodes += 1
        if nodes > maxNodes { return }
        var s = s0, acts = acts0, cost = cost0
        deliver(&s, &acts, &cost)

        let todo = pending(s)
        if todo.isEmpty {
            let (fa, fc) = finish(s)
            if best == nil || cost + fc < best!.cost { best = Plan(actions: acts + fa, cost: cost + fc) }
            return
        }
        // Lower bound: every unfinished window needs at least one move.
        if let b = best, cost + todo.reduce(0, { $0 + dragCost($1) }) >= b.cost { return }
        if depth >= maxDepth { return }
        let k = key(s)
        if let seen = memo[k], seen <= cost { return }
        memo[k] = cost

        // Candidate view changes: spaces that hold or want an unfinished window, or a final view.
        var moves: [(d: Int, x: Int, score: Int)] = []
        for d in 0..<s.views.count {
            var spaces = Set<Int>()
            for w in todo {
                if let l = s.locs[w], l.d == d { spaces.insert(l.s) }
                if let t = input.targets[w], t.d == d { spaces.insert(t.s) }
            }
            if let f = input.finalViews[safe: d] ?? nil { spaces.insert(f) }
            spaces.remove(s.views[d])
            for x in spaces {
                let score = todo.filter { input.targets[$0] == PLoc(d: d, s: x) || s.locs[$0] == PLoc(d: d, s: x) }.count
                moves.append((d, x, score))
            }
        }
        moves.sort { $0.score != $1.score ? $0.score > $1.score : input.steps($0.d, s.views[$0.d], $0.x) < input.steps($1.d, s.views[$1.d], $1.x) }

        for m in moves {
            let here = PLoc(d: m.d, s: s.views[m.d])
            let dest = PLoc(d: m.d, s: m.x)
            // Ride along: one visible window headed for `dest` (prefer one already on this display).
            let riders = todo.filter { input.targets[$0] == dest && s.locs[$0].map { visible($0, s) } == true }
                .sorted { (s.locs[$0]?.d == m.d ? 0 : 1) < (s.locs[$1]?.d == m.d ? 0 : 1) }
            let riderOptions: [UInt32?] = riders.isEmpty ? [nil] : [riders.first, nil]
            for rider in riderOptions {
            // Park: windows on the view we're leaving that must change Space on this same display.
            let parkable: [UInt32] = other(m.d) == nil ? [] : todo.filter {
                $0 != rider && s.locs[$0] == here && input.targets[$0]?.d == m.d
            }

            for park in parkable.isEmpty ? [false] : [true, false] {
                var s2 = s, a2 = acts, c2 = cost
                if park, let o = other(m.d) {
                    let spot = PLoc(d: o, s: s.views[o])
                    for w in parkable {
                        s2.locs[w] = spot
                        a2.append(.drag(w, to: spot, park: true))
                        c2 += dragCost(w)
                    }
                }
                if let r = rider { s2.locs[r] = dest; c2 += costs.drag }   // riding along always needs the mouse
                c2 += costs.step * Double(input.steps(m.d, s.views[m.d], m.x))
                s2.views[m.d] = m.x
                a2.append(.view(display: m.d, to: m.x, carrying: rider))
                dfs(s2, a2, c2, depth: depth + 1)
            }
            }
        }
    }
}
