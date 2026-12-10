import Foundation

/// Per-decision analyses (mirrors `explain/attribution.py`): played move A vs best move B,
/// positions A′ / B′ right after the move, all values YOUR win probability.
enum ExplainAttribution {
    // MARK: L2 attribution

    struct L2Result {
        let vA: Float
        let vB: Float
        let hA: [Float]
        let hB: [Float]
        let attr: [Float]
        /// Units by |attribution|, largest first.
        let order: [Int]
        /// Smallest k whose top-k units copied B′→A′ recover 70–130% of the gap.
        let k70: Int?
        /// Fraction of the gap recovered by copying the top-k units, k = 1…20.
        let recovered: [Float]
        var gap: Float { vB - vA }
    }

    static func l2(_ net: ExplainerNet, xA: [Float], xB: [Float], kmax: Int = 20) throws -> L2Result {
        let hA = try net.activations(xA, n: 1, upTo: 2), hB = try net.activations(xB, n: 1, upTo: 2)
        let v = try net.value(from: 2, hA + hB, n: 2)
        let attr = try net.integratedGradientsL2(from: hA, to: hB)
        let order = attr.indices.sorted { abs(attr[$0]) > abs(attr[$1]) }
        var patched: [Float] = []
        var cur = hA
        for k in 0..<kmax {
            cur[order[k]] = hB[order[k]]
            patched += cur
        }
        let pv = try net.value(from: 2, patched, n: kmax)
        let gap = v[1] - v[0]
        var rec: [Float] = [], k70: Int? = nil
        for k in 0..<kmax {
            let r = abs(gap) > 1e-9 ? (pv[k] - v[0]) / gap : 0
            rec.append(r)
            if k70 == nil && r >= 0.7 && r <= 1.3 { k70 = k + 1 }
        }
        return L2Result(vA: v[0], vB: v[1], hA: hA, hB: hB, attr: attr, order: order, k70: k70, recovered: rec)
    }

    /// (sufficiency: copy `units` B′→A′, necessity: copy them A′→B′) as fractions of the gap.
    static func recover(_ net: ExplainerNet, _ r: L2Result, units: [Int]) throws -> (Float, Float) {
        guard !units.isEmpty, abs(r.gap) > 1e-9 else { return (0, 0) }
        var p1 = r.hA, p2 = r.hB
        for u in units { p1[u] = r.hB[u]; p2[u] = r.hA[u] }
        let v = try net.value(from: 2, p1 + p2, n: 2)
        return ((v[0] - r.vA) / r.gap, (r.vB - v[1]) / r.gap)
    }

    // MARK: Opponent-roll channel

    struct ReplyEffect: Equatable {
        var oppPasses = false
        /// YOUR points where the reply pins your checker (Portes: hits your blot there).
        var pinsYourCheckerOn: [Int] = []
        var oppWins = false
        var oppMakesPoint = false
        var freesItsChecker = false
        /// Fevga: more of your checkers end up behind a block of 4+ opponent points.
        var oppBlocksYou = false
    }

    struct RollRow {
        let die1: Int, die2: Int, w36: Int
        let vA: Float, vB: Float
        let effA: ReplyEffect, effB: ReplyEffect
    }

    /// YOUR value with you on roll.
    static func valueOnRoll(_ net: ExplainerNet, _ enc: any BoardEncoding, _ b: GameBoard, you: Color) throws -> Float {
        if ExplainPlay.terminal(b) { return b.variant.terminalValue(on: b, perspective: you) }
        if b.variant.hasWon(you, on: b) { return 1 }
        // the net's output for the side to move is σ(logit) = 1 − ExplainerNet.values
        return 1 - (try net.values(enc.encode(b, isWhitesTurn: you.isWhite), n: 1)[0])
    }

    /// The opponent's reply minimising YOUR value on (d1, d2) after your move.
    static func oppReply(_ net: ExplainerNet, _ enc: any BoardEncoding, _ b: GameBoard, you: Color,
                         _ d1: Int, _ d2: Int) throws -> (Float, ReplyEffect) {
        let opp = you.opponent, variant = b.variant
        let dice = Dice(numberOfSides: 6)
        dice.set(d1, d2)
        let moves = variant.legalMoves(on: b, color: opp, dice: dice)
        if moves.isEmpty {
            var e = ReplyEffect(); e.oppPasses = true
            return (try valueOnRoll(net, enc, b, you: you), e)
        }
        var vals = [Float](repeating: 0, count: moves.count)
        var xs: [Float] = [], slots: [Int] = []
        for (k, m) in moves.enumerated() {
            variant.apply(m, on: b)
            if ExplainPlay.terminal(b) { vals[k] = variant.terminalValue(on: b, perspective: you) }
            else if variant.hasWon(opp, on: b) { vals[k] = 0 } else {
                xs += enc.encode(b, isWhitesTurn: you.isWhite); slots.append(k)
            }
            variant.undo(m, on: b)
        }
        if !slots.isEmpty {
            let v = try net.values(xs, n: slots.count)
            for (j, k) in slots.enumerated() { vals[k] = 1 - v[j] }
        }
        var j = 0
        for k in 1..<vals.count where vals[k] < vals[j] { j = k }
        // effect of the chosen reply
        let before = ExplainPlay.snapshot(b, opp)
        if ExplainPlay.isFevga(b) {
            let y0 = ExplainPlay.snapshot(b, you)
            variant.apply(moves[j], on: b)
            let after = ExplainPlay.snapshot(b, opp), y1 = ExplainPlay.snapshot(b, you)
            var e = ReplyEffect()
            e.oppWins = variant.hasWon(opp, on: b)
            e.oppMakesPoint = after.held > before.held
            e.oppBlocksYou = y1.behindPrime > y0.behindPrime
            variant.undo(moves[j], on: b)
            return (vals[j], e)
        }
        if ExplainPlay.isPortes(b) {   // your blots the reply hits (mirrors _opp_reply)
            let blots = (1...24).filter { b.points[$0].topColor == you && b.points[$0].count == 1 }
            let bar0 = PortesVariant.barCount(you, on: b)
            variant.apply(moves[j], on: b)
            let after = ExplainPlay.snapshot(b, opp)
            var e = ReplyEffect()
            if PortesVariant.barCount(you, on: b) > bar0 {
                e.pinsYourCheckerOn = blots.filter { b.points[$0].topColor != you || b.points[$0].count == 0 }
                    .map { ExplainPosition.toYou($0, you: you) }.sorted()
            }
            e.oppWins = variant.hasWon(opp, on: b)
            e.oppMakesPoint = after.held > before.held
            variant.undo(moves[j], on: b)
            return (vals[j], e)
        }
        let pinnedBefore = Set((1...24).filter { b.points[$0].isCaptured(by: opp) })
        variant.apply(moves[j], on: b)
        let after = ExplainPlay.snapshot(b, opp)
        var e = ReplyEffect()
        e.pinsYourCheckerOn = (1...24).filter { b.points[$0].isCaptured(by: opp) && !pinnedBefore.contains($0) }
            .map { ExplainPosition.toYou($0, you: you) }
        e.oppWins = variant.hasWon(opp, on: b)
        e.oppMakesPoint = after.held > before.held
        e.freesItsChecker = after.trapped < before.trapped
        variant.undo(moves[j], on: b)
        return (vals[j], e)
    }

    struct RollGroup: Equatable { var played = 0; var best = 0 }

    struct RollBreakdown {
        let rows: [RollRow]
        /// "pins_your_checker_on", "opp_passes", "opp_makes_point", "opp_wins" → rolls of 36.
        let groups: [String: RollGroup]
        /// YOUR point → rolls of 36 on which the opponent pins your checker there.
        let pinsByPoint: [Int: RollGroup]
        var gap2: Float { rows.reduce(0) { $0 + Float($1.w36) / 36 * ($1.vB - $1.vA) } }
    }

    static func rollBreakdown(_ net: ExplainerNet, _ enc: any BoardEncoding, played bA: GameBoard, best bB: GameBoard,
                              you: Color) throws -> RollBreakdown {
        var rows: [RollRow] = []
        for o in diceOutcomes {
            let (vA, eA) = try oppReply(net, enc, bA, you: you, o.d1, o.d2)
            let (vB, eB) = try oppReply(net, enc, bB, you: you, o.d1, o.d2)
            rows.append(RollRow(die1: max(o.d1, o.d2), die2: min(o.d1, o.d2), w36: o.d1 == o.d2 ? 1 : 2,
                                vA: vA, vB: vB, effA: eA, effB: eB))
        }
        var groups: [String: RollGroup] = [:]
        func add(_ key: String, _ f: (ReplyEffect) -> Bool) {
            var g = RollGroup()
            for r in rows {
                if f(r.effA) { g.played += r.w36 }
                if f(r.effB) { g.best += r.w36 }
            }
            groups[key] = g
        }
        if ExplainPlay.isFevga(bA) {
            add("opp_blocks_you") { $0.oppBlocksYou }
        } else {
            add(ExplainPlay.isPortes(bA) ? "hits_your_checker_on" : "pins_your_checker_on") { !$0.pinsYourCheckerOn.isEmpty }
        }
        add("opp_passes") { $0.oppPasses }
        add("opp_makes_point") { $0.oppMakesPoint }
        add("opp_wins") { $0.oppWins }
        var byPoint: [Int: RollGroup] = [:]
        for r in rows {
            for p in r.effA.pinsYourCheckerOn { byPoint[p, default: RollGroup()].played += r.w36 }
            for p in r.effB.pinsYourCheckerOn { byPoint[p, default: RollGroup()].best += r.w36 }
        }
        return RollBreakdown(rows: rows, groups: groups, pinsByPoint: byPoint)
    }

    // MARK: Edits

    struct Edit: Equatable { let from: Int; let to: Int; let recovers: Float }

    /// Move one of YOUR free checkers in A′ from p to an empty / own q; the smallest
    /// (by distance) edit recovering ≥ 70% of the gap, plus the top ones by recovery.
    static func edits(_ net: ExplainerNet, _ enc: any BoardEncoding, _ bA: GameBoard, you: Color,
                      vA: Float, vB: Float) throws -> (best: Edit?, top: [Edit]) {
        let gap = vB - vA
        var cands: [(Int, Int)] = [], xs: [Float] = []
        let b = ExplainPlay.copy(bA)
        let fev = ExplainPlay.isFevga(bA)
        for i in 1...24 where b.points[i].topColor == you {
            for j in 1...24 where j != i && (b.points[j].isEmpty || b.points[j].topColor == you) {
                let hm = HalfMove(from: b.points[i], to: b.points[j], color: you)
                ExplainPlay.applyHalf(b, hm)
                if !b.variant.hasWon(you, on: b) && !ExplainPlay.terminal(b) {
                    cands.append((ExplainPosition.toYou(i, you: you, fevga: fev), ExplainPosition.toYou(j, you: you, fevga: fev)))
                    xs += enc.encode(b, isWhitesTurn: !you.isWhite)
                }
                ExplainPlay.undoHalf(b, hm)
            }
        }
        guard !cands.isEmpty else { return (nil, []) }
        let v = try net.values(xs, n: cands.count)
        let all = zip(cands, v).map { c, vv in Edit(from: c.0, to: c.1, recovers: abs(gap) > 1e-9 ? (vv - vA) / gap : 0) }
        let good = all.filter { $0.recovers >= 0.7 }.sorted {
            let a = abs($0.from - $0.to), b = abs($1.from - $1.to)
            return a != b ? a < b : $0.recovers > $1.recovers
        }
        return (good.first, Array(all.sorted { $0.recovers > $1.recovers }.prefix(5)))
    }

    // MARK: Move segments

    struct Segment: Equatable {
        /// true = a part of the played move (pp = what undoing it gains); false = of the best move.
        let played: Bool
        /// Board indices of the path (src, dst); dst 0 / 25 = off.
        let from: Int
        let to: Int
        let pp: Float
    }

    /// Checker paths (src, final dst) of a move given as `[from, to]` pairs.
    static func paths(_ pairs: [[Int]]) -> [(Int, Int)] {
        var ps: [(Int, Int)] = []
        for h in pairs {
            if let k = ps.firstIndex(where: { $0.1 == h[0] }) { ps[k].1 = h[1] } else { ps.append((h[0], h[1])) }
        }
        return ps
    }

    static func segments(_ net: ExplainerNet, _ enc: any BoardEncoding, before: GameBoard, you: Color,
                         played: [[Int]], best: [[Int]]) throws -> [Segment] {
        let pa = paths(played)
        var rb = paths(best)
        var shared: [(Int, Int)] = [], aOnly: [(Int, Int)] = []
        for p in pa {
            if let k = rb.firstIndex(where: { $0 == p }) { rb.remove(at: k); shared.append(p) } else { aOnly.append(p) }
        }
        let players: [(Bool, (Int, Int))] = aOnly.map { (true, $0) } + rb.map { (false, $0) }
        let n = players.count
        guard n > 0, n <= 8 else { return [] }
        var vals = [Int: Float]()   // coalition bitmask -> value
        var valid = Set<Int>()
        var pendingX: [Float] = [], pendingMask: [Int] = []
        for mask in 0..<(1 << n) {
            var apply = shared
            for (k, pl) in players.enumerated() {
                let inS = mask & (1 << k) != 0
                if (pl.0 && !inS) || (!pl.0 && inS) { apply.append(pl.1) }
            }
            let b = ExplainPlay.copy(before)
            var ok = true
            for (s, d) in apply {
                let src = b.points[s]
                guard src.topColor == you else { ok = false; break }
                if d > 0 && d < 25 {
                    let dst = b.points[d]
                    if let top = dst.topColor, top != you, dst.activeCount > 1 || dst.isCaptured || ExplainPlay.isFevga(b) { ok = false; break }
                }
                ExplainPlay.applyHalf(b, HalfMove(from: src, to: b.points[d], color: you))
            }
            guard ok else { continue }
            valid.insert(mask)
            if ExplainPlay.terminal(b) { vals[mask] = b.variant.terminalValue(on: b, perspective: you) }
            else if b.variant.hasWon(you, on: b) { vals[mask] = 1 } else {
                pendingX += enc.encode(b, isWhitesTurn: !you.isWhite); pendingMask.append(mask)
            }
        }
        if !pendingMask.isEmpty {
            let v = try net.values(pendingX, n: pendingMask.count)
            for (j, m) in pendingMask.enumerated() { vals[m] = v[j] }
        }
        let full = (1 << n) - 1
        guard valid.contains(0), valid.contains(full) else { return [] }
        for mask in 0..<(1 << n) where !valid.contains(mask) {
            let near = (0..<n).map { mask ^ (1 << $0) }.filter { valid.contains($0) }.compactMap { vals[$0] }
            vals[mask] = near.isEmpty ? vals[0]! : near.reduce(0, +) / Float(near.count)
        }
        func fact(_ k: Int) -> Float { k <= 1 ? 1 : Float(k) * fact(k - 1) }
        var phi = [Float](repeating: 0, count: n)
        for k in 0..<n {
            for mask in 0..<(1 << n) where mask & (1 << k) == 0 {
                let r = mask.nonzeroBitCount
                let w = fact(r) * fact(n - r - 1) / fact(n)
                phi[k] += w * (vals[mask | (1 << k)]! - vals[mask]!)
            }
        }
        return players.enumerated().map { k, pl in Segment(played: pl.0, from: pl.1.0, to: pl.1.1, pp: phi[k] * 100) }
    }
}
