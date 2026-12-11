/// #347 — which board points an explanation talks about, for the drill's subtle point-number
/// highlight. All numbers are the mover's own (24 → 1 along their path), the same numbering
/// the texts and the move notation use; 0 ("off") is dropped.
extension ExplanationPacket {
    /// The points the explanation's sentences name.
    /// - `solution == false` (before the solution is shown): only what concerns the move
    ///   being explained — the costly part of it and the checker an opponent roll pins (Portes: hits) —
    ///   never the best move's parts, which would give the answer away.
    /// - `solution == true`: also the best move's key part and the counterfactual edit.
    public func mentionedPoints(solution: Bool) -> Set<Int> {
        var out = Set<Int>()
        func add(_ p: Int) { if (1...24).contains(p) { out.insert(p) } }
        func add(_ s: Segment) { add(s.from); add(s.to) }
        // The costly part of the explained move (text + plain problem + hints).
        if let s = segments.filter({ $0.played && $0.pp >= 0.5 }).max(by: { $0.pp < $1.pp }) { add(s) }
        // A pin on one of your points (worse after the explained move).
        for r in rolls where (r.kind == "pinOn" || r.kind == "hitOn") && r.played > r.best { if let p = r.point { add(p) } }
        if solution {
            if let s = segments.first, abs(s.pp) >= 0.5 { add(s) }
            for s in segments where !s.played && s.pp >= 0.5 { add(s) }
            for r in rolls where r.kind == "pinOn" || r.kind == "hitOn" { if let p = r.point { add(p) } }
            if let e = edit { add(e.from); add(e.to) }
        }
        return out
    }
}
