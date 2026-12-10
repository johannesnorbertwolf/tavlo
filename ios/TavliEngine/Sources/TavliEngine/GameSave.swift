import Foundation

/// One finished turn: the dice rolled and the half-moves applied, as `[from, to]`
/// board-index pairs. An empty `halfMoves` is a forced pass. Replaying these pairs
/// in order from the initial position reproduces the exact board — no board state
/// is stored (the same replay-based approach as the Python CLI saves).
/// The canonical in-memory record of a game: who moved first, which side (if any)
/// the AI plays, the ordered plies, and the outcome once decided. This is the single
/// source of truth a live `GameSession` holds and every history-consuming feature
/// reads. Reconstruction is always by replaying `plies` from the initial position —
/// no board state is stored (see `GameSession.resume`).
public struct GameRecord: Equatable, Sendable {
    /// Stable identity for the game, generated once when the game starts. Lets the
    /// automatic game log (#104) name a per-game file and lets post-game analysis
    /// find and patch the matching entry. Two `GameRecord`s differing only by id are
    /// still considered different games.
    public var gameId: UUID
    public var startingPlayer: Color
    public var aiColor: Color?
    public var plies: [PlyRecord]
    /// The winner once the game is over, else `nil` while it is in progress **or
    /// drawn** (`isDraw`).
    public var outcome: Color?
    /// The game ended in a draw (standard Plakoto: both mothers pinned).
    public var isDraw: Bool
    /// Points the result was worth (1 single / 2 double), recorded only for variants
    /// with `maxPoints > 1`; `nil` for Plakoto and while the game is running.
    public var points: Int?
    /// `GameVariant.id` of the rules the game was played under (#136). Replays and
    /// reviews resolve the variant from it via `GameConfig(variantID:)`.
    public var variantID: String
    /// The tier-1 handicap the game is played under (#148), or `nil` for a normal game
    /// (the overwhelmingly common case — nothing else changes then).
    public var handicap: HandicapSetup?
    /// The computer's `AILevel` (1…4) for a vs-computer game (#231), recorded when the
    /// game starts (lowered if the level is turned down mid-game); `nil` for two-player
    /// and online games, and for games logged before #231. See `opponentCanErr(of:)`.
    public var aiLevel: Int?

    public init(startingPlayer: Color,
                aiColor: Color? = nil,
                plies: [PlyRecord] = [],
                outcome: Color? = nil,
                gameId: UUID = UUID(),
                variantID: String = GameVariants.defaultID,
                isDraw: Bool = false,
                points: Int? = nil,
                handicap: HandicapSetup? = nil,
                aiLevel: Int? = nil) {
        self.handicap = handicap
        self.aiLevel = aiLevel
        self.gameId = gameId
        self.isDraw = isDraw
        self.points = points
        self.variantID = variantID
        self.startingPlayer = startingPlayer
        self.aiColor = aiColor
        self.plies = plies
        self.outcome = outcome
    }

    /// Whether the opponent of `color` can make mistakes worth flagging in a review
    /// (#231): a human opponent (no computer side, or `color` is the computer) can; a
    /// computer opponent can below full strength (`aiLevel < 4`); a full-strength or
    /// unknown-level computer (pre-#231 logs) is treated as playing the analysis's
    /// own best moves, so it can't.
    public func opponentCanErr(of color: Color) -> Bool {
        guard let aiColor, aiColor == color.opponent else { return true }
        return AILevel.canErr(level: aiLevel)
    }
}
public struct PlyRecord: Codable, Equatable, Sendable {
    public let die1: Int
    public let die2: Int
    public let halfMoves: [[Int]]
    /// Online (#272): the shared weighted dice this roll was drawn with, as a signed level
    /// relative to White (+n favours White, −n Black; see `OnlineDiceHandicap`). Stamped by
    /// the roller's session (`GameSession.recordsDiceWeighting`), so both devices and the
    /// match log agree which bend every roll used. Absent = fair dice (and always absent
    /// offline), so every other save and payload encodes exactly as before; older
    /// readers ignore it.
    public let weighted: Int?
    /// "Finish for me" (#350): the computer played this ply for the human side. The review
    /// labels it, never grades it as the player's move, and it feeds no drill, accuracy or
    /// mistake count. Absent (nil) for every normally played ply, so other saves encode as before.
    public let autoplayed: Bool?

    public init(die1: Int, die2: Int, halfMoves: [[Int]], weighted: Int? = nil, autoplayed: Bool = false) {
        self.die1 = die1
        self.die2 = die2
        self.halfMoves = halfMoves
        self.weighted = weighted == 0 ? nil : weighted
        self.autoplayed = autoplayed ? true : nil
    }

    public var isAutoplayed: Bool { autoplayed == true }
}

/// The dice of the turn in progress (#171): rolled for the side on move but not yet
/// played into a committed ply. Persisted in `GameSave.pendingRoll` so a crash or
/// relaunch mid-turn resumes with the **same** roll instead of re-rolling. A double
/// is still two equal values. Only valid when both values are standard die faces.
public struct PendingRoll: Codable, Equatable, Sendable {
    public let die1: Int
    public let die2: Int

    public init(die1: Int, die2: Int) {
        self.die1 = die1
        self.die2 = die2
    }

    /// Both values are faces of a six-sided die (1…6). An invalid stored roll is
    /// ignored on load rather than failing it.
    public var isValid: Bool { (1...6).contains(die1) && (1...6).contains(die2) }
}

/// One re-evaluated ply, persisted alongside a game so post-game analysis (review /
/// drill) never has to recompute (#104). The on-disk analogue of `PlyEvaluation`,
/// trimmed to the durable fields — the large pre-move `boardStacks` are intentionally
/// excluded (they reconstruct from the move replay). Scores are stored as `Double`
/// (JSON has no `Float`); `depth` is the deepest look-ahead reached for this ply
/// (#103's progressive 1→2→3-ply). The field names match the Python `analysis`
/// schema exactly so the two platforms stay interchangeable.
public struct AnalysisEntry: Codable, Equatable, Sendable {
    /// 1-based index of this ply within the game's plies.
    public let plyNumber: Int
    /// The move actually played, as `[from, to]` half-move pairs.
    public let playedMove: [[Int]]
    /// Win probability for the mover of the played move.
    public let playedScore: Double
    /// The AI's best legal move at this position, as `[from, to]` pairs.
    public let bestMove: [[Int]]
    /// Win probability for the mover of the best move.
    public let bestScore: Double
    /// Deepest look-ahead depth this evaluation reached (1/2/3 under progressive
    /// analysis, #103).
    public let depth: Int
    /// The ply's dice luck for its mover (#231, `PlyLuck.luck`: `v(rolled) − E[v]` at
    /// 1-ply, raw value units), or `nil` until the luck pass has run. Optional and
    /// omitted when `nil`, so files without it are unchanged and older readers ignore
    /// it (no schema bump). An entry with an **empty `playedMove`** is a pass ply that
    /// carries only luck (`GameReview.cachedResult` never matches it to a move).
    public let luck: Double?
    /// Why `bestMove` beats `playedMove` (the on-device move explainer, house Plakoto
    /// only), or `nil` until explained / when the ply is not a mistake. Optional and
    /// omitted when `nil` (no schema bump; the Python reader ignores it). Valid only
    /// while its `bestMove` equals this entry's (`explanationIfCurrent`).
    public let explanation: ExplanationPacket?

    public init(plyNumber: Int, playedMove: [[Int]], playedScore: Double,
                bestMove: [[Int]], bestScore: Double, depth: Int, luck: Double? = nil,
                explanation: ExplanationPacket? = nil) {
        self.plyNumber = plyNumber
        self.playedMove = playedMove
        self.playedScore = playedScore
        self.bestMove = bestMove
        self.bestScore = bestScore
        self.depth = depth
        self.luck = luck
        self.explanation = explanation
    }

    /// This entry with `luck` replaced.
    public func withLuck(_ luck: Double?) -> AnalysisEntry {
        AnalysisEntry(plyNumber: plyNumber, playedMove: playedMove, playedScore: playedScore,
                      bestMove: bestMove, bestScore: bestScore, depth: depth, luck: luck,
                      explanation: explanation)
    }

    /// This entry with `explanation` replaced.
    public func withExplanation(_ explanation: ExplanationPacket?) -> AnalysisEntry {
        AnalysisEntry(plyNumber: plyNumber, playedMove: playedMove, playedScore: playedScore,
                      bestMove: bestMove, bestScore: bestScore, depth: depth, luck: luck,
                      explanation: explanation)
    }

    /// The explanation if it still describes this entry's played and best move.
    public var explanationIfCurrent: ExplanationPacket? {
        guard let e = explanation, e.playedMove == playedMove, e.bestMove == bestMove else { return nil }
        return e
    }

    /// A pass ply's luck-only entry (empty moves, #231).
    public var isPass: Bool { playedMove.isEmpty }
}

/// A serialized game. Stores only the move history (not the board), so it loads
/// correctly even after a different value model is bundled — the network only ever
/// chose the *recorded* moves; replaying them is model-agnostic.
///
/// **Schema versions (#104).** `schemaVersion: 1` is the original resume save
/// (no `analysis`). `schemaVersion: 2` additionally carries an optional `analysis`
/// array of per-ply evaluations; a v2 file *without* analysis is byte-compatible
/// with a v1 reader (the extra `gameId`/`outcome`/`analysis` keys are simply
/// ignored), and a file gains the version-2 marker only when an `analysis` block is
/// actually written. Decoding tolerates both versions: a v1 file reads as a game
/// with empty analysis; the unknown-version skip in `SaveStore` only triggers above
/// `currentSchemaVersion`.
public struct GameSave: Codable, Equatable {
    /// The newest schema this build writes. v1 files still decode (analysis empty).
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    /// Stable per-game identity (#104). Optional for back-compat: pre-#104 saves have
    /// no id, so resume/list still work; only the game log relies on it.
    public var gameId: UUID?
    /// Human-facing title (manual name, or a timestamp for auto/quick saves).
    public var name: String
    public var savedAt: Date
    /// The side that moved first, raw `Color` value ("W"/"B").
    public var startingPlayer: String
    /// The side the AI played, raw `Color` value, or `nil` for human-vs-human.
    public var aiColor: String?
    /// The winner's raw `Color` value once the game is over, else `nil`. Persisted
    /// for the game log (#104) — resume saves left this `nil` (only in-progress games
    /// were saved), and a v1 file without it reads back as `nil`.
    /// `"draw"` for a drawn game (standard Plakoto) — not a `Color` raw value, so an
    /// older reader sees "no winner".
    public var outcome: String?
    /// Points the result was worth, written only for variants with 2-point wins
    /// (absent for Plakoto, so its files are unchanged; older readers ignore it).
    public var points: Int?
    public var history: [PlyRecord]
    /// `GameVariant.id` of the game's rules (#136). Absent in pre-variant files, which
    /// decode as `"plakoto"`; always written (older readers ignore the extra key).
    public var variant: String
    /// Per-ply post-game analysis (#104), or `nil` when none has been computed. When
    /// present the file is written at `schemaVersion: 2`; when `nil` it is omitted and
    /// the file stays v1-reader-compatible.
    public var analysis: [AnalysisEntry]?
    /// The Full Tavli session (#144) this game is a leg of, or `nil` for a standalone
    /// game. Written only when present (older readers ignore the key; older files decode
    /// as `nil`), so it never changes the schema version.
    public var fullTavli: FullTavliSession?
    /// The roll of the turn in progress (#171), or `nil` when no roll is pending (the
    /// mover is awaiting a roll, or the game is over). The mover is implied by the
    /// history (turns alternate from `startingPlayer`). Written only when present —
    /// like `fullTavli` it never changes the schema version, so a save without a
    /// pending roll is byte-identical to the pre-#171 format and an older reader just
    /// ignores the key (and asks for a roll). An invalid or malformed stored value
    /// decodes as `nil`.
    public var pendingRoll: PendingRoll?
    /// The tier-1 handicap and its tokens left (#148), or `nil` for a normal game.
    /// Written only when present — like `fullTavli`/`pendingRoll` it never changes the
    /// schema version: a save without a handicap is byte-identical to before, and an
    /// older reader ignores the key (the game then loads unhandicapped). A malformed
    /// value decodes as `nil`.
    public var handicap: HandicapGameState?
    /// The computer's level for a vs-computer game (#231, `GameRecord.aiLevel`), or
    /// `nil` (two-player / online / pre-#231). Written only when present — no schema
    /// bump; older readers ignore it, older files decode as `nil`. An out-of-range value
    /// is clamped to 1…4. Stored under `aiLevel4`; a legacy 8-level `aiLevel` key is
    /// mapped on read (`AILevel.fromEightLevel`).
    public var aiLevel: Int?
    /// The game history's info for a finished game (who it was against, its series,
    /// whether its analysis is complete — `GameHistoryInfo`), or `nil` (resume saves,
    /// and history entries logged before it, which `resolvedLogInfo` derives). Written
    /// only when present — no schema bump; older readers ignore it. Unreadable = `nil`.
    public var logInfo: GameHistoryInfo?

    public init(schemaVersion: Int = GameSave.currentSchemaVersion,
                gameId: UUID? = nil,
                name: String,
                savedAt: Date,
                startingPlayer: String,
                aiColor: String?,
                outcome: String? = nil,
                history: [PlyRecord],
                analysis: [AnalysisEntry]? = nil,
                variant: String = GameVariants.defaultID,
                points: Int? = nil,
                fullTavli: FullTavliSession? = nil,
                pendingRoll: PendingRoll? = nil,
                handicap: HandicapGameState? = nil,
                aiLevel: Int? = nil) {
        self.schemaVersion = schemaVersion
        self.aiLevel = aiLevel
        self.handicap = handicap
        self.pendingRoll = pendingRoll
        self.fullTavli = fullTavli
        self.points = points
        self.gameId = gameId
        self.name = name
        self.savedAt = savedAt
        self.startingPlayer = startingPlayer
        self.aiColor = aiColor
        self.outcome = outcome
        self.history = history
        self.analysis = analysis
        self.variant = variant
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, gameId, name, savedAt, startingPlayer, aiColor, outcome, history, analysis, variant
        case points, fullTavli, pendingRoll, handicap, aiLevel4, logInfo
        case legacyAiLevel = "aiLevel"
    }

    /// The `outcome` string a drawn game is saved with.
    public static let drawOutcome = "draw"

    /// Decode tolerantly: a v1 file has no `gameId`/`outcome`/`analysis`, so those are
    /// optional; a pre-#136 file has no `variant` (→ Plakoto). Everything else is required exactly as before.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        gameId = try c.decodeIfPresent(UUID.self, forKey: .gameId)
        name = try c.decode(String.self, forKey: .name)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        startingPlayer = try c.decode(String.self, forKey: .startingPlayer)
        aiColor = try c.decodeIfPresent(String.self, forKey: .aiColor)
        outcome = try c.decodeIfPresent(String.self, forKey: .outcome)
        history = try c.decode([PlyRecord].self, forKey: .history)
        analysis = try c.decodeIfPresent([AnalysisEntry].self, forKey: .analysis)
        variant = try c.decodeIfPresent(String.self, forKey: .variant) ?? GameVariants.defaultID
        points = try c.decodeIfPresent(Int.self, forKey: .points)
        fullTavli = try c.decodeIfPresent(FullTavliSession.self, forKey: .fullTavli)
        // Tolerant (#171): a malformed or out-of-range roll is dropped, never fatal.
        let roll = (try? c.decodeIfPresent(PendingRoll.self, forKey: .pendingRoll)) ?? nil
        pendingRoll = roll?.isValid == true ? roll : nil
        // Tolerant (#148): an unreadable handicap loads the game unhandicapped.
        let hc = (try? c.decodeIfPresent(HandicapGameState.self, forKey: .handicap)) ?? nil
        // An adjusted game whose items were all switched off mid-game is kept (#236).
        handicap = hc?.setup.isKept == true ? hc : nil
        // Tolerant (#231): an unreadable level is just unknown.
        if let level = (try? c.decodeIfPresent(Int.self, forKey: .aiLevel4)) ?? nil {
            aiLevel = AILevel.clamped(level)
        } else {
            // Pre-4-level files stored the 8-level scale under `aiLevel`.
            aiLevel = ((try? c.decodeIfPresent(Int.self, forKey: .legacyAiLevel)) ?? nil).map(AILevel.fromEightLevel)
        }
        // Tolerant: unreadable history info is derived again (`resolvedLogInfo`).
        logInfo = (try? c.decodeIfPresent(GameHistoryInfo.self, forKey: .logInfo)) ?? nil
    }

    /// Encode the version the on-disk shape actually warrants: `2` only when an
    /// `analysis` block is present, else `1` so the file round-trips through a v1
    /// reader. `nil` optionals (aiColor/outcome/analysis) are omitted entirely.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let effectiveVersion = analysis == nil ? 1 : 2
        try c.encode(effectiveVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(gameId, forKey: .gameId)
        try c.encode(name, forKey: .name)
        try c.encode(savedAt, forKey: .savedAt)
        try c.encode(startingPlayer, forKey: .startingPlayer)
        try c.encodeIfPresent(aiColor, forKey: .aiColor)
        try c.encodeIfPresent(outcome, forKey: .outcome)
        try c.encode(history, forKey: .history)
        try c.encodeIfPresent(analysis, forKey: .analysis)
        try c.encode(variant, forKey: .variant)
        try c.encodeIfPresent(points, forKey: .points)
        try c.encodeIfPresent(fullTavli, forKey: .fullTavli)
        try c.encodeIfPresent(pendingRoll, forKey: .pendingRoll)
        try c.encodeIfPresent(handicap, forKey: .handicap)
        try c.encodeIfPresent(aiLevel, forKey: .aiLevel4)
        try c.encodeIfPresent(logInfo, forKey: .logInfo)
    }
}

public extension GameSave {
    /// Build a save from a `GameRecord`. Carries the record's `gameId` (#104, for the
    /// game log) and its `outcome` (so a logged terminal game records who won). For a
    /// resume autosave the game is mid-play, so `outcome` is naturally `nil` and the
    /// file stays v1-shaped (no analysis); the game log instead saves finished games.
    init(record: GameRecord, name: String, savedAt: Date = Date(),
         analysis: [AnalysisEntry]? = nil) {
        self.init(gameId: record.gameId,
                  name: name,
                  savedAt: savedAt,
                  startingPlayer: record.startingPlayer.rawValue,
                  aiColor: record.aiColor?.rawValue,
                  outcome: record.isDraw ? GameSave.drawOutcome : record.outcome?.rawValue,
                  history: record.plies,
                  analysis: analysis,
                  variant: record.variantID,
                  points: record.points,
                  handicap: record.handicap.map { HandicapGameState(setup: $0) },
                  aiLevel: record.aiLevel)
    }

    /// The save reinterpreted as a `GameRecord`, restoring its `gameId` (a fresh one
    /// for pre-#104 saves that lack it) and `outcome`.
    var record: GameRecord {
        GameRecord(
            startingPlayer: Color(rawValue: startingPlayer) ?? .black,
            aiColor: aiColor.flatMap { Color(rawValue: $0) },
            plies: history,
            outcome: outcome.flatMap { Color(rawValue: $0) },
            gameId: gameId ?? UUID(),
            variantID: variant,
            isDraw: outcome == GameSave.drawOutcome,
            points: points,
            handicap: handicap?.setup,
            aiLevel: aiLevel
        )
    }
}

public extension Array where Element == AnalysisEntry {
    /// Project a finished `GameReviewResult` to the durable `analysis` schema (#104):
    /// one entry per evaluated ply, dropping the bulky `boardStacks` and narrowing the
    /// scores to `Double`. Each entry keeps the deepest `depth` the progressive pass
    /// reached for that ply. The result is what gets written back into the game log.
    init(reviewResult: GameReviewResult) {
        self = reviewResult.evaluations.map { e in
            AnalysisEntry(plyNumber: e.plyNumber,
                          playedMove: e.playedMove,
                          playedScore: Double(e.playedScore),
                          bestMove: e.bestMove,
                          bestScore: Double(e.bestScore),
                          depth: e.depth)
        }
    }
}

public extension GameSession {
    /// Capture the current game as a `GameSave` for persistence.
    /// Includes the roll of the turn in progress (`pendingRoll`, #171) when one exists,
    /// and the background analysis so far (#146, #243) as the save's `analysis`, so a resumed game
    /// keeps it (and its review covers the plies before the resume).
    func snapshot(name: String, savedAt: Date = Date()) -> GameSave {
        var save = GameSave(record: record, name: name, savedAt: savedAt,
                            analysis: inPlayAnalysis.isEmpty ? nil : inPlayAnalysis)
        save.pendingRoll = pendingRoll
        save.handicap = handicap   // live tokens (#148); nil for a normal game
        return save
    }

    /// Capture the current game as a leg of a Full Tavli session (#144): the save
    /// carries `fullTavli` so a resume lands back in the session — mid-leg, or on the
    /// between-legs screen when this leg is already over. `nil` = a standalone game.
    func snapshot(name: String, fullTavli: FullTavliSession?, savedAt: Date = Date()) -> GameSave {
        var save = GameSave(record: record, name: name, savedAt: savedAt,
                            analysis: inPlayAnalysis.isEmpty ? nil : inPlayAnalysis)
        save.fullTavli = fullTavli
        save.pendingRoll = pendingRoll
        save.handicap = handicap   // live tokens (#148); nil for a normal game
        return save
    }
}
