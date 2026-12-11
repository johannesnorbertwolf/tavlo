import Foundation

/// Plies with bookkeeping, the mechanical event grammar and paired common-dice
/// rollouts for the explainer (mirrors `explain/play.py`; parity in `ExplainParityTests`).
/// House Plakoto (`GameVariants.plakoto`), standard Plakoto (`GameVariants.plakotoStandard`,
/// #335: the house events with the mother rules, draws and 2-point wins) and Fevga
/// (`GameVariants.fevga`, its own event grammar: no pins or blots; primes, passes, the start lock).
enum ExplainPlay {
    static func isFevga(_ b: GameBoard) -> Bool { b.variant.id == GameVariants.fevga.id }
    static func isStd(_ b: GameBoard) -> Bool { b.variant.id == GameVariants.plakotoStandard.id }
    static func isPortes(_ b: GameBoard) -> Bool { b.variant.id == GameVariants.portes.id }
    /// The game is over and valued by the variant's terminal value (every 2-point variant: standard Plakoto, Fevga, Portes).
    static func terminal(_ b: GameBoard) -> Bool { b.variant.maxPoints > 1 && b.variant.isOver(on: b) }
    /// One half move by the variant's own rules where they differ (Portes: hits, bar, off tray).
    static func applyHalf(_ b: GameBoard, _ hm: HalfMove) {
        if isPortes(b) { b.variant.applyHalfMove(hm, on: b) } else { b.applyHalfMove(hm) }
    }
    static func undoHalf(_ b: GameBoard, _ hm: HalfMove) {
        if isPortes(b) { b.variant.undoHalfMove(hm, on: b) } else { b.undoHalfMove(hm) }
    }

    /// The event grammar a board's variant uses.
    enum Grammar { case plakoto, std, fevga, portes }
    static func grammar(_ b: GameBoard) -> Grammar {
        isFevga(b) ? .fevga : isStd(b) ? .std : isPortes(b) ? .portes : .plakoto
    }

    // MARK: Snapshots

    struct Snap: Equatable {
        var held = 0, blots = 0, pinsHeld = 0, trapped = 0, start = 0, maxPrime = 0
        var borne = 0, homeHeld = 0, pips = 0, rear = 25
        // Fevga
        var singles = 0, locked = 0, behindPrime = 0
        // standard Plakoto: this side's mother (its last start checker) is pinned
        var motherPinned = 0
        // Portes: checkers on the bar; back checkers (in the opponent's home or on the bar)
        var bar = 0, back = 0
    }

    /// Fevga board slot of side `c`'s path index k (1…24).
    @inline(__always) static func fevgaSlot(_ k: Int, _ c: Color) -> Int { c.isWhite ? k : FevgaGeometry.slot(ofPath: k) }

    /// Fevga snapshot (mirrors `fevga_snapshot` in `explain/variant.py`).
    static func fevgaSnapshot(_ b: GameBoard, _ c: Color) -> Snap {
        var s = Snap()
        var mine = [Int](repeating: 0, count: 24), theirs = [Bool](repeating: false, count: 24)
        for k in 1...24 {
            let pt = b.points[fevgaSlot(k, c)]
            guard let top = pt.topColor, pt.count > 0 else { continue }
            if top == c { mine[k - 1] = pt.count } else { theirs[k - 1] = true }
        }
        var run = 0
        for k in 0..<24 {
            if mine[k] >= 1 {
                s.held += 1; run += 1; s.maxPrime = max(s.maxPrime, run)
                if k >= 18 { s.homeHeld += 1 }
                if mine[k] == 1 { s.singles += 1 }
                s.pips += mine[k] * (24 - k)
                if s.rear == 25 { s.rear = k + 1 }
            } else { run = 0 }
        }
        s.start = mine[0]
        s.borne = b.points[c.isWhite ? 25 : 0].count
        let unlocked = s.borne > 0 || mine[13...].contains { $0 > 0 }
        s.locked = unlocked ? 0 : 1
        var k = 0
        while k < 24 {
            if theirs[k] {
                var j = k
                while j < 24 && theirs[j] { j += 1 }
                if j - k >= 4 { s.behindPrime = max(s.behindPrime, mine[0..<k].reduce(0, +)) }
                k = j
            } else { k += 1 }
        }
        return s
    }

    /// Fevga: no checker of either side still has an enemy checker ahead on its path.
    static func fevgaIsRace(_ b: GameBoard) -> Bool {
        for c in [Color.white, Color.black] {
            var seenMine = false
            for k in 1...24 {
                let pt = b.points[fevgaSlot(k, c)]
                guard let top = pt.topColor, pt.count > 0 else { continue }
                if top == c { seenMine = true } else if seenMine { return false }
            }
        }
        return true
    }

    /// Mechanical state of side `c` (rules-level counts only).
    static func snapshot(_ b: GameBoard, _ c: Color) -> Snap {
        if isFevga(b) { return fevgaSnapshot(b, c) }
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
        if isStd(b) { s.motherPinned = b.points[si].isCaptured && b.points[si].topColor == c.opponent ? 1 : 0 }
        if isPortes(b) {   // mirrors the Portes block of `snapshot` in explain/play.py
            s.borne = PortesVariant.borneOffCount(c, on: b)
            s.bar = PortesVariant.barCount(c, on: b)
            s.pips += 25 * s.bar
            if s.bar > 0 { s.rear = 0 }
            s.back = s.bar
            for k in 1...6 {
                let pt = b.points[c.isWhite ? k : 25 - k]
                if pt.topColor == c { s.back += pt.count }
            }
        }
        return s
    }

    /// No contact: every White checker is past every Black checker.
    static func isRace(_ b: GameBoard) -> Bool {
        if isFevga(b) { return fevgaIsRace(b) }
        if isPortes(b) && (PortesVariant.barCount(.white, on: b) > 0 || PortesVariant.barCount(.black, on: b) > 0) {
            return false
        }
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
        if isFevga(b) {   // one checker holds a point; there are no blots
            let heldBefore = (1...24).filter { b.points[$0].topColor == c && b.points[$0].count >= 1 }
            for m in moves {
                b.variant.apply(m, on: b)
                let br = heldBefore.contains { !(b.points[$0].topColor == c && b.points[$0].count >= 1) }
                b.variant.undo(m, on: b)
                if !br { return (false, false) }
            }
            return (!heldBefore.isEmpty, false)
        }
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
        /// Fevga / standard Plakoto: a bear-off win with the loser having borne off none.
        var winDouble = false
        /// Standard Plakoto: a mother win (2 points), or a draw (both mothers pinned).
        var winMother = false
        var draw = false
        /// Portes: the mover's hits this ply (the other side's checkers newly on the bar),
        /// and the mover's own bar before the ply.
        var hitsMade = 0
        var barBefore = 0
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
        let std = isStd(b)
        for (k, m) in moves.enumerated() {
            variant.apply(m, on: b)
            if std ? variant.isOver(on: b) : variant.hasWon(c, on: b) {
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
        let oppBarBefore = snapshot(b, c.opponent).bar
        var fb = false, fl = false
        if !moves.isEmpty {
            (fb, fl) = forcedFlags(b, c, moves, blotsBefore: before.blots)
            let vals = try oneplyValues(net, enc, b, moves, c)
            var j = 0
            for k in 1..<vals.count where vals[k] > vals[j] { j = k }
            variant.apply(moves[j], on: b)
        }
        let sm = snapshot(b, c), so = snapshot(b, c.opponent)
        if isStd(b), let std = variant as? StandardPlakotoVariant {   // mirrors end_of_ply in explain/play.py
            let draw = std.isDraw(b), mother = !draw && std.motherWin(c, b)
            let off = !draw && !mother && sm.borne == 15
            return Ply(mover: c, pass: moves.isEmpty, forcedBreak: fb, forcedBlot: fl, snapMover: sm, snapOther: so,
                       pinsMade: max(0, sm.pinsHeld - before.pinsHeld), over: draw || mother || off,
                       winByStartPin: false, winDouble: off && so.borne == 0, winMother: mother, draw: draw,
                       race: isRace(b))
        }
        let over = variant.hasWon(c, on: b)
        if isPortes(b) {
            return Ply(mover: c, pass: moves.isEmpty, forcedBreak: fb, forcedBlot: fl, snapMover: sm, snapOther: so,
                       pinsMade: 0, over: over, winByStartPin: false, winDouble: over && so.borne == 0,
                       hitsMade: max(0, so.bar - oppBarBefore), barBefore: before.bar, race: isRace(b))
        }
        if isFevga(b) {
            return Ply(mover: c, pass: moves.isEmpty, forcedBreak: fb, forcedBlot: fl, snapMover: sm, snapOther: so,
                       pinsMade: 0, over: over, winByStartPin: false, winDouble: over && so.borne == 0, race: isRace(b))
        }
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

    /// Fevga side events (`_fevga_ev_defs` in `explain/play.py`).
    static let fevgaSideEventNames = [
        "passes", "forced_to_break_a_point", "builds_4prime", "builds_5prime", "builds_6prime",
        "is_stuck_behind_a_prime", "escapes_a_prime", "unlocks_the_start", "has_all_start_checkers_moved",
        "has_5plus_points", "makes_a_home_point", "bears_off_first_checker", "wins_double", "wins",
        "holds_a_4prime_at_horizon",
    ]

    /// Standard Plakoto side events (`_std_ev_defs` in `explain/play.py`).
    static let stdSideEventNames = [
        "passes", "forced_to_break_a_point", "forced_to_leave_a_blot", "pins_a_checker", "holds_2plus_pins",
        "gets_a_checker_pinned", "frees_a_pinned_checker", "pins_the_mother", "has_all_start_checkers_moved",
        "down_to_last_start_checker", "builds_4prime", "builds_5prime", "has_3plus_blots", "makes_a_home_point",
        "bears_off_first_checker", "wins_by_mother_pin", "wins_2_points", "wins", "holds_a_pin_at_horizon",
    ]

    /// Portes side events (`_portes_ev_defs` in `explain/play.py`).
    static let portesSideEventNames = [
        "passes", "forced_to_break_a_point", "forced_to_leave_a_blot", "hits_a_checker", "hits_2plus_in_one_turn",
        "gets_hit", "dances_on_the_bar", "closes_out", "builds_4prime", "builds_5prime", "builds_6prime",
        "has_3plus_blots", "makes_a_home_point", "escapes_back_checkers", "bears_off_first_checker", "wins_double",
        "wins", "is_on_the_bar_at_horizon",
    ]

    private static func names(_ side: [String], draw: Bool = false) -> [String] {
        horizons.flatMap { h in
            side.flatMap { ["you_\($0)@\(h)", "opp_\($0)@\(h)"] } + ["race_reached@\(h)"] + (draw ? ["draw_reached@\(h)"] : [])
        }
    }

    /// `you_<event>@h` / `opp_<event>@h` / `race_reached@h`, horizon-major as in Python (house Plakoto).
    static let eventNames: [String] = names(sideEventNames)
    static let fevgaEventNames: [String] = names(fevgaSideEventNames)
    static let stdEventNames: [String] = names(stdSideEventNames, draw: true)
    static let portesEventNames: [String] = names(portesSideEventNames)
    static func eventNames(_ g: Grammar) -> [String] {
        switch g {
        case .plakoto: return eventNames
        case .std: return stdEventNames
        case .fevga: return fevgaEventNames
        case .portes: return portesEventNames
        }
    }
    static func sideEventNames(_ g: Grammar) -> [String] {
        switch g {
        case .plakoto: return sideEventNames
        case .std: return stdSideEventNames
        case .fevga: return fevgaSideEventNames
        case .portes: return portesSideEventNames
        }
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
        case "wins": return tr.contains { $0.over && $0.mover == s && !$0.draw }
        case "holds_a_pin_at_horizon": return (tr.last?.snap(s).pinsHeld ?? 0) > 0
        // Fevga
        case "builds_6prime": return base.maxPrime < 6 && tr.contains { $0.snap(s).maxPrime >= 6 }
        case "is_stuck_behind_a_prime": return tr.contains { $0.snap(s).behindPrime >= 2 }
        case "escapes_a_prime": return base.behindPrime > 0 && tr.contains { $0.snap(s).behindPrime == 0 }
        case "unlocks_the_start": return base.locked == 1 && tr.contains { $0.snap(s).locked == 0 }
        case "has_5plus_points": return base.held < 5 && tr.contains { $0.snap(s).held >= 5 }
        case "wins_double": return tr.contains { $0.over && $0.mover == s && $0.winDouble }
        case "holds_a_4prime_at_horizon": return (tr.last?.snap(s).maxPrime ?? 0) >= 4
        // standard Plakoto
        case "pins_the_mother":
            return s0[s.opponent]!.motherPinned == 0 && tr.contains { $0.snap(s.opponent).motherPinned == 1 }
        case "wins_by_mother_pin": return tr.contains { $0.over && $0.mover == s && $0.winMother }
        // Portes
        case "hits_a_checker": return tr.contains { $0.mover == s && $0.hitsMade > 0 }
        case "hits_2plus_in_one_turn": return tr.contains { $0.mover == s && $0.hitsMade >= 2 }
        case "gets_hit": return tr.contains { $0.mover == s.opponent && $0.hitsMade > 0 }
        case "dances_on_the_bar": return tr.contains { $0.mover == s && $0.pass && $0.barBefore > 0 }
        case "closes_out": return tr.contains { $0.snap(s).homeHeld == 6 && $0.snap(s.opponent).bar > 0 }
        case "escapes_back_checkers": return base.back > 0 && tr.contains { $0.snap(s).back == 0 }
        case "is_on_the_bar_at_horizon": return (tr.last?.snap(s).bar ?? 0) > 0
        case "wins_2_points": return tr.contains { $0.over && $0.mover == s && ($0.winMother || $0.winDouble) }
        default: return false
        }
    }

    /// Binary event vector (order `eventNames`) of a trajectory after YOUR decision.
    static func eventVector(_ traj: [Ply], you: Color, s0: [Color: Snap], grammar g: Grammar = .plakoto) -> [Bool] {
        var out: [Bool] = []
        out.reserveCapacity(eventNames(g).count)
        for h in horizons {
            let tr = traj.prefix(h)
            for n in sideEventNames(g) {
                out.append(sideEvent(n, tr, you, s0))
                out.append(sideEvent(n, tr, you.opponent, s0))
            }
            out.append(tr.contains { $0.race })
            if g == .std { out.append(tr.contains { $0.over && $0.draw }) }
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
        let g = grammar(played)
        var evp: [[Bool]] = [], evb: [[Bool]] = []
        for _ in 0..<pairs {
            let dice = (0..<depth).map { _ in (Int.random(in: 1...6, using: &rng), Int.random(in: 1...6, using: &rng)) }
            evp.append(eventVector(try rollout(net, enc, from: played, you: you, dice: dice, depth: depth), you: you, s0: s0p, grammar: g))
            evb.append(eventVector(try rollout(net, enc, from: best, you: you, dice: dice, depth: depth), you: you, s0: s0b, grammar: g))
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
    static func eventShifts(_ evp: [[Bool]], _ evb: [[Bool]], q: Double = 0.05, grammar g: Grammar = .plakoto) -> [Shift] {
        let eventNames = eventNames(g)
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
