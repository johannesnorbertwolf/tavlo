import Foundation

/// Plies with bookkeeping, the mechanical event grammar and paired common-dice
/// rollouts for the explainer (mirrors `explain/play.py`; parity in `ExplainParityTests`).
/// House Plakoto only (`GameVariants.plakoto`).
enum ExplainPlay {
    // MARK: Snapshots

    struct Snap: Equatable {
        var held = 0, blots = 0, pinsHeld = 0, trapped = 0, start = 0, maxPrime = 0
        var borne = 0, homeHeld = 0, pips = 0, rear = 25
    }

    /// Mechanical state of side `c` (rules-level counts only).
    static func snapshot(_ b: GameBoard, _ c: Color) -> Snap {
        var s = Snap()
        var run = 0, rear: Int? = nil
        for k in 1...24 {
            let i = c.isWhite ? k : 25 - k
            let pt = b.points[i]
            guard let top = pt.topColor else { run = 0; continue }
            let pin = pt.isCaptured
            let mine = top == c ? pt.activeCount : 0
            if top == c && mine >= 1 {
                if rear == nil { rear = k }
                s.pips += mine * (25 - k)
                if pin { s.pinsHeld += 1 }
            }
            if top != c && pin {
                s.trapped += 1
                s.pips += 25 - k
                if rear == nil { rear = k }
            }
            if mine >= 2 || (mine == 1 && pin) {
                s.held += 1; run += 1; s.maxPrime = max(s.maxPrime, run)
                if k >= 19 { s.homeHeld += 1 }
            } else {
                run = 0
            }
            if mine == 1 && !pin { s.blots += 1 }
        }
        let si = c.isWhite ? 1 : 24
        s.start = b.points[si].topColor == c ? b.points[si].activeCount : 0
        s.borne = b.points[c.isWhite ? 25 : 0].count
        s.rear = rear ?? 25
        return s
    }

    /// No contact: every White checker is past every Black checker.
    static func isRace(_ b: GameBoard) -> Bool {
        var wRear = 25, bRear = 0
        for i in 1...24 {
            let pt = b.points[i]
            guard let top = pt.topColor else { continue }
            let pinned = pt.isCaptured
            if top == .white || pinned { wRear = min(wRear, i) }
            if top == .black || pinned { bRear = max(bRear, i) }
        }
        return wRear > bRear
    }

    private static func holds(_ pt: Point, _ c: Color) -> Bool {
        pt.topColor == c && (pt.activeCount >= 2 || (pt.activeCount == 1 && pt.isCaptured))
    }

    /// (every legal move breaks one of c's held points, every legal move adds a blot).
    static func forcedFlags(_ b: GameBoard, _ c: Color, _ moves: [Move], blotsBefore: Int) -> (Bool, Bool) {
        let heldBefore = (1...24).filter { holds(b.points[$0], c) }
        var breaksAll = true, blotAll = true
        let variant = b.variant
        for m in moves {
            variant.apply(m, on: b)
            let br = heldBefore.contains { !holds(b.points[$0], c) }
            var nb = 0
            for i in 1...24 {
                let pt = b.points[i]
                if pt.topColor == c && pt.activeCount == 1 && !pt.isCaptured { nb += 1 }
            }
            variant.undo(m, on: b)
            breaksAll = breaksAll && br
            blotAll = blotAll && nb > blotsBefore
            if !breaksAll && !blotAll { break }
        }
        return (breaksAll && !heldBefore.isEmpty, blotAll)
    }

    // MARK: One ply

    struct Ply {
        let mover: Color
        let pass: Bool
        let forcedBreak: Bool
        let forcedBlot: Bool
        let snapMover: Snap
        let snapOther: Snap
        let pinsMade: Int
        let over: Bool
        let winByStartPin: Bool
        let race: Bool

        func snap(_ c: Color) -> Snap { c == mover ? snapMover : snapOther }
    }

    /// YOUR value of each move for `c` (1-ply, gold_v11 copy; a winning move = 1).
    static func oneplyValues(_ net: ExplainerNet, _ enc: any BoardEncoding, _ b: GameBoard,
                             _ moves: [Move], _ c: Color) throws -> [Float] {
        let variant = b.variant
        var vals = [Float](repeating: 0, count: moves.count)
        var xs: [Float] = []
        var slots: [Int] = []
        xs.reserveCapacity(moves.count * enc.inputSize)
        for (k, m) in moves.enumerated() {
            variant.apply(m, on: b)
            if variant.hasWon(c, on: b) {
                vals[k] = variant.terminalValue(on: b, perspective: c)
            } else {
                xs += enc.encode(b, isWhitesTurn: !c.isWhite)
                slots.append(k)
            }
            variant.undo(m, on: b)
        }
        if !slots.isEmpty {
            let v = try net.values(xs, n: slots.count)
            for (j, k) in slots.enumerated() { vals[k] = v[j] }
        }
        return vals
    }

    /// Play one ply for `c` with the 1-ply policy (first maximum). Mutates `b`.
    static func playPly(_ net: ExplainerNet, _ enc: any BoardEncoding, _ b: GameBoard,
                        _ c: Color, _ d1: Int, _ d2: Int) throws -> Ply {
        let dice = Dice(numberOfSides: 6)
        dice.set(d1, d2)
        let variant = b.variant
        let moves = variant.legalMoves(on: b, color: c, dice: dice)
        let before = snapshot(b, c)
        var fb = false, fl = false
        if !moves.isEmpty {
            (fb, fl) = forcedFlags(b, c, moves, blotsBefore: before.blots)
            let vals = try oneplyValues(net, enc, b, moves, c)
            var j = 0
            for k in 1..<vals.count where vals[k] > vals[j] { j = k }
            variant.apply(moves[j], on: b)
        }
        let sm = snapshot(b, c), so = snapshot(b, c.opponent)
        let over = variant.hasWon(c, on: b)
        return Ply(mover: c, pass: moves.isEmpty, forcedBreak: fb, forcedBlot: fl, snapMover: sm, snapOther: so,
                   pinsMade: max(0, sm.pinsHeld - before.pinsHeld), over: over,
                   winByStartPin: over && b.capturedStartingPosition(c), race: isRace(b))
    }

    // MARK: Events

    static let horizons = [2, 4, 8, 16]

    /// Side events in the order of `explain/play.py` (each for you, then the opponent).
    static let sideEventNames = [
        "passes", "forced_to_break_a_point", "forced_to_leave_a_blot", "pins_a_checker", "holds_2plus_pins",
        "gets_a_checker_pinned", "frees_a_pinned_checker", "has_all_start_checkers_moved",
        "down_to_last_start_checker", "builds_4prime", "builds_5prime", "has_3plus_blots", "makes_a_home_point",
        "bears_off_first_checker", "wins_by_startpin", "wins", "holds_a_pin_at_horizon",
    ]

    /// `you_<event>@h` / `opp_<event>@h` / `race_reached@h`, horizon-major as in Python.
    static let eventNames: [String] = horizons.flatMap { h in
        sideEventNames.flatMap { ["you_\($0)@\(h)", "opp_\($0)@\(h)"] } + ["race_reached@\(h)"]
    }

    private static func sideEvent(_ name: String, _ tr: ArraySlice<Ply>, _ s: Color, _ s0: [Color: Snap]) -> Bool {
        let base = s0[s]!
        switch name {
        case "passes": return tr.contains { $0.mover == s && $0.pass }
        case "forced_to_break_a_point": return tr.contains { $0.mover == s && $0.forcedBreak }
        case "forced_to_leave_a_blot": return tr.contains { $0.mover == s && $0.forcedBlot }
        case "pins_a_checker": return tr.contains { $0.mover == s && $0.pinsMade > 0 }
        case "holds_2plus_pins": return tr.contains { $0.snap(s).pinsHeld >= 2 }
        case "gets_a_checker_pinned": return tr.contains { $0.snap(s).trapped > base.trapped }
        case "frees_a_pinned_checker": return tr.contains { $0.snap(s).trapped < base.trapped }
        case "has_all_start_checkers_moved": return base.start > 0 && tr.contains { $0.snap(s).start == 0 }
        case "down_to_last_start_checker": return base.start > 1 && tr.contains { $0.snap(s).start == 1 }
        case "builds_4prime": return base.maxPrime < 4 && tr.contains { $0.snap(s).maxPrime >= 4 }
        case "builds_5prime": return base.maxPrime < 5 && tr.contains { $0.snap(s).maxPrime >= 5 }
        case "has_3plus_blots": return tr.contains { $0.snap(s).blots >= 3 }
        case "makes_a_home_point": return tr.contains { $0.snap(s).homeHeld > base.homeHeld }
        case "bears_off_first_checker": return base.borne == 0 && tr.contains { $0.snap(s).borne > 0 }
        case "wins_by_startpin": return tr.contains { $0.over && $0.mover == s && $0.winByStartPin }
        case "wins": return tr.contains { $0.over && $0.mover == s }
        case "holds_a_pin_at_horizon": return (tr.last?.snap(s).pinsHeld ?? 0) > 0
        default: return false
        }
    }

    /// Binary event vector (order `eventNames`) of a trajectory after YOUR decision.
    static func eventVector(_ traj: [Ply], you: Color, s0: [Color: Snap]) -> [Bool] {
        var out: [Bool] = []
        out.reserveCapacity(eventNames.count)
        for h in horizons {
            let tr = traj.prefix(h)
            for n in sideEventNames {
                out.append(sideEvent(n, tr, you, s0))
                out.append(sideEvent(n, tr, you.opponent, s0))
            }
            out.append(tr.contains { $0.race })
        }
        return out
    }

    /// Play `depth` plies from `start` (opponent on roll), both sides 1-ply.
    static func rollout(_ net: ExplainerNet, _ enc: any BoardEncoding, from start: GameBoard, you: Color,
                        dice: [(Int, Int)], depth: Int = 16) throws -> [Ply] {
        let b = copy(start)
        var c = you.opponent
        var traj: [Ply] = []
        for t in 0..<min(depth, dice.count) {
            let p = try playPly(net, enc, b, c, dice[t].0, dice[t].1)
            traj.append(p)
            if p.over { break }
            c = c.opponent
        }
        return traj
    }

    static func copy(_ b: GameBoard) -> GameBoard {
        let n = GameBoard(config: b.config)
        for (i, s) in b.captureStacks().enumerated() { n.setPoint(i, pieces: s) }
        return n
    }

    static func startSnaps(_ b: GameBoard, you: Color) -> [Color: Snap] {
        [you: snapshot(b, you), you.opponent: snapshot(b, you.opponent)]
    }

    /// Paired rollouts with common dice from YOUR played (A′) and best (B′) positions:
    /// per-pair event vectors.
    static func pairedRollouts(_ net: ExplainerNet, _ enc: any BoardEncoding, played: GameBoard, best: GameBoard,
                               you: Color, pairs: Int, depth: Int = 16, seed: UInt64) throws -> ([[Bool]], [[Bool]]) {
        var rng = SplitMix64(seed: seed)
        let s0p = startSnaps(played, you: you), s0b = startSnaps(best, you: you)
        var evp: [[Bool]] = [], evb: [[Bool]] = []
        for _ in 0..<pairs {
            let dice = (0..<depth).map { _ in (Int.random(in: 1...6, using: &rng), Int.random(in: 1...6, using: &rng)) }
            evp.append(eventVector(try rollout(net, enc, from: played, you: you, dice: dice, depth: depth), you: you, s0: s0p))
            evb.append(eventVector(try rollout(net, enc, from: best, you: you, dice: dice, depth: depth), you: you, s0: s0b))
        }
        return (evp, evb)
    }

    struct Shift {
        let event: String
        let played: Double
        let best: Double
        let shift: Double
        let ciLow: Double
        let ciHigh: Double
        let p: Double
        var significant: Bool
    }

    /// Paired shift best − played per event; two-sided z-test, Benjamini–Hochberg at `q`.
    static func eventShifts(_ evp: [[Bool]], _ evb: [[Bool]], q: Double = 0.05) -> [Shift] {
        let n = evp.count, m = eventNames.count
        guard n > 1 else { return [] }
        var rows: [Shift] = []
        for e in 0..<m {
            var sum = 0.0, sumsq = 0.0, sp = 0.0, sb = 0.0
            for k in 0..<n {
                let d = Double((evb[k][e] ? 1 : 0) - (evp[k][e] ? 1 : 0))
                sum += d; sumsq += d * d
                sp += evp[k][e] ? 1 : 0; sb += evb[k][e] ? 1 : 0
            }
            let mean = sum / Double(n)
            let variance = max(0, (sumsq - Double(n) * mean * mean) / Double(n - 1))
            let se = variance > 0 ? sqrt(variance) / sqrt(Double(n)) : Double.infinity
            let z = se.isFinite ? mean / se : 0
            let p = 1 - erf(abs(z) / 2.0.squareRoot())
            rows.append(Shift(event: eventNames[e], played: sp / Double(n), best: sb / Double(n), shift: mean,
                              ciLow: se.isFinite ? mean - 1.96 * se : mean, ciHigh: se.isFinite ? mean + 1.96 * se : mean,
                              p: p, significant: false))
        }
        let order = rows.indices.sorted { rows[$0].p < rows[$1].p }
        var k = 0
        for (rank, i) in order.enumerated() where rows[i].p <= q * Double(rank + 1) / Double(m) { k = rank + 1 }
        for i in order.prefix(k) { rows[i].significant = true }
        return rows
    }
}
