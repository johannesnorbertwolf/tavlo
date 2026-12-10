import Foundation

/// How costly a move was (#231), by its **absolute** decision loss — the win-chance
/// equivalent the played move gave up against the best (`PlyEvaluation.decisionLoss`,
/// in percentage points). Lower bounds are inclusive:
///
/// | Severity | Mark | Loss |
/// |---|---|---|
/// | `none` | — | < 2 pp |
/// | `inaccuracy` | ?! | 2 – 5 pp |
/// | `mistake` | ? | 5 – 10 pp |
/// | `blunder` | ?? | ≥ 10 pp |
///
/// Forced plies (`hadChoice == false`) are always `none`. Ordered: `blunder` is the
/// most severe, so `severity >= .mistake` reads naturally.
public enum MoveSeverity: Int, Comparable, CaseIterable, Sendable {
    case none = 0, inaccuracy, mistake, blunder

    /// Inclusive lower bounds, in win-chance-equivalent percentage points.
    public static let inaccuracyThreshold = 2.0
    public static let mistakeThreshold = 5.0
    public static let blunderThreshold = 10.0

    /// The annotation mark (`?!` / `?` / `??`), or `nil` for `none`.
    public var symbol: String? {
        switch self {
        case .none: return nil
        case .inaccuracy: return "?!"
        case .mistake: return "?"
        case .blunder: return "??"
        }
    }

    /// The severity of a decision loss of `lossPoints` percentage points. A tiny
    /// tolerance keeps a gap computed from `Float` scores (0.6 − 0.58 = 0.01999…) on
    /// the boundary it was meant to hit.
    public static func classify(lossPoints: Double) -> MoveSeverity {
        let loss = lossPoints + 1e-4
        if loss >= blunderThreshold { return .blunder }
        if loss >= mistakeThreshold { return .mistake }
        if loss >= inaccuracyThreshold { return .inaccuracy }
        return .none
    }

    public static func < (a: MoveSeverity, b: MoveSeverity) -> Bool { a.rawValue < b.rawValue }
}

/// One human ply, re-evaluated after the game. Ports the per-ply analysis of the
/// CLI's `_collect_blunders` (`play/loop.py`): the position the player faced, the
/// move they played and its score, and the AI's best move and score at the same
/// position. How costly the move was is `severity` (#231: none / inaccuracy /
/// mistake / blunder by absolute decision loss), so the analysis runs once and the
/// UI can filter at any level.
///
/// **Scores and 2-point variants.** `playedScore`/`bestScore` are the network value
/// `v ∈ [0, 1]`: a win probability for Plakoto, *normalized expected points*
/// `v = 0.5 + E / (2·maxPoints)` for variants with 2-point wins (`reportsEquity`).
/// `decisionLoss` converts a gap to **win-chance-equivalent percentage points** —
/// the single-game win chance that costs the same expected points (one point of
/// equity = 50 pp) — so the severity thresholds mean the same in every variant:
/// a blunder always gives up ≥ 0.2 expected points (10 pp in Plakoto, an equity
/// loss of ≥ 0.20 as `EvalScale` labels it in Portes/Fevga).
public struct PlyEvaluation: Sendable {
    /// 1-based index of this ply within `record.plies`.
    public let plyNumber: Int
    public let die1: Int
    public let die2: Int
    /// The board (per-point stacks, bottom→top) the player faced **before** moving.
    public let boardStacks: [[Color]]
    /// The side that made this move.
    public let mover: Color
    /// The move actually played, as recorded `[from, to]` half-move pairs.
    public let playedMove: [[Int]]
    /// Value for `mover` of the played move (1-ply afterstate at `depth`).
    public let playedScore: Float
    /// The AI's best legal move at this position, as `[from, to]` half-move pairs.
    public let bestMove: [[Int]]
    /// Value for `mover` of the best move.
    public let bestScore: Float
    /// Whether the position offered a real choice (more than one legal move). When
    /// `false` the ply was forced — a single legal move — so `playedMove == bestMove`
    /// and the UI should label it a no-decision rather than imply the player chose
    /// well. Forced plies are still evaluated and shown so the review timeline runs
    /// unbroken to the final move (#131).
    public let hadChoice: Bool
    /// Search depth this evaluation was scored at. Progressive analysis (#103) emits
    /// each ply first at depth 1, then re-emits it deeper (2, then 3 for the close
    /// calls); consumers key by `plyNumber` and replace with the deeper result.
    public let depth: Int
    /// The variant's `maxPoints` (1 = Plakoto's win probability, 2 = a 2-point
    /// variant's normalized equity). Scales gaps to `decisionLoss` (#231).
    public let pointScale: Int
    /// Played by the computer for the human via "Finish for me" (#350): shown labelled in the
    /// review, never graded (`severity` is `.none`), excluded from accuracy and the drill.
    public let autoplayed: Bool

    public init(plyNumber: Int, die1: Int, die2: Int, boardStacks: [[Color]],
                mover: Color, playedMove: [[Int]], playedScore: Float,
                bestMove: [[Int]], bestScore: Float, hadChoice: Bool = true,
                depth: Int = 2, pointScale: Int = 1, autoplayed: Bool = false) {
        self.autoplayed = autoplayed
        self.plyNumber = plyNumber
        self.die1 = die1
        self.die2 = die2
        self.boardStacks = boardStacks
        self.mover = mover
        self.playedMove = playedMove
        self.playedScore = playedScore
        self.bestMove = bestMove
        self.bestScore = bestScore
        self.hadChoice = hadChoice
        self.depth = depth
        self.pointScale = max(1, pointScale)
    }

    /// Relative shortfall of the played move vs the best, `(best - played)/best`,
    /// guarding `best == 0`. Only drives the 3-ply refinement band now; flagging
    /// uses the absolute `severity` (#231).
    public var relativeGap: Double {
        bestScore > 0 ? Double(bestScore - playedScore) / Double(bestScore) : 0
    }

    /// Absolute value shortfall in raw network units, in [0, 1].
    public var absoluteGap: Double { Double(max(0, bestScore - playedScore)) }

    /// The decision loss in **win-chance-equivalent percentage points** (#231):
    /// `absoluteGap · 100 · pointScale`. Plakoto: the win chance given up. 2-point
    /// variants: the expected-points loss × 50 (see the type doc).
    public var decisionLoss: Double { absoluteGap * 100 * Double(pointScale) }

    /// none / inaccuracy / mistake / blunder by `decisionLoss` (#231). Forced plies
    /// are always `none`.
    public var severity: MoveSeverity {
        hadChoice && !autoplayed ? MoveSeverity.classify(lossPoints: decisionLoss) : .none
    }

    /// `severity == .blunder` (≥ 10 pp) — the rule the review badge and the drill use.
    public var isBlunder: Bool { severity == .blunder }

    /// This move's accuracy, 0…100 (Lichess's per-move formula on `decisionLoss`).
    public var accuracy: Double { GameReviewSummary.moveAccuracy(lossPoints: decisionLoss) }
}

/// The result of reviewing a finished game: every human ply that actually moved,
/// re-evaluated, in play order — including forced single-legal-move plies (flagged
/// `hadChoice: false`) so the timeline runs unbroken to the final move (#131).
/// `blunders` filters to the ones worth flagging (forced plies never flag).
public struct GameReviewResult: Sendable {
    public let evaluations: [PlyEvaluation]

    public init(evaluations: [PlyEvaluation]) {
        self.evaluations = evaluations
    }

    /// The evaluated plies rated `.blunder` (#231), in play order (both sides —
    /// filter by `mover` for one player's).
    public var blunders: [PlyEvaluation] { evaluations.filter(\.isBlunder) }

    /// The plies at or above `severity`, in play order.
    public func plies(atLeast severity: MoveSeverity) -> [PlyEvaluation] {
        evaluations.filter { $0.severity >= severity }
    }

    /// `color`'s game summary (#231): accuracy, counts per severity, decision loss,
    /// and — when `luck` is given — the luck totals for `color` and its opponent.
    public func summary(for color: Color, luck: [PlyLuck]? = nil) -> GameReviewSummary {
        GameReviewSummary(color: color, evaluations: evaluations, luck: luck)
    }

    /// The positions a drill of `scope` covers for the reviewing player `color` (#63,
    /// #315): every mistake and blunder (? and ??, `severity >= .mistake`) of those
    /// sides, in play order.
    public func drillPositions(_ scope: DrillScope, for color: Color) -> [PlyEvaluation] {
        let sides = scope.colors(for: color)
        return evaluations.filter { sides.contains($0.mover) && $0.severity >= .mistake }
    }
}

/// Whose mistakes a drill covers (#315), relative to the reviewing player: their own,
/// the opponent's, or both sides' in play order. The opponent's are offered only when
/// the opponent is a person (`GameRecord.drillScopes`).
public enum DrillScope: String, CaseIterable, Codable, Sendable {
    case mine, opponent, both

    /// The sides this scope drills when `color` reviews the game.
    public func colors(for color: Color) -> Set<Color> {
        switch self {
        case .mine: return [color]
        case .opponent: return [color.opponent]
        case .both: return [color, color.opponent]
        }
    }
}

public extension GameRecord {
    /// The drills this game offers `color` (#315), given its analysis so far: `.mine`
    /// when `color` made a ? or ?? move; the opponent's, and both together, only when
    /// the opponent is a person (online, or two players on one device — never the
    /// computer, so a game vs the computer drills your own moves as before). With
    /// mistakes on both sides: `[.mine, .opponent, .both]`; on one side: that side
    /// alone; none: `[]` (nothing to drill).
    func drillScopes(for color: Color, in result: GameReviewResult) -> [DrillScope] {
        let mine = !result.drillPositions(.mine, for: color).isEmpty
        let theirs = aiColor == nil && !result.drillPositions(.opponent, for: color).isEmpty
        switch (mine, theirs) {
        case (true, true): return [.mine, .opponent, .both]
        case (true, false): return [.mine]
        case (false, true): return [.opponent]
        case (false, false): return []
        }
    }
}

/// Post-game blunder analysis. The on-device analogue of the CLI's `review`
/// command (`play/loop.py:_handle_review` → `_collect_blunders`): replay the
/// canonical `GameRecord`, and at each human ply re-rank every legal move with the
/// value network to see how far the played move fell short of the best.
public enum GameReview {
    /// Replay `record` and evaluate each human ply.
    ///
    /// Mirrors `_collect_blunders`: a ply is evaluated when it's the human's move and
    /// was not a forced pass. Forced single-legal-move plies are evaluated too (and
    /// marked `hadChoice: false`) so the review reaches the final move — they just
    /// carry a zero gap (#131). Every legal move is ranked at `depth` via
    /// `Agent.evaluateMovesNply` — the same parity-validated multi-ply scoring the
    /// live AI uses, with no wall-clock deadline since analysis is offline. The
    /// board is advanced by replaying the recorded half-moves in place, exactly as
    /// `GameSession.replay` does, so reconstruction is independent of the model.
    ///
    /// `depth` defaults to **2-ply** — fast enough to surface blunders without a long
    /// wait, and the same depth on-device play uses by default (`SearchConfig.maxDepth`).
    ///
    /// - Parameter onEvaluation: called on each evaluated human ply, in play order, as
    ///   soon as it is scored — lets a caller stream results (e.g. show the first
    ///   blunder while the rest are still being analyzed).
    /// - Parameter progress: called as each human ply finishes, with the number
    ///   evaluated so far and the total number that will be evaluated.
    public static func analyze(
        record: GameRecord,
        agent: Agent,
        humanColor: Color,
        depth: Int = 2,
        config: GameConfig? = nil,
        searchConfig: SearchConfig = .standard,
        onEvaluation: (@Sendable (PlyEvaluation) -> Void)? = nil,
        progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil
    ) -> GameReviewResult {
        let config = (config ?? GameConfig(variantID: record.variantID)).applying(record.handicap)
        let variant = config.variant
        let board = GameBoard(config: config)
        record.setUpInitialPosition(on: board)   // + any handicap head start (#148)
        let upper = board.boardSize + 1
        let dice = Dice(numberOfSides: config.dieSides)

        // Total human plies that will be evaluated (drives the progress callback).
        let total = humanPlyCount(record: record, humanColor: humanColor)

        var evaluations: [PlyEvaluation] = []
        var done = 0
        var mover = record.startingPlayer

        for (index, ply) in record.plies.enumerated() {
            if mover == humanColor && !ply.halfMoves.isEmpty {
                dice.set(ply.die1, ply.die2)
                let legal = variant.legalMoves(on: board, color: mover, dice: dice)

                // Evaluate every ply that actually moved, including forced
                // single-legal-move plies (`legal.count == 1`). Those are common in
                // the bear-off endgame; dropping them made the review timeline stop
                // short of the real game end (#131). A forced ply scores its one move
                // (best == played, zero gap) and is flagged `hadChoice: false` so the
                // UI marks it a no-decision rather than implying a good choice.
                if !legal.isEmpty,
                   let scores = try? agent.evaluateMovesNply(
                       board, legal, color: mover, depth: depth,
                       beamThreshold: searchConfig.beamThreshold,
                       relativeCutoff: searchConfig.relativeCutoff,
                       maxBranch: searchConfig.maxBranch,
                       deadline: nil
                   ),
                   let bestIdx = argmax(scores),
                   let playedIdx = matchRecorded(ply.halfMoves, legal, on: board, mover: mover) {
                    let evaluation = PlyEvaluation(
                        plyNumber: index + 1,
                        die1: ply.die1,
                        die2: ply.die2,
                        boardStacks: board.captureStacks(),
                        mover: mover,
                        playedMove: ply.halfMoves,
                        playedScore: scores[playedIdx],
                        bestMove: pairs(of: legal[bestIdx]),
                        bestScore: scores[bestIdx],
                        hadChoice: legal.count > 1,
                        pointScale: variant.maxPoints, autoplayed: ply.isAutoplayed
                    )
                    evaluations.append(evaluation)
                    onEvaluation?(evaluation)
                }
                done += 1
                progress?(done, total)
            }

            // Advance the board by replaying the recorded half-moves in place
            // (identical to `GameSession.replay`).
            for pair in ply.halfMoves where pair.count == 2 {
                let from = pair[0], to = pair[1]
                guard (0...upper).contains(from), (0...upper).contains(to) else { continue }
                variant.applyHalfMove(
                    HalfMove(from: board.points[from], to: board.points[to], color: mover),
                    on: board)
            }

            if variant.isOver(on: board) { break }
            mover = mover.opponent
        }

        return GameReviewResult(evaluations: evaluations)
    }

    // ── Progressive analysis (#103) ──────────────────────────────────────────────

    /// One human ply, captured during a single replay so the deepening passes can
    /// re-score it without replaying the whole game again. The board is rebuilt from
    /// `boardStacks` on demand (as `Agent.scoreCandidate` does), so no live `Move` or
    /// `Point` reference is held across passes.
    private struct PlyContext {
        let plyNumber: Int
        let die1: Int
        let die2: Int
        let boardStacks: [[Color]]
        let mover: Color
        let playedPairs: [[Int]]
        var autoplayed = false
    }

    /// Progressive, deepening analysis (#103). Scores every human ply at **1-ply
    /// first** — so the caller can show the full win-probability graph and a playable
    /// drill immediately — then re-scores in the background at **2-ply**, skipping
    /// plies already clearly lost causes, and finally at **3-ply** for the ones still
    /// too close to call. Each (re)scored ply is streamed via `onEvaluation` with its
    /// current `depth`; the consumer keys by `plyNumber` and replaces shallower
    /// results. `onPassComplete(pass, depth)` fires when a whole pass finishes (pass 0
    /// = the 1-ply base, after which the graph/drill are complete).
    ///
    /// Returns the final, deepest result. Mirrors `analyze`'s per-ply selection and
    /// board reconstruction exactly — only the depth schedule differs.
    /// - Parameter includeOpponent: also evaluate the opponent's (AI's) plies, so the
    ///   review can step through and annotate them too (#132). Opponent plies deepen to
    ///   2-ply like the human's (a 1-ply best move is too noisy — it often disagrees
    ///   with what the strong AI actually played), but not to 3-ply: we don't flag or
    ///   drill the opponent, so the borderline-verdict refinement is the human's alone.
    ///   Each evaluation carries its `mover`, so the consumer keeps blunder flagging /
    ///   the drill to the human's own plies.
    /// - Parameter seed: pre-computed analysis to start from (#146). Each seeded ply is
    ///   placed into the working set at its stored `depth`, and a pass **skips** any ply
    ///   already at or beyond that pass's depth. So a full depth-2 seed (the in-play
    ///   analysis written during the game) makes passes 0 and 1 no-ops and leaves only
    ///   the human's borderline plies to refine at 3-ply — the review opens instantly
    ///   with no visible 2-ply pass. An empty seed reproduces the original behaviour
    ///   exactly, so pre-#146 logs and analysis-off games still review as before.
    /// - Note: Stops early when the calling task is cancelled (a review closed mid-way),
    ///   returning the plies scored so far plus the seed (no further `onPassComplete`).
    public static func analyzeProgressive(
        record: GameRecord,
        agent: Agent,
        humanColor: Color,
        depths: [Int] = [1, 2, 3],
        includeOpponent: Bool = false,
        config: GameConfig? = nil,
        searchConfig: SearchConfig = .standard,
        seed: [AnalysisEntry] = [],
        onEvaluation: (@Sendable (PlyEvaluation) -> Void)? = nil,
        onPassComplete: (@Sendable (_ pass: Int, _ depth: Int) -> Void)? = nil,
        progress: (@Sendable (_ done: Int, _ total: Int, _ pass: Int) -> Void)? = nil
    ) -> GameReviewResult {
        let config = (config ?? GameConfig(variantID: record.variantID)).applying(record.handicap)
        let contexts = replayContexts(record: record, humanColor: humanColor,
                                      config: config, includeOpponent: includeOpponent)
        guard !depths.isEmpty else { return GameReviewResult(evaluations: []) }

        // Current best evaluation per ply, keyed by plyNumber, preserving play order.
        var current: [Int: PlyEvaluation] = [:]
        let order = contexts.map(\.plyNumber)

        // Seed the working set from any pre-computed analysis (#146). Rebuild each entry
        // against its replayed context (the same per-entry construction `cachedResult`
        // uses) so its `boardStacks`/`hadChoice` are exactly what a fresh pass would
        // produce; entries with no matching context (a malformed log) are ignored.
        // A seed entry is trusted only when its recorded `playedMove` still matches the
        // ply now at that number — guarding against a stale entry left by a step-back in
        // an older log (a move from an undone line). A mismatch is simply not seeded, so
        // the deepening passes re-score that ply from scratch.
        let ctxByPly = Dictionary(contexts.map { ($0.plyNumber, $0) },
                                  uniquingKeysWith: { a, _ in a })
        for entry in seed {
            guard let ctx = ctxByPly[entry.plyNumber], entry.playedMove == ctx.playedPairs else { continue }
            current[entry.plyNumber] = PlyEvaluation(
                plyNumber: entry.plyNumber, die1: ctx.die1, die2: ctx.die2,
                boardStacks: ctx.boardStacks, mover: ctx.mover,
                playedMove: entry.playedMove, playedScore: Float(entry.playedScore),
                bestMove: entry.bestMove, bestScore: Float(entry.bestScore),
                hadChoice: legalMoveCount(ctx, config: config) > 1, depth: entry.depth,
                pointScale: config.variant.maxPoints, autoplayed: ctx.autoplayed)
        }

        passes: for (pass, depth) in depths.enumerated() {
            var done = 0
            for ctx in contexts {
                // A closed review stops here, keeping what it has (seed included), instead
                // of running its deeper passes on in the background.
                if Task.isCancelled { break passes }
                // 1-ply base scores every ply. 2-ply refines *every* real-choice ply,
                // both sides — even clear blunders, because the displayed best move
                // must be accurate, and ranking the candidates is what finds it (#103).
                // 3-ply is reserved for the human's still-borderline plies; opponent
                // plies stop at 2-ply (we don't flag or drill them).
                let opponentBeyond2ply = ctx.mover != humanColor && pass >= 2
                // Skip a ply already scored at or beyond this depth (a seeded entry, or
                // an earlier pass) so seeded work is never redone (#146).
                let alreadyDeep = (current[ctx.plyNumber]?.depth ?? 0) >= depth
                let deepen = !alreadyDeep && (pass == 0
                    || (!opponentBeyond2ply && shouldRefine(current[ctx.plyNumber], pass: pass)))
                if deepen,
                   let eval = evaluate(ctx, agent: agent, depth: depth,
                                       config: config, searchConfig: searchConfig) {
                    current[ctx.plyNumber] = eval
                    onEvaluation?(eval)
                }
                done += 1
                progress?(done, contexts.count, pass)
            }
            onPassComplete?(pass, depth)
        }

        let evaluations = order.compactMap { current[$0] }
        return GameReviewResult(evaluations: evaluations)
    }

    /// Replay the record once, capturing each scored ply's pre-move position. By
    /// default only the human's non-pass plies; with `includeOpponent`, the AI's too.
    private static func replayContexts(record: GameRecord, humanColor: Color,
                                       config: GameConfig,
                                       includeOpponent: Bool = false) -> [PlyContext] {
        let variant = config.variant
        let board = GameBoard(config: config)
        record.setUpInitialPosition(on: board)   // + any handicap head start (#148)
        let upper = board.boardSize + 1
        var contexts: [PlyContext] = []
        var mover = record.startingPlayer

        for (index, ply) in record.plies.enumerated() {
            if !ply.halfMoves.isEmpty, includeOpponent || mover == humanColor {
                contexts.append(PlyContext(
                    plyNumber: index + 1, die1: ply.die1, die2: ply.die2,
                    boardStacks: board.captureStacks(), mover: mover,
                    playedPairs: ply.halfMoves, autoplayed: ply.isAutoplayed))
            }
            for pair in ply.halfMoves where pair.count == 2 {
                let from = pair[0], to = pair[1]
                guard (0...upper).contains(from), (0...upper).contains(to) else { continue }
                variant.applyHalfMove(
                    HalfMove(from: board.points[from], to: board.points[to], color: mover),
                    on: board)
            }
            if variant.isOver(on: board) { break }
            mover = mover.opponent
        }
        return contexts
    }

    /// Score one captured ply at `depth` against a board rebuilt from its stacks.
    /// Returns `nil` only if the recorded move can't be matched to a legal move
    /// (mirrors `analyze`'s guards), so the ply is simply left at its prior depth.
    private static func evaluate(_ ctx: PlyContext, agent: Agent, depth: Int,
                                 config: GameConfig, searchConfig: SearchConfig) -> PlyEvaluation? {
        let board = GameBoard(config: config)
        for (i, pieces) in ctx.boardStacks.enumerated() where i < board.points.count {
            board.setPoint(i, pieces: pieces)
        }
        let dice = Dice(numberOfSides: config.dieSides)
        dice.set(ctx.die1, ctx.die2)
        let legal = config.variant.legalMoves(on: board, color: ctx.mover, dice: dice)
        guard !legal.isEmpty,
              let scores = try? agent.evaluateMovesNply(
                  board, legal, color: ctx.mover, depth: depth,
                  beamThreshold: searchConfig.beamThreshold,
                  relativeCutoff: searchConfig.relativeCutoff,
                  maxBranch: searchConfig.maxBranch, deadline: nil),
              let bestIdx = argmax(scores),
              let playedIdx = matchRecorded(ctx.playedPairs, legal, on: board, mover: ctx.mover) else { return nil }
        return PlyEvaluation(
            plyNumber: ctx.plyNumber, die1: ctx.die1, die2: ctx.die2,
            boardStacks: ctx.boardStacks, mover: ctx.mover,
            playedMove: ctx.playedPairs, playedScore: scores[playedIdx],
            bestMove: pairs(of: legal[bestIdx]), bestScore: scores[bestIdx],
            hadChoice: legal.count > 1, depth: depth, pointScale: config.variant.maxPoints,
            autoplayed: ctx.autoplayed)
    }

    // Deepening cutoffs (#103). Pass 1 (→2-ply) re-scores *every* real-choice ply, so
    // the best move is accurate everywhere (clear blunders included). Pass 2 (→3-ply)
    // re-scores only the ones still too close to call — a played-vs-best gap in a band
    // around the 10% blunder threshold, where the extra depth can flip the verdict.
    private static let closeBandLowRelative = 0.05
    private static let closeBandHighRelative = 0.15
    private static let closeBandAbsolute = 0.005

    /// Whether a ply currently at `current` warrants re-scoring deeper on `pass`.
    /// `internal` (not `private`) so the cutoff rules can be unit-tested without the
    /// minutes-long model inference a full deepening pass costs.
    static func shouldRefine(_ current: PlyEvaluation?, pass: Int) -> Bool {
        guard let e = current, e.hadChoice else { return false }   // forced ⇒ never deepen
        switch pass {
        case 1:   // → 2-ply: re-rank every real-choice ply for an accurate best move
            return true
        case 2:   // → 3-ply: only the borderline calls
            return e.absoluteGap >= closeBandAbsolute
                && e.relativeGap >= closeBandLowRelative
                && e.relativeGap <= closeBandHighRelative
        default:
            return true
        }
    }

    // ── Cached analysis (#104) ───────────────────────────────────────────────────

    /// Rebuild a `GameReviewResult` from a game's **saved** analysis, without the
    /// model (#104). The persisted `AnalysisEntry`s carry the scores but not the bulky
    /// pre-move `boardStacks`, so this replays `record` once to recover each scored
    /// ply's position/dice/mover (exactly as `replayContexts` does) and merges them
    /// with the stored scores. The result is interchangeable with a freshly computed
    /// one — the review pager and the drill (which both need `boardStacks`) consume it
    /// unchanged — so a second review/drill of the same game skips re-analysis.
    ///
    /// Entries whose ply can't be located in the replay (a malformed/cleared log) are
    /// dropped, mirroring the per-ply guards in `analyze`. `hadChoice` is recomputed
    /// exactly from the legal moves at the replayed position (model-free),
    /// so it matches the live analysis — a ply where you played the best is still a
    /// real choice, not mislabeled "forced".
    public static func cachedResult(record: GameRecord,
                                    analysis: [AnalysisEntry],
                                    config: GameConfig? = nil) -> GameReviewResult {
        let config = (config ?? GameConfig(variantID: record.variantID)).applying(record.handicap)
        // Replaying with `includeOpponent` captures both sides, so an analysis that
        // annotated the opponent's plies (#132) rebuilds in full too.
        let contexts = replayContexts(record: record, humanColor: record.aiColor?.opponent ?? .white,
                                      config: config, includeOpponent: true)
        let byPly = Dictionary(contexts.map { ($0.plyNumber, $0) }, uniquingKeysWith: { a, _ in a })

        // Trust an entry only when its recorded `playedMove` still matches the ply now at
        // that number: a stale entry from a step-back in an older log (a move from an
        // undone line) is dropped rather than drawn onto the re-played position.
        let evaluations: [PlyEvaluation] = analysis.compactMap { entry in
            guard let ctx = byPly[entry.plyNumber], entry.playedMove == ctx.playedPairs else { return nil }
            return PlyEvaluation(
                plyNumber: entry.plyNumber, die1: ctx.die1, die2: ctx.die2,
                boardStacks: ctx.boardStacks, mover: ctx.mover,
                playedMove: entry.playedMove, playedScore: Float(entry.playedScore),
                bestMove: entry.bestMove, bestScore: Float(entry.bestScore),
                hadChoice: legalMoveCount(ctx, config: config) > 1, depth: entry.depth,
                pointScale: config.variant.maxPoints, autoplayed: ctx.autoplayed)
        }
        return GameReviewResult(evaluations: evaluations.sorted { $0.plyNumber < $1.plyNumber })
    }

    /// Number of legal moves at a replayed ply's position — the exact `hadChoice`
    /// signal, rebuilt from the move history with no model (move generation only).
    private static func legalMoveCount(_ ctx: PlyContext, config: GameConfig) -> Int {
        let board = GameBoard(config: config)
        for (i, pieces) in ctx.boardStacks.enumerated() where i < board.points.count {
            board.setPoint(i, pieces: pieces)
        }
        let dice = Dice(numberOfSides: config.dieSides)
        dice.set(ctx.die1, ctx.die2)
        return config.variant.legalMoves(on: board, color: ctx.mover, dice: dice).count
    }

    // ── Helpers ────────────────────────────────────────────────────────────────

    /// Number of human plies that `analyze` will evaluate: the human's own,
    /// non-pass plies — forced single-legal-move plies included, since those are now
    /// evaluated too (#131). A cheap, replay-free pass that matches the emitted count.
    private static func humanPlyCount(record: GameRecord, humanColor: Color) -> Int {
        var mover = record.startingPlayer
        var count = 0
        for ply in record.plies {
            if mover == humanColor && !ply.halfMoves.isEmpty { count += 1 }
            mover = mover.opponent
        }
        return count
    }

    /// Index of the maximum score (ties → lowest index), or nil when empty.
    /// `internal` (not `private`) so the background analysis (#243) picks the
    /// best move with the exact same tie-breaking the review uses.
    static func argmax(_ scores: [Float]) -> Int? {
        guard !scores.isEmpty else { return nil }
        var best = 0
        for i in 1..<scores.count where scores[i] > scores[best] { best = i }
        return best
    }

    /// The `[from, to]` half-move pairs of a move, in stored order.
    private static func pairs(of move: Move) -> [[Int]] {
        move.halfMoves.map { [$0.from.position, $0.to.position] }
    }

    /// Index of the legal move with the same **net board effect** as `recorded`. The
    /// move generator collapses a single checker's two-die move into one merged hop
    /// (e.g. `13→4`), while the UI records the two stepped hops the player tapped
    /// (`13→7→4`); comparing raw `(from,to)` pairs misses that, silently dropping the
    /// ply (the "missing moves" bug — #132 made it visible). Matching by net delta
    /// (which points lose/gain a checker) is robust to *how* the move was split, and
    /// since the afterstate — and thus the score — depends only on that delta, it's
    /// the correct key.
    ///
    /// `internal` (not `private`) so the background analysis (#243) keys the
    /// played move to its score with the exact same net-delta matching.
    static func matchRecorded(_ recorded: [[Int]], _ moves: [Move]) -> Int? {
        let target = netDelta(recorded)
        for (i, move) in moves.enumerated() where netDelta(pairs(of: move)) == target {
            return i
        }
        return nil
    }

    /// `matchRecorded` made exact when the net delta is ambiguous: in Portes two legal
    /// moves can share a delta yet differ in the result (`10→14→15` hits a blot on 14,
    /// `10→11→15` does not). With a single delta match (always, in Plakoto) this is
    /// the plain delta match; with several, the one whose resulting position equals
    /// the recorded move's wins (first on ties). `board` is left untouched.
    static func matchRecorded(_ recorded: [[Int]], _ moves: [Move], on board: GameBoard, mover: Color) -> Int? {
        let target = netDelta(recorded)
        let hits = moves.indices.filter { netDelta(pairs(of: moves[$0])) == target }
        guard hits.count > 1 else { return hits.first }
        let variant = board.variant
        let before = board.captureSnapshot()
        defer { board.restore(before) }
        let played = Move(recorded.compactMap { p -> HalfMove? in
            guard p.count == 2 else { return nil }
            return HalfMove(from: board.points[p[0]], to: board.points[p[1]], color: mover)
        })
        variant.apply(played, on: board)
        let want = board.captureStacks()
        variant.undo(played, on: board)
        for i in hits {
            variant.apply(moves[i], on: board)
            let got = board.captureStacks()
            variant.undo(moves[i], on: board)
            if got == want { return i }
        }
        return hits.first
    }

    /// How many of `moves` share `recorded`'s net delta (> 1 only when ambiguous).
    static func deltaMatchCount(_ recorded: [[Int]], _ moves: [Move]) -> Int {
        let target = netDelta(recorded)
        return moves.reduce(0) { $0 + (netDelta(pairs(of: $1)) == target ? 1 : 0) }
    }

    /// Net change a move makes to the board: `point → checker delta` (each `from`
    /// loses one, each `to` gains one), with intermediate hop points cancelling to
    /// zero and dropping out. `13→4` and `13→7→4` both yield `{13: -1, 4: +1}`.
    private static func netDelta(_ pairs: [[Int]]) -> [Int: Int] {
        var delta: [Int: Int] = [:]
        for p in pairs where p.count == 2 {
            delta[p[0], default: 0] -= 1
            delta[p[1], default: 0] += 1
        }
        return delta.filter { $0.value != 0 }
    }
}

public extension Agent {
    /// Win probability for `mover` of a single candidate move at `position`
    /// (`boardStacks`), scored at `depth` — the public entry the post-game drill
    /// (#63) uses to grade an attempt. Builds an **isolated** board from the stacks
    /// and reconstructs the move against it (the attempt's own `Move` references the
    /// live drill board, which the main actor keeps reading), so it is safe to call
    /// off the main actor. The score is identical to that move's entry in a full
    /// `evaluateMovesNply` ranking — i.e. directly comparable to a `PlyEvaluation`'s
    /// `bestScore`.
    /// Whether moves `a` and `b` (`[from, to]` pairs) leave the same board from
    /// `boardStacks`. The drill uses it to grade an attempt that reaches the best move's
    /// (or the game move's) position with that move's known score, so the same move
    /// never shows two values when the review scored it at a different depth.
    func sameOutcome(boardStacks: [[Color]], _ a: [[Int]], _ b: [[Int]],
                     mover: Color, config: GameConfig? = nil) -> Bool {
        let config = config ?? GameConfig(variant: variant)
        let board = GameBoard(config: config)
        for (i, pieces) in boardStacks.enumerated() where i < board.points.count {
            board.setPoint(i, pieces: pieces)
        }
        func outcome(_ pairs: [[Int]]) -> [[Color]] {
            let move = Move(pairs.compactMap { p -> HalfMove? in
                guard p.count == 2 else { return nil }
                return HalfMove(from: board.points[p[0]], to: board.points[p[1]], color: mover)
            })
            let snapshot = board.captureSnapshot()
            config.variant.apply(move, on: board)
            let stacks = board.captureStacks()
            board.restore(snapshot)
            return stacks
        }
        return outcome(a) == outcome(b)
    }

    func scoreCandidate(boardStacks: [[Color]],
                        move pairs: [[Int]],
                        mover: Color,
                        depth: Int = 2,
                        config: GameConfig? = nil,
                        searchConfig: SearchConfig = .standard) throws -> Float {
        let board = GameBoard(config: config ?? GameConfig(variant: variant))
        for (i, pieces) in boardStacks.enumerated() where i < board.points.count {
            board.setPoint(i, pieces: pieces)
        }
        let halves = pairs.compactMap { pair -> HalfMove? in
            guard pair.count == 2 else { return nil }
            return HalfMove(from: board.points[pair[0]], to: board.points[pair[1]], color: mover)
        }
        return try evaluateMovesNply(
            board, [Move(halves)], color: mover, depth: depth,
            beamThreshold: searchConfig.beamThreshold,
            relativeCutoff: searchConfig.relativeCutoff,
            maxBranch: searchConfig.maxBranch,
            deadline: nil
        )[0]
    }
}
