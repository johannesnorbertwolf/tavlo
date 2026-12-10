import Foundation

/// The explainer's executable board language (mirrors `explain/boardlang.py`): JSON
/// trees `{"op", "args", params}` over rules-level primitives, evaluated on one
/// `ExplainPosition`. Values are a SCALAR or a FIELD (one number per YOUR point 1…24).
/// Concept programs in `ExplainerVocabulary.json` were validated in Python on held-out
/// positions; parity with the Python evaluator is pinned by `ExplainParityTests`.
public indirect enum BoardProgram: Sendable, Equatable {
    case number(Float)
    case node(op: String, args: [BoardProgram], params: [String: String])

    /// Parse a program from its JSON object (as decoded by `JSONSerialization`).
    public init(json: Any) throws {
        if let n = json as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            self = .number(n.floatValue); return
        }
        guard let d = json as? [String: Any], let op = d["op"] as? String else {
            throw ExplainerError.badProgram("not a program node")
        }
        var args: [BoardProgram] = []
        if let a = d["args"] {
            let list = (a as? [Any]) ?? [a]
            args = try list.map { try BoardProgram(json: $0) }
        }
        var params: [String: String] = [:]
        for (k, v) in d where k != "op" && k != "args" {
            if let n = v as? NSNumber { params[k] = n.stringValue } else if let s = v as? String { params[k] = s }
        }
        self = .node(op: op, args: args, params: params)
    }

    /// The program's scalar value on `pos` (a FIELD result is an error, NaN/∞ → 0).
    public func scalar(on pos: ExplainPosition) throws -> Float {
        let ctx = ProgramContext(pos)
        switch try ctx.eval(self) {
        case .scalar(let v): return v.isFinite ? v : 0
        case .field: throw ExplainerError.badProgram("program returns a FIELD")
        }
    }
}

enum ProgramValue {
    case scalar(Float)
    case field([Float])
}

/// Evaluation of programs on one position (caches the dice reach tables).
final class ProgramContext {
    let pos: ExplainPosition
    private var reachCache: [String: [[Bool]]] = [:]   // side -> 36 rolls × 24 points
    private var playableCache: [String: [[Bool]]] = [:]   // side -> 6 dice × 24 points

    init(_ pos: ExplainPosition) {
        self.pos = pos
        fevga = pos.fevga
        std = pos.std
        portes = pos.portes
        pathYou = Array((0..<24).reversed())
        pathOpp = ExplainPosition.oppPathPoints(fevga: pos.fevga).map { $0 - 1 }
    }

    /// Standard Plakoto: a larger die bears off from the side's highest point.
    let std: Bool
    /// Portes: the bar (enter first; shots from the bar), larger-die bear-off.
    let portes: Bool
    private func bar(_ s: String) -> Float { Float((s == "you" || s == "me") ? pos.meBar : pos.opBar) }

    /// Portes: side `s` can enter from the bar with die 1…6 (its path points 1…6 open).
    func entryOpen(_ s: String) throws -> [Bool] {
        Array(toPath(try openFor(s).map { $0 > 0 }, s)[0..<6])
    }

    /// Portes reach with the bar, in the attacker's path order (mirrors `_reach_portes`).
    private func reachPortes(_ attacker: String) throws -> [[Bool]] {
        let src = toPath(try side(attacker).n.map { $0 > 0 }, attacker)
        let open = toPath(try openFor(attacker).map { $0 > 0 }, attacker)
        let barN = Int(bar(attacker))
        func step(_ m: [Bool], _ d: Int) -> [Bool] {
            var out = [Bool](repeating: false, count: 24)
            for k in d..<24 where m[k - d] && open[k] { out[k] = true }
            return out
        }
        func enter(_ d: Int) -> [Bool] {
            var out = [Bool](repeating: false, count: 24)
            out[d - 1] = open[d - 1]
            return out
        }
        func or(_ xs: [Bool]...) -> [Bool] { (0..<24).map { k in xs.contains { $0[k] } } }
        let none = [Bool](repeating: false, count: 24)
        var single: [[Bool]] = [[]]
        for d in 1...6 { single.append(step(src, d)) }
        var res: [[Bool]] = []
        for a in 1...6 {
            for b in 1...6 {
                var acc: [Bool]
                if a == b {
                    if barN == 0 {
                        acc = none
                        var cur = src
                        for _ in 0..<4 { cur = step(cur, a); acc = or(acc, cur) }
                    } else {
                        let e = enter(a)
                        acc = none
                        if e.contains(true) {
                            let m = min(barN, 4)
                            acc = e
                            var ce = e, cs = src
                            for _ in 0..<(4 - m) { ce = step(ce, a); cs = step(cs, a); acc = or(acc, ce, cs) }
                        }
                    }
                } else {
                    let ea = enter(a), eb = enter(b)
                    if barN == 0 {
                        acc = or(single[a], single[b], step(single[a], b), step(single[b], a))
                    } else if barN == 1 {
                        acc = or(ea, eb, step(ea, b), step(eb, a),
                                 ea.contains(true) ? single[b] : none, eb.contains(true) ? single[a] : none)
                    } else {
                        acc = or(ea, eb)
                    }
                }
                res.append(fromPath(acc, attacker, fill: false))
            }
        }
        return res
    }
    // ── Fevga: per-side path order (index k = k-th point from the side's start) ──
    let fevga: Bool
    let pathYou: [Int]
    let pathOpp: [Int]
    private func path(_ s: String) -> [Int] { (s == "you" || s == "me") ? pathYou : pathOpp }
    private func toPath<T>(_ f: [T], _ s: String) -> [T] { path(s).map { f[$0] } }
    private func fromPath<T>(_ g: [T], _ s: String, fill: T) -> [T] {
        var out = [T](repeating: fill, count: 24)
        for (k, p) in path(s).enumerated() { out[p] = g[k] }
        return out
    }

    /// Fevga first-checker rule: side has a checker past the opponent's start (path ≥ 14) or off.
    func unlocked(_ s: String) throws -> Bool {
        let n = toPath(try side(s).n, s)
        let off = (s == "you" || s == "me") ? pos.meOff : pos.opOff
        return n[13..<24].contains { $0 > 0 } || off > 0
    }

    /// Fevga: per die 1…6, in PATH order: the checker at path k can play the die (open
    /// point, or bear off once all are home: exact, or larger from the rearmost checker);
    /// the start lock keeps checkers on the start while another one is out and still locked.
    private func pathMoves(_ s: String) throws -> [[Bool]] {
        let np = toPath(try side(s).n, s)
        var src = np.map { $0 > 0 }
        if try !unlocked(s), np[1...].contains(where: { $0 > 0 }) { src[0] = false }
        let open = toPath(try openFor(s).map { $0 > 0 }, s)
        let home = try allHome(s)
        let rear = src.firstIndex(of: true) ?? 99
        return (1...6).map { die in
            (0..<24).map { k in
                guard src[k] else { return false }
                if k + die < 24 { return open[k + die] }
                return home && (k == 24 - die || (k > 24 - die && k == rear))
            }
        }
    }

    // (free checkers, trapped (own checker pinned), pinning (enemy pinned under), direction)
    private func side(_ s: String) throws -> (n: [Float], trapped: [Float], pinning: [Float], dir: Int) {
        let f: ([Int]) -> [Float] = { $0.map(Float.init) }
        switch s {
        case "you", "me": return (f(pos.meN), f(pos.meTrap), f(pos.opTrap), -1)
        case "opp": return (f(pos.opN), f(pos.opTrap), f(pos.meTrap), +1)
        default: throw ExplainerError.badProgram("bad side \(s)")
        }
    }

    private static func other(_ s: String) -> String { (s == "you" || s == "me") ? "opp" : "you" }

    func held(_ s: String) throws -> [Float] {
        let (n, _, pin, _) = try side(s)
        if fevga { return n.map { $0 >= 1 ? 1 : 0 } }
        return (0..<24).map { (n[$0] >= 2 || (n[$0] >= 1 && pin[$0] > 0)) ? 1 : 0 }
    }

    func blot(_ s: String) throws -> [Float] {
        let (n, _, pin, _) = try side(s)
        if fevga { return n.map { $0 == 1 ? 1 : 0 } }
        return (0..<24).map { (n[$0] == 1 && pin[$0] == 0) ? 1 : 0 }
    }

    func openFor(_ s: String) throws -> [Float] {
        let (on, _, opin, _) = try side(Self.other(s))
        if fevga { return on.map { $0 == 0 ? 1 : 0 } }
        return (0..<24).map { (on[$0] >= 2 || (on[$0] == 1 && opin[$0] > 0)) ? 0 : 1 }
    }

    /// Every checker of side `s` is in its home board (none trapped).
    func allHome(_ s: String) throws -> Bool {
        let (n, tr, _, dir) = try side(s)
        if fevga { return toPath(n, s)[0..<18].allSatisfy { $0 == 0 } }
        let outside = dir < 0 ? 6..<24 : 0..<18
        return outside.allSatisfy { n[$0] + tr[$0] == 0 } && bar(s) == 0
    }

    /// Per die value 1…6 and point: can a free checker of `s` there play that die
    /// (land on an open point, or bear off with the exact number once all are home).
    func playable(_ s: String) throws -> [[Bool]] {
        let key = "playable_" + (s == "me" ? "you" : s)
        if let r = playableCache[key] { return r }
        if fevga {
            let out = try pathMoves(s).map { fromPath($0, s, fill: false) }
            playableCache[key] = out
            return out
        }
        let (n, tr, _, dir) = try side(s)
        let open = try openFor(s).map { $0 > 0 }
        let home = try allHome(s)
        // pips to bear off from p; standard Plakoto: the farthest occupied point (own pinned count)
        let dist: (Int) -> Int = { p in dir < 0 ? p + 1 : 24 - p }
        let larger = std || portes
        let onBar = portes && bar(s) > 0
        let far = larger ? (0..<24).filter { n[$0] + tr[$0] > 0 }.map(dist).max() ?? 0 : 0
        var out: [[Bool]] = []
        for die in 1...6 {
            out.append((0..<24).map { p in
                guard n[p] > 0, !onBar else { return false }
                let q = p + dir * die
                if q >= 0, q < 24 { return open[q] }
                return home && (dist(p) == die || (larger && dist(p) == far && die > dist(p)))
            })
        }
        playableCache[key] = out
        return out
    }

    /// For each of the 36 ordered rolls: can `attacker` land on each point.
    func reach(_ attacker: String) throws -> [[Bool]] {
        let key = attacker == "me" ? "you" : attacker
        if let r = reachCache[key] { return r }
        if portes {
            let r = try reachPortes(attacker)
            reachCache[key] = r
            return r
        }
        var (n, _, _, dir) = try side(attacker)
        var src = n.map { $0 > 0 }
        var open = try openFor(attacker).map { $0 > 0 }
        if fevga {   // work in the attacker's path order, map back to points at the end
            src = toPath(src, attacker); open = toPath(open, attacker); dir = +1   // out[k] = m[k − d]
            n = []
        }
        func step(_ m: [Bool], _ d: Int) -> [Bool] {
            var out = [Bool](repeating: false, count: 24)
            for p in 0..<24 {
                let q = p - dir * d          // out[p] = m[p - dir·d]
                if q >= 0, q < 24, m[q], open[p] { out[p] = true }
            }
            return out
        }
        var single: [[Bool]] = [[]]
        for d in 1...6 { single.append(step(src, d)) }
        var res: [[Bool]] = []
        for a in 1...6 {
            for b in 1...6 {
                var acc = [Bool](repeating: false, count: 24)
                if a == b {
                    var cur = src
                    for _ in 0..<4 {
                        cur = step(cur, a)
                        for p in 0..<24 where cur[p] { acc[p] = true }
                    }
                } else {
                    let ab = step(single[a], b), ba = step(single[b], a)
                    for p in 0..<24 { acc[p] = single[a][p] || single[b][p] || ab[p] || ba[p] }
                }
                res.append(fevga ? fromPath(acc, attacker, fill: false) : acc)
            }
        }
        reachCache[key] = res
        return res
    }

    private func num(_ s: String?, _ dflt: Double) -> Double {
        guard let s, let v = Double(s) else { return dflt }
        return v
    }

    private static func lift(_ a: ProgramValue, _ b: ProgramValue, _ f: (Float, Float) -> Float) -> ProgramValue {
        switch (a, b) {
        case (.scalar(let x), .scalar(let y)): return .scalar(f(x, y))
        case (.field(let x), .scalar(let y)): return .field(x.map { f($0, y) })
        case (.scalar(let x), .field(let y)): return .field(y.map { f(x, $0) })
        case (.field(let x), .field(let y)): return .field(zip(x, y).map { f($0, $1) })
        }
    }

    private static func map(_ a: ProgramValue, _ f: (Float) -> Float) -> ProgramValue {
        switch a {
        case .scalar(let x): return .scalar(f(x))
        case .field(let x): return .field(x.map(f))
        }
    }

    func eval(_ prog: BoardProgram) throws -> ProgramValue {
        guard case .node(let op, let args, let params) = prog else {
            if case .number(let v) = prog { return .scalar(v) }
            throw ExplainerError.badProgram("bad node")
        }
        let s = params["side"] ?? "you"
        func A(_ i: Int) throws -> ProgramValue {
            guard i < args.count else { throw ExplainerError.badProgram("\(op): missing argument \(i)") }
            return try eval(args[i])
        }
        func F(_ i: Int) throws -> [Float] {
            guard case .field(let f) = try A(i) else { throw ExplainerError.badProgram("\(op): argument \(i) must be a FIELD") }
            return f
        }
        switch op {
        // fields
        case "checkers": return .field(try side(s).n)
        case "held": return .field(try held(s))
        case "blot": return .field(try blot(s))
        case "single" where fevga: return .field(try blot(s))
        case "spares" where fevga: return .field(try side(s).n.map { max($0 - 1, 0) })
        case "gap" where fevga, "wall" where fevga:
            // first point held by the other side ahead along s's path, and the enemy run there
            let e = toPath(try held(Self.other(s)), s).map { $0 > 0 }
            var run = [Float](repeating: 0, count: 25)
            for k in stride(from: 23, through: 0, by: -1) { run[k] = e[k] ? run[k + 1] + 1 : 0 }
            var g = [Float](repeating: 0, count: 24)
            var next = 24
            for j in stride(from: 23, through: 0, by: -1) {
                if next < 24 { g[j] = op == "gap" ? Float(next - j) : run[next] }
                if e[j] { next = j }
            }
            return .field(fromPath(g, s, fill: 0))
        case "reach" where fevga:
            let r = try reach(s)
            return .field((0..<24).map { p in Float(r.reduce(0) { $0 + ($1[p] ? 1 : 0) }) })
        case "locked" where fevga: return .scalar(try unlocked(s) ? 0 : 1)
        case "pinning": return .field(try side(s).pinning.map { $0 > 0 ? 1 : 0 })
        case "trapped": return .field(try side(s).trapped.map { $0 > 0 ? 1 : 0 })
        case "open": return .field(try openFor(s))
        case "shots":
            let r = try reach(Self.other(s))
            return .field((0..<24).map { p in Float(r.reduce(0) { $0 + ($1[p] ? 1 : 0) }) })
        case "mobile":
            let pl = try playable(s)
            return .field((0..<24).map { p in Float(pl.filter { $0[p] }.count) })
        case "point": return .field((1...24).map(Float.init))
        case "zone":
            var lo = 1, hi = 24
            if let name = params["name"], fevga {
                switch name {
                case "your_home": (lo, hi) = (1, 6)
                case "opp_start_table": (lo, hi) = (7, 12)
                case "opp_home": (lo, hi) = (13, 18)
                case "your_start_table": (lo, hi) = (19, 24)
                case "all": (lo, hi) = (1, 24)
                default: throw ExplainerError.badProgram("unknown zone \(name)")
                }
            } else if let name = params["name"] {
                switch name {
                case "your_home": (lo, hi) = (1, 6)
                case "your_outer": (lo, hi) = (7, 12)
                case "opp_outer": (lo, hi) = (13, 18)
                case "opp_home": (lo, hi) = (19, 24)
                case "all": (lo, hi) = (1, 24)
                default: throw ExplainerError.badProgram("unknown zone \(name)")
                }
            } else {
                lo = Int(num(params["from"], 1)); hi = Int(num(params["to"], 24))
            }
            let a = min(lo, hi), b = max(lo, hi)
            return .field((1...24).map { ($0 >= max(a, 1) && $0 <= min(b, 24)) ? 1 : 0 })
        case "shift":
            let f = try F(0), k = Int(num(params["k"], 0))
            return .field((0..<24).map { p in (p + k >= 0 && p + k < 24) ? f[p + k] : 0 })
        case "window":
            let f = try F(0)
            let lo = Int(num(params["lo"], 0)), hi = Int(num(params["hi"], 0))
            var out = [Float](repeating: 0, count: 24)
            for k in min(lo, hi)...max(lo, hi) {
                for p in 0..<24 where p + k >= 0 && p + k < 24 { out[p] += f[p + k] }
            }
            return .field(out)
        case "ahead" where fevga, "behind" where fevga:
            let g = toPath(try F(0), s)
            var out = [Float](repeating: 0, count: 24)
            let total = g.reduce(0, +)
            var cum: Float = 0
            for k in 0..<24 {
                let before = cum            // path positions < k (passed)
                cum += g[k]
                out[k] = op == "ahead" ? total - cum : before
            }
            return .field(fromPath(out, s, fill: 0))
        case "ahead", "behind":
            // ahead: points side still has to travel to (you: lower, opp: higher); behind: the rest
            let f = try F(0), dir = try side(s).dir
            let lower = (op == "ahead") == (dir < 0)
            return .field((0..<24).map { p in
                lower ? f[0..<p].reduce(0, +) : f[(p + 1)..<24].reduce(0, +)
            })
        // reductions
        case "sum": return .scalar(try F(0).reduce(0, +))
        case "max": return .scalar(try F(0).max() ?? 0)
        case "min": return .scalar(try F(0).min() ?? 0)
        case "count": return .scalar(Float(try F(0).filter { $0 > 0 }.count))
        case "first":
            let f = try F(0)
            return .scalar(Float((0..<24).first { f[$0] > 0 }.map { $0 + 1 } ?? 0))
        case "last":
            let f = try F(0)
            return .scalar(Float((0..<24).last { f[$0] > 0 }.map { $0 + 1 } ?? 0))
        // scalars
        case "pips" where fevga:
            let n = toPath(try side(s).n, s)
            return .scalar((0..<24).reduce(Float(0)) { $0 + n[$1] * Float(24 - $1) })
        case "on_start" where fevga: return .scalar(toPath(try side(s).n, s)[0])
        case "start_trapped" where fevga: return .scalar(0)
        case "max_prime" where fevga:
            let lo0 = Int(num(params["from"], 1)), hi0 = Int(num(params["to"], 24))
            let lo = min(lo0, hi0), hi = max(lo0, hi0)
            var h = try held(s)
            for p in 0..<24 where !(p + 1 >= max(lo, 1) && p + 1 <= min(hi, 24)) { h[p] = 0 }
            let hp = toPath(h, s)
            var run: Float = 0, best: Float = 0
            for j in 0..<24 { run = (run + 1) * hp[j]; best = max(best, run) }
            return .scalar(best)
        case "timing" where fevga:
            let n = toPath(try side(s).n, s)
            return .scalar((0..<24).reduce(Float(0)) { $0 + max(n[$1] - 1, 0) * Float(24 - $1) })
        case "blocked_rolls" where fevga:
            let can = try pathMoves(s).map { $0.contains(true) }
            var blocked: Float = 0
            for a in 0..<6 { for b in 0..<6 where !can[a] && !can[b] { blocked += 1 } }
            return .scalar(blocked)
        case "contact" where fevga:
            for side_ in ["you", "opp"] {
                let mine = toPath(try side(side_).n, side_).map { $0 > 0 }
                let theirs = toPath(try side(Self.other(side_)).n, side_).map { $0 > 0 }
                if let first = mine.firstIndex(of: true), let last = theirs.lastIndex(of: true), last > first {
                    return .scalar(1)
                }
            }
            return .scalar(0)
        case "rear" where fevga:
            let occ = toPath(try side(s).n, s).map { $0 > 0 }
            return .scalar(Float((occ.firstIndex(of: true) ?? 24) + 1))
        case "pips":
            let (n, tr, _, dir) = try side(s)
            var t: Float = 0
            for k in 0..<24 { t += (n[k] + tr[k]) * Float(dir < 0 ? k + 1 : 24 - k) }
            return .scalar(t + 25 * bar(s))
        case "bar" where portes: return .scalar(bar(s))
        case "entry_open" where portes: return .scalar(Float(try entryOpen(s).filter { $0 }.count))
        case "borne_off": return .scalar(Float((s == "you" || s == "me") ? pos.meOff : pos.opOff))
        case "on_start":
            let n = try side(s).n
            return .scalar((s == "you" || s == "me") ? n[23] : n[0])
        case "start_trapped", "mother_pinned" where std:
            let tr = try side(s).trapped
            return .scalar((s == "you" || s == "me") ? tr[23] : tr[0])
        case "max_prime":
            let h = try held(s)
            let lo = Int(num(params["from"], 1)), hi = Int(num(params["to"], 24))
            var run: Float = 0, best: Float = 0
            if lo <= hi {
                for j in max(lo, 1)...min(hi, 24) {
                    run = (run + 1) * h[j - 1]
                    best = max(best, run)
                }
            }
            return .scalar(best)
        case "rolls_hitting":
            let mask = try F(0).map { $0 > 0 }
            let r = try reach(Self.other(s))
            return .scalar(Float(r.filter { roll in (0..<24).contains { roll[$0] && mask[$0] } }.count))
        case "blocked_rolls":
            let pl = try playable(s)
            var can = pl.map { $0.contains(true) }
            if portes && bar(s) > 0 { can = try entryOpen(s) }
            var blocked: Float = 0
            for a in 0..<6 { for b in 0..<6 where !can[a] && !can[b] { blocked += 1 } }
            return .scalar(blocked)
        case "contact":
            var myRear = 0, oppRear = 99
            for k in 0..<24 {
                if pos.meN[k] + pos.meTrap[k] > 0 { myRear = max(myRear, k + 1) }
                if pos.opN[k] + pos.opTrap[k] > 0 { oppRear = min(oppRear, k + 1) }
            }
            return .scalar(myRear > oppRear || pos.meBar > 0 || pos.opBar > 0 ? 1 : 0)
        case "rear":
            let (n, tr, _, dir) = try side(s)
            var v = 99
            for k in 0..<24 where n[k] + tr[k] > 0 { v = min(v, dir < 0 ? 24 - k : k + 1) }
            if bar(s) > 0 { v = 0 }   // Portes: a checker on the bar is behind the start
            return .scalar(Float(v == 99 ? 25 : v))
        // arithmetic / logic
        case "add", "mul", "and", "or":
            guard !args.isEmpty else { throw ExplainerError.badProgram("\(op): needs arguments") }
            var acc = try A(0)
            for i in 1..<max(args.count, 1) where i < args.count {
                let x = try A(i)
                switch op {
                case "add": acc = Self.lift(acc, x, +)
                case "mul": acc = Self.lift(acc, x, *)
                case "and": acc = Self.lift(acc, x) { ($0 > 0 && $1 > 0) ? 1 : 0 }
                default: acc = Self.lift(acc, x) { ($0 > 0 || $1 > 0) ? 1 : 0 }
                }
            }
            if (op == "and" || op == "or") && args.count == 1 { acc = Self.map(acc) { $0 > 0 ? 1 : 0 } }
            return acc
        case "sub": return Self.lift(try A(0), try A(1), -)
        case "div": return Self.lift(try A(0), try A(1)) { abs($1) > 1e-9 ? $0 / $1 : 0 }
        case "min2": return Self.lift(try A(0), try A(1)) { min($0, $1) }
        case "max2": return Self.lift(try A(0), try A(1)) { max($0, $1) }
        case "gt": return Self.lift(try A(0), try A(1)) { $0 > $1 ? 1 : 0 }
        case "ge": return Self.lift(try A(0), try A(1)) { $0 >= $1 ? 1 : 0 }
        case "lt": return Self.lift(try A(0), try A(1)) { $0 < $1 ? 1 : 0 }
        case "le": return Self.lift(try A(0), try A(1)) { $0 <= $1 ? 1 : 0 }
        case "eq": return Self.lift(try A(0), try A(1)) { abs($0 - $1) < 1e-6 ? 1 : 0 }
        case "neg": return Self.map(try A(0)) { -$0 }
        case "abs": return Self.map(try A(0)) { abs($0) }
        case "not": return Self.map(try A(0)) { $0 <= 0 ? 1 : 0 }
        case "clip":
            let lo = Float(num(params["lo"], -1e9)), hi = Float(num(params["hi"], 1e9))
            return Self.map(try A(0)) { min(max($0, lo), hi) }
        case "if":
            let c = try A(0), a = try A(1), b = try A(2)
            // where(c > 0, a, b), broadcasting scalars against fields
            func asField(_ v: ProgramValue) -> [Float]? { if case .field(let f) = v { return f }; return nil }
            func at(_ v: ProgramValue, _ p: Int) -> Float {
                switch v { case .scalar(let x): return x; case .field(let f): return f[p] }
            }
            if asField(c) == nil && asField(a) == nil && asField(b) == nil {
                return .scalar(at(c, 0) > 0 ? at(a, 0) : at(b, 0))
            }
            return .field((0..<24).map { at(c, $0) > 0 ? at(a, $0) : at(b, $0) })
        default:
            throw ExplainerError.badProgram("unknown op \(op)")
        }
    }
}
