import Foundation

/// One explained decision (§5.8 of `docs/explainer-research-design.md`): the computed
/// facts behind "why is the best move better than the played one". Language-neutral and
/// persisted with the game's analysis (`AnalysisEntry.explanation`); the text is rendered
/// on demand by `ExplanationText`. Points are in the MOVER's path coordinates
/// (24 → 1, 0 = borne off; Portes: a segment from 25 = from the bar); pp = percentage points of the mover's win chance.
public struct ExplanationPacket: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public struct Segment: Codable, Equatable, Sendable {
        /// A piece of the played move (pp = what undoing it would gain) or of the best move
        /// (pp = what adding it would gain).
        public let played: Bool
        public let from: Int
        public let to: Int
        public let pp: Double
    }

    public struct Reason: Codable, Equatable, Sendable {
        /// Vocabulary concept id (`C<unit>`).
        public let concept: String
        public let unit: Int
        /// The concept's program value after the played / the best move.
        public let played: Double
        public let best: Double
        /// The unit's attribution in pp (> 0 favours the best move).
        public let pp: Double
    }

    public struct RollFact: Codable, Equatable, Sendable {
        /// "pin" (opponent pins one of your checkers), "pinOn" (… on `point`), "pass",
        /// Portes: "hit" / "hitOn" (the opponent hits your blot),
        /// "point" (opponent makes a new point), "win"; Fevga: "block" (the opponent traps
        /// more of your checkers behind a block of 4+ points).
        public let kind: String
        public let point: Int?
        /// Rolls out of 36 after the played / the best move.
        public let played: Int
        public let best: Int
    }

    public struct EventFact: Codable, Equatable, Sendable {
        /// `you_<event>@<plies>` / `opp_<event>@<plies>` / `race_reached@<plies>`.
        public let event: String
        public let played: Double
        public let best: Double
        public let ciLow: Double
        public let ciHigh: Double
    }

    public struct EditFact: Codable, Equatable, Sendable {
        public let from: Int
        public let to: Int
        public let recovers: Double
    }

    public let version: Int
    public let vocabulary: String
    /// The explained moves as `[from, to]` board-index pairs.
    public let playedMove: [[Int]]
    public let bestMove: [[Int]]
    public let die1: Int
    public let die2: Int
    public let playedText: String
    public let bestText: String
    /// The gap the analysis reported (2/3-ply), if known; `staticPP` is the net's own.
    public let gapPP: Double?
    public let staticPP: Double
    public let segments: [Segment]
    public let reasons: [Reason]
    public let unnamedPP: Double
    public let rolls: [RollFact]
    public let events: [EventFact]
    public let edit: EditFact?
    /// Copying the top-3 attributed L2 units from the best into the played position
    /// recovers this share of the static gap (faithfulness of the mechanism channel).
    public let top3Sufficiency: Double
    public let namedSufficiency: Double
    public let rolloutPairs: Int

    /// The gap shown to the player: the analysis's when known, else the static one.
    public var displayGapPP: Double { gapPP ?? staticPP }
}

/// Builds `ExplanationPacket`s on device for house Plakoto (gold_v11 + its vocabulary),
/// standard Plakoto (plakoto_standard_gold_v7, #335), Fevga (fevga_gold_v4) and Portes
/// (portes_gold_v5, #334); each has its
/// own net and vocabulary, and the vocabulary's `variant` picks the rules.
/// Mirrors `explain/narrate.py build_packets`; every channel is pinned to the Python
/// research code by the parity tests. Synchronous and CPU-bound: run it off the main
/// actor (the analysis service does).
public final class MoveExplainer: @unchecked Sendable {
    public struct Settings: Sendable, Equatable {
        /// Paired rollouts per decision (E0 used 300; fewer on slow devices).
        public var rolloutPairs = 300
        public var rolloutDepth = 16
        /// Only decisions losing at least this much are explained.
        public var minGapPP = 3.0
        public init(rolloutPairs: Int = 300, rolloutDepth: Int = 16, minGapPP: Double = 3.0) {
            self.rolloutPairs = rolloutPairs; self.rolloutDepth = rolloutDepth; self.minGapPP = minGapPP
        }
    }

    public let net: ExplainerNet
    public let vocabulary: ExplainerVocabulary
    public let settings: Settings
    let config: GameConfig
    let encoder: any BoardEncoding
    /// Fevga rules and coordinates (from the vocabulary's variant).
    let fevga: Bool
    /// Portes rules (#334): hits, the bar, entering.
    let portes: Bool

    public init(net: ExplainerNet, vocabulary: ExplainerVocabulary, settings: Settings = Settings()) {
        self.net = net
        self.vocabulary = vocabulary
        self.settings = settings
        self.fevga = vocabulary.variant == GameVariants.fevga.id
        self.portes = vocabulary.variant == GameVariants.portes.id
        self.config = GameConfig(variant: GameVariants.variant(forID: vocabulary.variant) ?? GameVariants.plakoto)
        self.encoder = config.variant.makeEncoder(config: config)
    }

    /// The variants the explainer has resources for.
    public static let variantIDs = [GameVariants.plakoto.id, GameVariants.plakotoStandard.id, GameVariants.fevga.id,
                                    GameVariants.portes.id]

    /// The bundled explainer for `variant` (house Plakoto by default), or `nil` if its
    /// resources are missing.
    public static func bundled(variant: String = GameVariants.plakoto.id,
                               settings: Settings = Settings()) -> MoveExplainer? {
        guard let net = ExplainerNet.bundled(variant: variant),
              let voc = ExplainerVocabulary.bundled(variant: variant) else { return nil }
        return MoveExplainer(net: net, vocabulary: voc, settings: settings)
    }

    /// The same net and vocabulary with other settings (the drill explains live with
    /// fewer rollout pairs, so the answer comes in well under a second on a phone).
    public func with(settings: Settings) -> MoveExplainer {
        MoveExplainer(net: net, vocabulary: vocabulary, settings: settings)
    }

    /// Settings for explaining while the player waits (the drill, #327).
    public static let interactive = Settings(rolloutPairs: 100)

    /// A copy whose every network batch calls `checkpoint` first (pause / cancel).
    public func throttled(by checkpoint: @escaping @Sendable () throws -> Void) -> MoveExplainer {
        MoveExplainer(net: net.throttled(by: checkpoint), vocabulary: vocabulary, settings: settings)
    }

    /// Whether games under `config` can be explained (house or standard Plakoto, Fevga or Portes; no handicap rules).
    public static func supports(_ config: GameConfig) -> Bool {
        variantIDs.contains(config.variant.id) && config.handicapRules == nil
    }

    /// Explain why `best` beats `played` for `mover` from `before` with dice (`die1`,`die2`).
    /// Moves are `[from, to]` board-index pairs (as in `PlyRecord`). Throws
    /// `ExplainerError.notApplicable` when a move ends the game (nothing to explain)
    /// or the moves are equal; rethrows the checkpoint's error when cancelled.
    public func explain(before: GameBoard, mover you: Color, die1: Int, die2: Int,
                        played: [[Int]], best: [[Int]], gapPP: Double? = nil,
                        seed: UInt64 = 0) throws -> ExplanationPacket {
        guard played != best else { throw ExplainerError.notApplicable }
        let b0 = ExplainPlay.copy(before)
        func after(_ pairs: [[Int]]) -> GameBoard {
            let b = ExplainPlay.copy(b0)
            for h in pairs { ExplainPlay.applyHalf(b, HalfMove(from: b.points[h[0]], to: b.points[h[1]], color: you)) }
            return b
        }
        let bA = after(played), bB = after(best)
        let variant = config.variant
        if variant.hasWon(you, on: bA) || variant.hasWon(you, on: bB) || variant.isOver(on: bA) || variant.isOver(on: bB) {
            throw ExplainerError.notApplicable
        }

        // mechanism: L2 attribution
        let xA = encoder.encode(bA, isWhitesTurn: !you.isWhite), xB = encoder.encode(bB, isWhitesTurn: !you.isWhite)
        let l2 = try ExplainAttribution.l2(net, xA: xA, xB: xB)
        let pA = ExplainPosition(board: bA, you: you, fevga: fevga), pB = ExplainPosition(board: bB, you: you, fevga: fevga)
        var reasons: [ExplanationPacket.Reason] = []
        var other = 0.0
        for u in l2.order.prefix(6) {
            let pp = Double(l2.attr[u]) * 100
            if let c = vocabulary.byUnit[u], reasons.count < 3, abs(pp) >= 0.3 {
                let va = Double(try c.program.scalar(on: pA)), vb = Double(try c.program.scalar(on: pB))
                if abs(va - vb) < 1e-6 { other += pp; continue }
                reasons.append(.init(concept: c.id, unit: u, played: va, best: vb, pp: pp))
            } else if vocabulary.byUnit[u] == nil {
                other += pp
            }
        }
        let (suf, _) = try ExplainAttribution.recover(net, l2, units: Array(l2.order.prefix(3)))
        let (nsuf, _) = try ExplainAttribution.recover(net, l2, units: reasons.map(\.unit))

        // move segments
        let segs = try ExplainAttribution.segments(net, encoder, before: b0, you: you, played: played, best: best)
        let segFacts = segs.sorted { abs($0.pp) > abs($1.pp) }.prefix(3).map {
            ExplanationPacket.Segment(played: $0.played, from: portes && ($0.from == 0 || $0.from == 25) ? 25
                                                               : Self.youPoint($0.from, you, fevga: fevga),
                                      to: Self.youPoint($0.to, you, fevga: fevga), pp: Double($0.pp))
        }

        // opponent-roll channel
        let rb = try ExplainAttribution.rollBreakdown(net, encoder, played: bA, best: bB, you: you)
        var rolls: [ExplanationPacket.RollFact] = []
        for (key, kind) in [("pins_your_checker_on", "pin"), ("hits_your_checker_on", "hit"), ("opp_blocks_you", "block"), ("opp_passes", "pass"),
                            ("opp_makes_point", "point"), ("opp_wins", "win")] {
            if let g = rb.groups[key], g.played != g.best {
                rolls.append(.init(kind: kind, point: nil, played: g.played, best: g.best))
            }
        }
        for (p, g) in rb.pinsByPoint.sorted(by: { abs($0.value.played - $0.value.best) > abs($1.value.played - $1.value.best)
                                                   || (abs($0.value.played - $0.value.best) == abs($1.value.played - $1.value.best) && $0.key < $1.key) }).prefix(2)
            where g.played != g.best {
            rolls.append(.init(kind: portes ? "hitOn" : "pinOn", point: p, played: g.played, best: g.best))
        }

        // consequences: paired rollouts with common dice
        var events: [ExplanationPacket.EventFact] = []
        if settings.rolloutPairs > 1 {
            let (evp, evb) = try ExplainPlay.pairedRollouts(net, encoder, played: bA, best: bB, you: you,
                                                            pairs: settings.rolloutPairs, depth: settings.rolloutDepth,
                                                            seed: seed)
            var seen = Set<String>()
            for s in ExplainPlay.eventShifts(evp, evb, grammar: ExplainPlay.grammar(bA)).filter({ $0.significant && abs($0.shift) >= 0.05 })
                .sorted(by: { abs($0.shift) > abs($1.shift) }) {
                let base = String(s.event.split(separator: "@")[0])
                guard !seen.contains(base) else { continue }
                seen.insert(base)
                events.append(.init(event: s.event, played: s.played, best: s.best, ciLow: s.ciLow, ciHigh: s.ciHigh))
                if events.count >= 3 { break }
            }
        }

        // counterfactual edit
        let ed = try ExplainAttribution.edits(net, encoder, bA, you: you, vA: l2.vA, vB: l2.vB)
        let edit = ed.best.map { ExplanationPacket.EditFact(from: $0.from, to: $0.to, recovers: Double($0.recovers)) }

        let dice = (die1, die2)
        return ExplanationPacket(
            version: ExplanationPacket.currentVersion, vocabulary: vocabulary.version,
            playedMove: played, bestMove: best, die1: max(dice.0, dice.1), die2: min(dice.0, dice.1),
            playedText: Self.notation(played, die1: die1, die2: die2, mover: you, before: b0),
            bestText: Self.notation(best, die1: die1, die2: die2, mover: you, before: b0),
            gapPP: gapPP, staticPP: Double(l2.gap) * 100, segments: Array(segFacts), reasons: reasons,
            unnamedPP: other, rolls: rolls, events: events, edit: edit,
            top3Sufficiency: Double(suf), namedSufficiency: reasons.isEmpty ? 0 : Double(nsuf),
            rolloutPairs: settings.rolloutPairs)
    }

    static func youPoint(_ i: Int, _ you: Color, fevga: Bool = false) -> Int {
        (i <= 0 || i >= 25) ? 0 : ExplainPosition.toYou(i, you: you, fevga: fevga)
    }

    static func notation(_ pairs: [[Int]], die1: Int, die2: Int, mover: Color, before: GameBoard) -> String {
        MoveNotation.describe(pairs, die1: die1, die2: die2, mover: mover, before: before).moveText
    }
}
