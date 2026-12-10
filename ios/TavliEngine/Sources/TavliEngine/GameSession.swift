import Foundation
import Combine
import CoreML

/// The phase of the current turn. The contract all views build against.
///
/// `awaitingRoll`/`picking`/`moving`/`gameOver` are the human-move phases.
/// `aiThinking` covers the AI's off-main search; `animating` covers the
/// presentational replay of the AI's turn (#93) — both block human input
/// through the same phase guards the human intents already use.
public enum TurnPhase: Equatable {
    case awaitingRoll
    case picking                 // dice rolled, no source selected yet
    case moving                  // a source is selected, destinations highlighted
    case aiThinking
    case animating
    /// The game has ended. `winner == nil` is a **draw** (standard Plakoto, both
    /// mothers pinned); see `GameSession.record` for the points scored.
    case gameOver(winner: Color?)
}

/// Presentation timings for the AI's turn (#93). Purely visual — they never
/// affect which move is played, only how it is replayed for the viewer. A zero
/// duration disables that animation; `.off` (both zero) restores the fully
/// synchronous pre-animation behavior (the board snaps as soon as the move is
/// chosen), which headless tests rely on. The defaults give a ~1.8 s two-move
/// turn (0.6 s dice + 2 × 0.6 s moves). Surfaced in the settings screen once
/// #77 lands.
public struct AnimationTimings: Equatable, Sendable {
    /// Time the AI's dice visibly tumble before settling on the rolled values.
    public var aiDiceRollDuration: TimeInterval
    /// Time each half-move's checker spends arcing between points.
    public var aiMoveAnimationDuration: TimeInterval

    public init(aiDiceRollDuration: TimeInterval = 0.6,
                aiMoveAnimationDuration: TimeInterval = 0.6) {
        self.aiDiceRollDuration = aiDiceRollDuration
        self.aiMoveAnimationDuration = aiMoveAnimationDuration
    }

    public static let standard = AnimationTimings()
    public static let off = AnimationTimings(aiDiceRollDuration: 0, aiMoveAnimationDuration: 0)

    /// Whether the AI turn plays any animation at all.
    public var isAnimated: Bool { aiDiceRollDuration > 0 || aiMoveAnimationDuration > 0 }
}

/// Pacing of "Finish for me" (#350). All tunable in one place.
public enum FinishPacing {
    /// Seconds per checker slide while the computer plays both sides out.
    public static let hopDuration: TimeInterval = 0.15
    /// The short pause between turns (the dice settle for this long).
    public static let turnGap: TimeInterval = 0.1
    /// The whole run should never take longer than this: the presentation speeds up as the
    /// remaining game would not fit, and falls back to instant moves once it is spent.
    public static let maxDuration: TimeInterval = 30
    /// The speed-up aims to finish within this share of `maxDuration`, leaving room for
    /// games that run longer than the estimate (the instant fallback is the backstop).
    static let targetShare = 0.85
    /// The cheaper search of the instant phase (skip / out of time): 1-ply instead of the 2-ply
    /// full-strength default.
    public static let instantSearch = SearchConfig(maxDepth: 1)
    /// Rough checker slides in an average turn (for the remaining-time estimate).
    static let averageHopsPerTurn = 2.2
    /// Average pips per turn (2 dice incl. doubles = 8.17) and a slack factor for hits/blocks.
    static let pipsPerTurn = 8.17
    static let lengthSlack = 1.25
    /// Below this fraction of the nominal speed the presentation is dropped (instant moves).
    static let minScale = 0.12
}

/// One AI half-move in flight (#93). While published, the view layer renders
/// this checker arcing `from → to` (and shows one fewer checker at `from`);
/// the committed board still holds the pre-hop position. The session applies
/// the half-move and clears this when the flight time elapses, so the board
/// visibly advances point by point.
public struct AIAnimatedHop: Equatable, Sendable {
    /// Ordinal of the hop within the turn (0-based). Distinguishes consecutive
    /// hops with identical endpoints (a Pasch moving two checkers the same way)
    /// so the view restarts its flight animation per hop.
    public let id: Int
    public let from: Int
    public let to: Int
    public let color: Color
    /// Flight time, copied from `AnimationTimings.aiMoveAnimationDuration` so
    /// the view needs no second source of truth.
    public let duration: TimeInterval
    /// Where the flight starts instead of the source stack (#280): the spot where the
    /// online opponent let this checker go, so it settles from there.
    public var start: HandPoint? = nil
}

/// A pending choice between routes of one checker that end in different positions
/// (#169, Portes). Keyed by the route's first intermediate point: unique per route,
/// since only two-dice (non-double) routes can be ambiguous.
public struct RouteChoice: Equatable {
    /// The checker's source position and the far destination the player chose.
    public let source: Int
    public let destination: Int
    /// First intermediate point -> the route's ordered hops.
    public let routes: [Int: [HalfMove]]

    /// The points the player may tap to pick a route.
    public var intermediatePoints: Set<Int> { Set(routes.keys) }
}

/// Headless, UI-agnostic controller for a single game.
///
/// Owns the `Game`, drives the turn state machine, and exposes observable
/// read-state. Views interact only through the intent methods
/// (`roll`/`setDice`/`selectPoint`/`commitHalfMove`/`undo`/`confirm`/
/// `newGame`). No rendering, no AI, no animation — those belong to later layers.
@MainActor
public final class GameSession: ObservableObject {
    public let game: Game

    /// The Core ML move selector. `nil` means no model is available — AI turns
    /// then fall back to a random legal move.
    public let agent: Agent?

    /// The single canonical record of this game (turn order, AI side, plies played,
    /// and the outcome once decided). The sole basis for save/resume: replaying its
    /// plies from the initial position reproduces the exact board, with no stored
    /// board state (see `GameSave`). Published so the app can auto-save after every
    /// move (#61) and so history-consuming features observe it.
    @Published public private(set) var record: GameRecord {
        didSet { syncAnalysisJob() }
    }

    /// Which side the AI plays, if any. `nil` means a human-vs-human session.
    public var aiColor: Color? { record.aiColor }
    /// The side that moved first this game (the live `game.player` alternates).
    public var startingPlayer: Color { record.startingPlayer }
    /// One entry per finished turn, in play order (empty `halfMoves` = a forced pass).
    public var history: [PlyRecord] { record.plies }

    /// The background analysis of this game so far (#146, #243), in play order: every
    /// ply both sides played, at the depth reached (1 → 2 → 3-ply), with its dice luck.
    /// Comes from `analysisJob` once a service is attached; before that, what a resumed
    /// save carried. Written into every save (`snapshot`) and the finished game's log
    /// entry, so a resumed game, a reopened review or a relaunch continues from it.
    public var inPlayAnalysis: [AnalysisEntry] {
        analysisJob?.entries ?? restoredAnalysis
    }

    /// The analysis owner (#243). Attaching one analyses the game **as it is played**:
    /// every ply both sides record is handed to the service's job for this `gameId`
    /// (a new game gets a new job; the old one finishes on its own), and the session
    /// holds the service's `gate` while the player waits for something — the
    /// computer's search, a hint, weighted dice — so the analysis never slows those
    /// down. `nil` (the default) analyses nothing. No effect in attempt mode (the drill).
    public var analysisService: AnalysisService? {
        didSet {
            if oldValue !== analysisService { oldValue?.gate.setHeld(false, by: self) }
            syncAnalysisJob()
            updateAnalysisGate()
        }
    }

    /// This game's job in `analysisService` (#243), or `nil` without one.
    public private(set) var analysisJob: GameAnalysisJob?

    /// Knobs for the AI's search. Mutable so the settings screen can retune the
    /// AI-strength dial (`maxDepth` + `selectionNoise`, #108) mid-game; the view keeps it
    /// in sync and it is read afresh at each AI turn.
    public var searchConfig: SearchConfig

    /// Presentation timings for the AI turn (#93). Mutable so the settings
    /// screen (#77) can adjust them; consulted afresh at each AI turn.
    public var animationTimings: AnimationTimings

    /// Auto-roll mode (#116): when true the human's dice fire automatically at
    /// the start of their turn — no tap required. The view keeps this in sync with
    /// the settings toggle.
    public var autoRoll: Bool

    @Published public private(set) var phase: TurnPhase = .awaitingRoll {
        didSet { if phase != oldValue { updateAnalysisGate() } }
    }
    @Published public private(set) var legalMoves: [Move] = []

    /// The roll of the turn in progress (#171): set the moment dice exist for the
    /// side on move (tap, auto-roll, the AI's roll, a decision rewind)
    /// and cleared when that turn is recorded as a ply (or abandoned). `snapshot`
    /// persists it so a crash/relaunch mid-turn resumes with the same dice.
    @Published public private(set) var pendingRoll: PendingRoll? = nil

    /// Bumped whenever `pendingRoll` is set — and when it is dropped without a ply
    /// being recorded (a decision rewind) — so the app can write its autosave as soon
    /// as a roll exists (#171), not only after a move (`history.count`).
    @Published public private(set) var rollRevision = 0

    /// A resumed save carried a pending roll (#171): `start()` (or a stray `roll()`)
    /// re-enters that turn with the restored dice instead of rolling.
    private var restoreRollOnStart = false

    /// True while the AI's dice visibly tumble (#93). The dice values are
    /// already set (the engine needs them to pick a move); the view masks them
    /// until this flips back to false.
    @Published public private(set) var aiDiceRolling = false

    /// True while the human's dice tumble under auto-roll (#116). Same contract
    /// as `aiDiceRolling`: values are already set; the view masks them with
    /// random faces and reveals on settle. The view uses `aiDiceRollDuration`
    /// from `animationTimings` for the tumble length.
    @Published public private(set) var humanDiceRolling = false

    /// The AI half-move currently animating (#93), or `nil` outside an AI
    /// flight. Hops of one turn are published strictly one at a time; the
    /// board mutates only as each one lands.
    @Published public private(set) var aiHopInFlight: AIAnimatedHop? = nil

    /// "Finish for me" (#350): while true the full-strength computer plays **both** sides to the
    /// end (the user watches). Cleared when the game ends or a new game starts.
    @Published public private(set) var isFinishing = false
    private var finishStarted: Date? = nil
    private var finishTimings: AnimationTimings? = nil   // timings to restore afterwards
    private var finishSkipping = false
    /// Presentation dropped (skipped, or the time is spent): the search gets cheaper too.
    private var finishInstant: Bool { finishSkipping || finishOutOfTime }
    private var finishOutOfTime = false

    /// The in-progress AI turn animation, kept so `newGame()` can cancel it. Also
    /// drives the online opponent's live-turn preview (#269).
    private var aiAnimationTask: Task<Void, Never>? = nil

    /// True while the board shows a networked opponent's **turn in progress** (#269):
    /// their dice and the half-moves they have played so far, read-only. The phase is
    /// `.animating` meanwhile (every input guard holds); `applyRemoteMove` takes over
    /// from the previewed position when the finished ply arrives.
    @Published public private(set) var isShowingRemoteTurn = false
    /// The online opponent's hand right now (#280): the checker they picked up and,
    /// while dragging, where. Read through `visibleRemoteHand`. Set by `showRemoteHand`.
    @Published public private(set) var remoteHand: RemoteHand?
    /// Clears a dropped `remoteHand` whose half-move never came (#280).
    private var droppedHandTimeout: Task<Void, Never>?
    /// How long a dropped checker waits for its half-move before it is put back (#280).
    public var droppedHandWait: TimeInterval = 2.5
    /// Told about every change of the local player's hand (#280: the board view reports
    /// it with `reportLocalHand`); the online controller relays it. `nil` = nobody.
    public var onLocalHand: ((LocalHand) -> Void)?
    /// The last hand reported, so repeats are not relayed.
    private var lastLocalHand = LocalHand.empty
    /// The latest live-turn state to show (#269); the preview driver chases it.
    private var remoteTurnTarget: RemoteTurnTarget?
    /// The preview driver's animated loop is running (it re-reads `remoteTurnTarget`
    /// after every step, so a newer update just replaces the target).
    private var remoteDriverRunning = false
    /// Flight ids for preview hops, kept clear of a turn's own 0…3 hop ids.
    private var remoteHopCounter = 1000

    private struct RemoteTurnTarget: Equatable {
        let plyIndex: Int
        let die1: Int, die2: Int
        let halfMoves: [[Int]]
    }

    /// The pending auto-roll or auto-roll forced-pass task (#116).
    private var autoRollTask: Task<Void, Never>? = nil
    /// True while a forced-pass delay is counting down under auto-roll, to
    /// block a concurrent manual `roll()` call during those 0.5 s.
    private var autoRollPassing = false

    /// Bumped whenever a new game interrupts a pending AI turn, so a stale
    /// search result or animation continuation detects it and bails instead of
    /// mutating the fresh game.
    private var aiTurnEpoch = 0

    // ── Background analysis (#243) ────────────────────────────────────────────
    /// The analysis a resumed save carried (only entries that still describe the
    /// replayed plies), handed to the job when a service is attached.
    private var restoredAnalysis: [AnalysisEntry] = []

    /// Latest win probability for WHITE (∈ [0, 1]), updated after each AI move.
    @Published public private(set) var winProbability: Double = 0.5

    /// Source point currently selected (a checker the player is about to move).
    @Published public private(set) var selectedPoint: Int? = nil
    /// Destinations for the selected source.
    @Published public private(set) var validTargets: Set<Int> = []
    /// Points a checker may be picked up from for the next half-move.
    @Published public private(set) var selectableSources: Set<Int> = []
    /// A pending two-dice route choice (#169), or `nil`. While set, `selectedPoint` is
    /// its source, `validTargets` is empty, and the view highlights `destination` plus
    /// the `intermediatePoints`; resolve with `chooseRoute(via:)` / `cancelRouteChoice()`.
    @Published public private(set) var routeChoice: RouteChoice? = nil

    /// Incrementally narrows the legal-move set as half-moves are committed.
    public private(set) var moveBuilder: MoveBuilder

    // ── Handicap (#148, tier 1) ───────────────────────────────────────────────
    // Everything below is inert unless the game was started with an active
    // `HandicapSetup` (house Plakoto only): `handicap == nil` keeps every code path
    // exactly as it was.

    /// The handicap and its tokens left, or `nil` for a normal game. Persisted in the
    /// save (`GameSave.handicap`) so a resumed game keeps its counts.
    @Published public private(set) var handicap: HandicapGameState? = nil
    /// The value net used for weighted dice, the computer's reroll decisions and hints
    /// (the session's own `agent`, or one passed in for a two-player game). `nil`
    /// outside handicap games.
    public let handicapAgent: Agent?
    /// True while a weighted roll is being prepared (the 21 rolls rated off the main
    /// actor). Rolling, undo and the handicap buttons wait for it.
    @Published public private(set) var preparingDice = false {
        didSet { if preparingDice != oldValue { updateAnalysisGate() } }
    }
    /// The best move for the turn in progress, shown after a hint was used (`[from,
    /// to]` pairs, the generator's form), or `nil`. Cleared as soon as a checker moves.
    @Published public private(set) var hint: [[Int]]? = nil
    /// A hint is being computed (2-ply, off the main actor).
    @Published public private(set) var hintPending = false {
        didSet { if hintPending != oldValue { updateAnalysisGate() } }
    }
    /// The side whose computer player last used a reroll (shown as a note until its
    /// next turn), or `nil`.
    @Published public private(set) var lastComputerReroll: Color? = nil
    /// Uniform source in [0, 1) for handicap dice draws (weighted rolls and rerolls).
    /// Injectable so tests are deterministic; never consulted for a normal game.
    public var handicapUniform: () -> Double = { Double.random(in: 0..<1) }
    /// Bumped whenever a pending weighted roll must be discarded (new game, rewind,
    /// scripted dice), so a late result doesn't land on the wrong turn.
    private var handicapEpoch = 0
    /// Bumped whenever a pending hint goes stale (a checker moved, a new turn).
    private var hintEpoch = 0
    /// Online (#272): stamp every ply with the weighted dice its roll was drawn with
    /// (`PlyRecord.weighted`). Off offline, so offline plies never carry the key.
    public var recordsDiceWeighting = false
    /// The weighted dice the current roll was drawn with (signed level relative to White,
    /// `nil` = fair) — set when the dice are drawn, so a change made after the roll never
    /// rewrites what the roll used.
    private var rollWeighting: Int?

    // ── Server dice (#286) ────────────────────────────────────────────────────

    /// What a networked roll asks the server for: the ply the roll starts (= `record.plies.count`),
    /// the roller, and a way to rate the roller's 21 rolls (`HandicapDice.rollValues`, off the
    /// main actor; `nil` without a value net) — needed only when the shared dice are weighted.
    public struct RemoteRollRequest {
        public let plyIndex: Int
        public let player: Color
        public let rollValues: @MainActor () async -> [Float]?
    }

    /// The server's answer: the dice and the bend they were drawn with (`PlyRecord.weighted`).
    public struct RemoteRoll: Equatable, Sendable {
        public var die1: Int
        public var die2: Int
        public var weighted: Int?
        public init(die1: Int, die2: Int, weighted: Int? = nil) {
            self.die1 = die1
            self.die2 = die2
            self.weighted = weighted
        }
    }

    public typealias RemoteRoller = @MainActor (RemoteRollRequest) async throws -> RemoteRoll

    /// Online with our server (#286): the human's roll asks this for the dice instead of
    /// drawing them here (no client chooses its dice). `roll()` starts the tumble at once
    /// (`humanDiceRolling`) and reveals the server's roll when it arrives (after at least the
    /// usual tumble); a failure stops the tumble and raises `remoteRollFailed` (tap again —
    /// the server answers the same roll for the same ply). `nil` = local dice.
    public var remoteRoller: RemoteRoller?
    /// The last server roll failed (no connection, …); cleared by the next attempt.
    @Published public private(set) var remoteRollFailed = false
    /// Bumped whenever a pending server roll must be dropped (new game, scripted dice).
    private var remoteRollEpoch = 0
    /// The next remote-turn reveal skips its tumble: this device already tumbled those dice
    /// (`rollForRemoteMover`).
    private var remoteRevealAlreadyTumbled = false

    /// Fired exactly once, when the session first enters `.gameOver`, with the
    /// winning color. The app layer uses this to record the human's win/loss
    /// (issue #64); the engine itself stays unaware of stats persistence.
    public var onGameOver: (@MainActor (Color) -> Void)?

    /// Fired exactly once whenever the game ends — wins **and draws** (which do not
    /// fire `onGameOver`) — with the winner (`nil` = draw) and the points the result
    /// is worth under the variant (1, or 2 for a gammon/mars/mother win).
    public var onGameFinished: (@MainActor (_ winner: Color?, _ points: Int) -> Void)?

    /// Drill attempt hook (#63). When set, the session runs in **attempt mode**: a
    /// completed move is reported here and then rolled back to the pre-move position
    /// instead of being recorded and advancing the turn, so the player can keep
    /// trying the same position. `nil` (the default) is normal play.
    public var onMoveAttempt: (@MainActor (Move) -> Void)?

    /// When `true`, attempt mode **holds** the completed move on the board instead of
    /// rolling it back immediately (#114): the player can see the position their move
    /// produced. `retryAttempt()` rolls it back to re-try. Has no effect outside
    /// attempt mode (`onMoveAttempt == nil`).
    public var holdAttempts = false

    /// The attempt currently held on the board (#114), or `nil` when the board is at
    /// the pre-move position. While non-nil the board shows the result of the move and
    /// accepts no further input until `retryAttempt()`.
    @Published public private(set) var heldAttempt: Move?

    /// One committed ply kept for decision-point undo. `move` is `nil` for a forced
    /// pass; dice are restored on undo so the same position can be re-decided.
    private struct UndoRecord {
        let mover: Color
        let move: Move?
        let dice: (Int, Int)
    }

    /// Committed plies, oldest first. Parallel to `record.plies` but carries the
    /// live `Move` objects needed to reverse board mutations. Not published —
    /// every transition that changes undo-availability also reassigns `phase`.
    private var undoHistory: [UndoRecord] = []

    /// Dice values saved during `undoLastDecision` for the plies being rewound, in
    /// chronological play order. `rollDice()` pops from the front before generating
    /// fresh random dice, so re-playing the same position produces identical rolls.
    private var diceReplays: [(Int, Int)] = []

    public init(startingPlayer: Color = .black,
                config: GameConfig = .standard,
                agent: Agent? = nil,
                aiColor: Color? = nil,
                searchConfig: SearchConfig = .standard,
                animationTimings: AnimationTimings = .standard,
                autoRoll: Bool = false,
                handicap: HandicapSetup? = nil,
                handicapAgent: Agent? = nil,
                aiLevel: Int? = nil) {
        // A handicap applies when active, in every variant (#246): outside house Plakoto
        // the head start and the tier-2 rules are dropped (`restricted`), so a setup of
        // only those is simply a normal game there.
        // A resumed adjusted game whose items were all switched off mid-game stays a
        // handicap game (`isKept`, #236).
        let setup = handicap.map { $0.normalized.restricted(toVariantID: config.variant.id) }.flatMap {
            $0.isKept && HandicapSetup.supports(variantID: config.variant.id) ? $0 : nil
        }
        let starter = setup?.forcedStarter ?? startingPlayer
        // Tier-2 rules (#148 P3b) ride on the config, so every board copy (search,
        // hints, analysis, move builder) plays them; no setup = the config unchanged.
        let game = Game(config: config.applying(setup), startingPlayer: starter)
        setup?.setUpInitialPosition(on: game.board)
        self.game = game
        self.agent = agent
        self.handicap = setup.map(HandicapGameState.init(setup:))
        // An explicitly passed net is kept even without a setup, so an online game can
        // switch the shared weighted dice on mid-game (#272, `setSharedWeightedDice`).
        self.handicapAgent = handicapAgent ?? (setup == nil ? nil : agent)
        // The computer's level (#231) only means something with a computer side.
        self.record = GameRecord(startingPlayer: starter, aiColor: aiColor,
                                 variantID: config.variant.id, handicap: setup,
                                 aiLevel: aiColor == nil ? nil : aiLevel.map(AILevel.clamped))
        self.searchConfig = searchConfig
        self.animationTimings = animationTimings
        self.autoRoll = autoRoll
        self.moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
    }

    public var currentPlayer: Color { game.currentPlayer }

    /// Note the computer's level after it changed mid-game (#231). The record keeps the
    /// **lowest** level the computer played at — any weaker stretch means it could
    /// have erred. No-op without a computer side.
    public func noteAILevel(_ level: Int) {
        guard record.aiColor != nil else { return }
        let level = AILevel.clamped(level)
        record.aiLevel = min(record.aiLevel ?? level, level)
    }

    /// Whether the game has ended (someone won). Saves are only meaningful for
    /// non-terminal games — the app clears the auto-save once this is true.
    public var isTerminal: Bool {
        if case .gameOver = phase { return true }
        return false
    }

    /// Whether resigning is possible right now (#74): at any moment of a game still in
    /// progress — the human's turn, the computer's search or animation, a pending roll,
    /// and in a two-player game too. False once the game is over and in attempt mode
    /// (the drill, which has no game to resign). Online matches never offer it (the
    /// view shows "Leave match" instead).
    public var canSurrender: Bool {
        guard onMoveAttempt == nil else { return false }
        if case .gameOver = phase { return false }
        return true
    }

    /// The side that resigns if `surrender()` is called now: vs the computer always the
    /// human (also while the computer is moving); in a two-player game the side on
    /// move. `nil` when `canSurrender` is false.
    public var surrenderingColor: Color? {
        guard canSurrender else { return nil }
        return aiColor?.opponent ?? currentPlayer
    }

    /// WHITE's latest `winProbability` re-expressed for the human side (the AI's
    /// opponent), or `nil` in a human-vs-human session. Drives the surrender
    /// double-confirm threshold (#74).
    public var humanWinProbability: Double? {
        guard let human = aiColor?.opponent else { return nil }
        return human.isWhite ? winProbability : 1 - winProbability
    }

    /// The mars-risk threshold for resigning (#349): at or above this estimated chance of
    /// losing a mars (2-point result), giving up costs 2 points instead of 1. ~20%; the one
    /// constant to tune.
    public static let resignMarsThreshold = 0.20

    /// The net outputs a single value, not a separate mars probability, so the mars chance
    /// is *derived* from the resigning side's equity `E` (expected points,
    /// `[-maxPoints, +maxPoints]`): a lost game is worth at least 1 point, and each extra
    /// point beyond that can only come from mars losses, so `P(mars) ~ clamp(-E - 1, 0, 1)`.
    /// (Any win chance the side still has would make the real mars risk higher, so this
    /// under- rather than over-states it.) 0 for 1-point variants. `value` is the
    /// resigning side's value in `[0, 1]`.
    public static func estimatedMarsChance(value: Double, maxPoints: Int) -> Double {
        guard maxPoints > 1 else { return 0 }
        let equity = (value - 0.5) * 2 * Double(maxPoints)
        return min(1, max(0, -equity - 1))
    }

    /// Points a resignation costs (#349): 2 when the estimated mars chance reaches
    /// `resignMarsThreshold` ("in between" counts as 2), else 1. Always 1 in 1-point variants.
    public static func resignPoints(value: Double, maxPoints: Int) -> Int {
        guard maxPoints > 1 else { return 1 }
        return estimatedMarsChance(value: value, maxPoints: maxPoints) >= resignMarsThreshold - 1e-9 ? 2 : 1
    }

    /// What resigning costs the human right now vs the computer (#349), from the latest
    /// evaluation. 1 in a two-player game (no computer estimate), without a model, and in
    /// 1-point variants.
    public var resignPoints: Int {
        guard let p = humanWinProbability else { return 1 }
        return Self.resignPoints(value: p, maxPoints: game.variant.maxPoints)
    }

    /// Load the bundled Core ML value model and wrap it in an `Agent`.
    /// Returns `nil` when the model is absent so callers can fall back to random play.
    ///
    /// Prefers a pre-compiled `.mlmodelc`, but the model ships as a `.mlpackage`
    /// under Copy Bundle Resources (xcodegen copies it verbatim rather than running
    /// the Core ML compiler), so we compile it at launch — the same path the tests use.
    ///
    /// The model is the one named by `config.variant.modelResourceName` (#136), wrapped
    /// with that variant's encoder and rules.
    /// Resolution goes through `ModelCatalog.main` (#143), so a variant whose model is
    /// not bundled yields `nil` — the app gates vs-AI play on `ModelCatalog.isAvailable`.
    public static func makeAgent(config: GameConfig = .standard) -> Agent? {
        ModelCatalog.main.makeAgent(config: config)
    }

    /// Kick off the first move. If the AI owns the turn it thinks immediately;
    /// if auto-roll is on and the human is first, the dice fire automatically.
    public func start() {
        if restoreRollOnStart { resumePendingRoll(); return }
        maybeStartAITurn()
        maybeAutoRoll()
    }

    private var isAITurn: Bool {
        isFinishing || (aiColor != nil && currentPlayer == aiColor)
    }

    // ── Intents ─────────────────────────────────────────────────────────────

    /// Roll the dice for the current turn and compute legal moves.
    public func roll() {
        guard phase == .awaitingRoll, !autoRollPassing, !humanDiceRolling, !preparingDice else { return }
        if restoreRollOnStart { resumePendingRoll(); return }
        if remoteRoller != nil, !isAITurn {
            startRemoteRoll()
            return
        }
        if currentRollIsWeighted {
            // Weighted dice (#148): rate the rolls off the main actor, then draw.
            let pending = startHandicappedRoll()
            Task { @MainActor [weak self] in
                guard let self, await self.finishHandicappedRoll(pending) else { return }
                self.beginTurn()
            }
            return
        }
        rollDice()
        beginTurn()
    }

    /// Set the dice to specific values (scripted/deterministic play — tests, previews,
    /// the `-uiTestGame` launch hook, the drill seeder), then compute legal moves.
    /// Same effect as `roll` but deterministic. Clears the replay queue — an explicit
    /// override supersedes any saved future dice and any restored pending roll.
    /// Always starts a human turn; on the AI's turn the AI rolls for itself.
    public func setDice(_ d1: Int, _ d2: Int) {
        guard phase == .awaitingRoll else { return }
        if preparingDice { discardPendingHandicapRoll() }
        remoteRollEpoch += 1
        humanDiceRolling = false
        diceReplays.removeAll()
        restoreRollOnStart = false
        game.dice.set(d1, d2)
        rollWeighting = nil
        markRolled()
        beginTurn()
    }

    /// Pick (or clear) a source point for the next half-move.
    public func selectPoint(_ pointIndex: Int) {
        guard phase == .picking || phase == .moving else { return }
        guard selectableSources.contains(pointIndex) else {
            clearSelection()
            phase = .picking
            return
        }
        routeChoice = nil
        selectedPoint = pointIndex
        validTargets = moveBuilder.validDestinations(for: pointIndex)
        phase = .moving
    }

    // ── Bear-off help ────────────────────────────────────────────────────────
    // While a checker in the player's hand can bear off, the board makes its tray glow
    // and widens its tap / drop area; the optional big round "Bear off" button (an
    // accessibility setting) sits beside Undo. Their whole rule lives here.

    /// The bear-off slot (the mover's tray, `variant.bearOffPoint`) the checker at
    /// engine position `position` may move to with this half-move, or `nil`: not the
    /// local player's move (AI / opponent / animating), a route choice pending, a held
    /// drill attempt, not a selectable source, or no legal bear-off from there. A tap on
    /// the tray would make exactly this move.
    public func bearOffTarget(from position: Int) -> Int? {
        guard phase == .picking || phase == .moving, isHumanTurn, !isShowingRemoteTurn,
              routeChoice == nil, heldAttempt == nil,
              selectableSources.contains(position) else { return nil }
        let off = game.variant.bearOffPoint(for: currentPlayer, boardSize: game.board.boardSize)
        return moveBuilder.validDestinations(for: position).contains(off) ? off : nil
    }

    /// The bear-off slot of the **selected** checker (`selectedPoint`), or `nil`.
    public var selectedBearOffTarget: Int? {
        selectedPoint.flatMap { bearOffTarget(from: $0) }
    }

    /// Every source whose checker can bear off with this half-move, lowest first. Empty
    /// = the bear-off button stays hidden.
    public var bearOffSources: [Int] {
        selectableSources.sorted().filter { bearOffTarget(from: $0) != nil }
    }

    /// The checker the bear-off button would take off: the selected one if it can bear
    /// off, else the only one that can (nothing picked yet). `nil` = the button is dimmed
    /// (several could go: pick one first).
    public var bearOffButtonSource: Int? {
        if let sel = selectedPoint, bearOffTarget(from: sel) != nil { return sel }
        let sources = bearOffSources
        return sources.count == 1 ? sources[0] : nil
    }

    /// The bear-off button's tap: bear `bearOffButtonSource` off — the very move a tap
    /// on the tray makes (`commitHalfMove(from:to: tray)`; `MoveBuilder` picks the die
    /// as it does there). No-op when `bearOffButtonSource` is `nil`.
    public func bearOffSelected() {
        guard let from = bearOffButtonSource, let tray = bearOffTarget(from: from) else { return }
        if selectedPoint != from { selectPoint(from) }
        commitHalfMove(from: from, to: tray)
    }

    /// Commit a move from `from` to `to`, applying it to the board. On a Pasch a
    /// far destination is a multi-hop chain, so this commits every intervening
    /// single-die hop. Advances to the next half-move, or finishes the turn when
    /// the move is complete (or the only remaining continuation is itself a
    /// complete legal move).
    ///
    /// **Route choice (#169).** When the checker can reach `to` by routes that end in
    /// *different* positions (Portes: hit a blot on the way or not, or hit different
    /// blots), nothing is played: the session enters a pending `routeChoice` exposing
    /// the candidate intermediate points, resolved by `chooseRoute(via:)` or aborted by
    /// `cancelRouteChoice()`. Routes that all end in the same position play directly.
    public func commitHalfMove(from fromIndex: Int, to toIndex: Int) {
        guard phase == .picking || phase == .moving else { return }
        routeChoice = nil
        guard selectableSources.contains(fromIndex) else { return }

        let options = moveBuilder.routeOptions(from: fromIndex, to: toIndex)
        guard let first = options.first else { return }
        guard options.count == 1 else {
            var routes: [Int: [HalfMove]] = [:]
            for hops in options where routes[hops[0].to.position] == nil {
                routes[hops[0].to.position] = hops
            }
            selectedPoint = fromIndex
            validTargets = []
            routeChoice = RouteChoice(source: fromIndex, destination: toIndex, routes: routes)
            phase = .moving
            return
        }
        play(gesture: first)
    }

    /// Resolve a pending `routeChoice` (#169): `point` is one of its
    /// `intermediatePoints` -> play that route as one gesture; anything else aborts the
    /// choice with nothing played (the board and the built move are untouched).
    public func chooseRoute(via point: Int) {
        guard let choice = routeChoice else { return }
        guard let hops = choice.routes[point] else { cancelRouteChoice(); return }
        routeChoice = nil
        play(gesture: hops)
    }

    /// Abort a pending `routeChoice` (#169) with nothing played; back to `.picking`.
    public func cancelRouteChoice() {
        guard routeChoice != nil else { return }
        clearSelection()
        phase = .picking
    }

    /// Apply one gesture's hops to the board and commit them to the builder as a
    /// single gesture (so `undo` takes them back together).
    private func play(gesture hops: [HalfMove]) {
        if hint != nil || hintPending { clearHint() }
        let applied = hops.map { hop -> HalfMove in
            let hm = HalfMove(from: game.board.points[hop.from.position],
                              to: game.board.points[hop.to.position],
                              color: game.currentPlayer)
            game.variant.applyHalfMove(hm, on: game.board)
            return hm
        }
        let complete = moveBuilder.commit(halfMoves: applied)
        clearSelection()

        if complete || moveBuilder.canFinishNow {
            completeMove()
        } else {
            refreshSources()
        }
    }

    /// Undo the last committed **gesture** within the current turn (the within-turn
    /// editing primitive): a single step, or every hop of a multi-hop / two-dice
    /// gesture at once (#169). No-op when nothing has been built yet this turn.
    /// For stepping back a whole decision see `undoLastDecision()`.
    /// In attempt mode (the drill) this takes back half-moves of the attempt being
    /// built — nothing is reported, so it never counts as an attempt — but never a
    /// **held** attempt (that one was already graded; `retryAttempt()` resets it).
    public func undo() {
        guard isUndoablePhase, heldAttempt == nil else { return }
        let gesture = moveBuilder.lastGesture
        guard !gesture.isEmpty else { return }
        for hm in gesture.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        moveBuilder.undoGesture()
        clearSelection()
        refreshSources()
    }

    /// Finish the turn early when the partial sequence is already a legal move.
    /// No-op while a drill attempt is held (#114): it was already submitted.
    public func confirm() {
        guard phase == .picking || phase == .moving, heldAttempt == nil,
              moveBuilder.canFinishNow else { return }
        completeMove()
    }

    /// True when the half-moves built so far are already a legal move the player may
    /// submit with `confirm()` (the contextual Done button). False with nothing built
    /// and while a drill attempt is held.
    public var canConfirm: Bool {
        (phase == .picking || phase == .moving) && heldAttempt == nil
            && moveBuilder.canFinishNow && !moveBuilder.built.isEmpty
    }

    /// Finalize the move just composed in `moveBuilder`. In normal play this records
    /// the ply and advances the turn. In **attempt mode** (`onMoveAttempt` set — used
    /// by the post-game drill, #63) the move is instead reported to the handler and
    /// **rolled back** to the pre-move position, so the same position can be
    /// re-attempted; `record.plies`/`undoHistory` and the turn are left untouched.
    private func completeMove() {
        let move = Move(moveBuilder.built)
        if let onMoveAttempt {
            if holdAttempts {
                // Keep the move on the board so the player can study the result (#114);
                // lock input until `retryAttempt()` rolls it back.
                heldAttempt = move
                clearSelection()
                selectableSources = []
                legalMoves = []
                onMoveAttempt(move)
            } else {
                for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
                onMoveAttempt(move)
                beginTurn()   // recompute legal moves at the same dice → back to .picking
            }
        } else {
            recordTurn(mover: game.currentPlayer, move: move)
            finishTurn()
        }
    }

    /// Roll back the held attempt (#114) to the pre-move position and re-arm the same
    /// dice, so the player can try again. No-op when nothing is held.
    public func retryAttempt() {
        guard let move = heldAttempt else { return }
        for hm in move.halfMoves.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        heldAttempt = nil
        beginTurn()   // back to .picking at the same position/dice
    }

    /// Resign (#74): the resigning side gives up and the other side wins. Vs the computer
    /// the human resigns; in a two-player game the side on move (or `loser`, which the
    /// view passes so the side named in its confirmation is the one that resigns, even
    /// if the turn passed while it was open; ignored vs the computer).
    ///
    /// Works at any point of a game in progress. Whatever is in flight for the current
    /// turn is stopped first, so nothing lands on the board afterwards: the computer's
    /// search (its result is discarded by the epoch bump), its dice tumble and hop
    /// animation, an auto-roll / forced-pass timer, a weighted roll or reroll being
    /// prepared and a hint (the background-analysis gate is released with the phase).
    /// Every half-move of the unfinished turn is taken back — the human's half-built move as well as hops of the computer's move
    /// that already landed — so the board shows the position at the start of that turn,
    /// exactly what `record.plies` (which never holds a partial ply) replays to.
    ///
    /// Then enters `.gameOver(winner:)` — the same terminal state a played-out game
    /// reaches, so `onGameOver` / `onGameFinished` fire and stats, best-of-three and Full
    /// Tavli scoring advance as for any loss. A resignation is worth 1 point (a 2-point
    /// variant records `points = 1` unless the caller passes the price, #349: the view passes
    /// `resignPoints` offline; online keeps 1). No-op when `canSurrender` is false.
    public func surrender(as loser: Color? = nil, points: Int = 1) {
        guard let defaultLoser = surrenderingColor else { return }
        let resigning = aiColor == nil ? (loser ?? defaultLoser) : defaultLoser
        let winner = resigning.opponent
        stopTurnInFlight()
        discardPendingHandicapRoll()
        restoreRollOnStart = false
        clearHint()
        for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
        clearSelection()
        selectableSources = []
        legalMoves = []
        pendingRoll = nil
        record.outcome = winner
        record.isDraw = false
        let price = min(max(points, 1), game.variant.maxPoints)
        if game.variant.maxPoints > 1 { record.points = price }
        phase = .gameOver(winner: winner)
        onGameOver?(winner)
        onGameFinished?(winner, price)
    }

    // ── Finish for me (#350) ─────────────────────────────────────────────────────

    /// Whether "Finish for me" can start: a game in progress that is not already finishing
    /// and not a drill attempt. (The view hides it online.)
    public var canFinishForMe: Bool {
        guard onMoveAttempt == nil, !isFinishing else { return false }
        if case .gameOver = phase { return false }
        return true
    }

    /// "Finish for me" (#350): the full-strength computer plays both sides to the end, with
    /// the game's handicap and dice settings unchanged. If it is a human's turn, their
    /// partial turn is reset first (half-moves taken back, a pending auto-roll or weighted
    /// roll dropped); dice they had already rolled stay, and the computer plays that roll.
    /// If the computer is mid-turn, it just carries on and keeps playing the other side too.
    /// Ends in the normal `.gameOver` with the real result. No-op when `canFinishForMe` is false.
    public func finishForMe() {
        guard canFinishForMe else { return }
        isFinishing = true
        finishSkipping = false
        finishOutOfTime = false
        finishStarted = Date()
        finishTimings = animationTimings
        clearHint()
        restoreRollOnStart = false
        pendingRoll = nil
        guard !isComputerBusy else { return }   // the running computer turn continues the loop
        // A human's turn (or a not-yet-rolled one): reset it cleanly.
        let rolled = phase == .picking || phase == .moving
        autoRollTask?.cancel()
        autoRollTask = nil
        humanDiceRolling = false
        discardPendingHandicapRoll()
        for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
        clearSelection()
        selectableSources = []
        legalMoves = []
        if rolled {
            applyFinishPacing()
            playAITurn(animateDiceRoll: false)
        } else {
            phase = .awaitingRoll
            takeAITurn()
        }
    }

    /// "Skip to result" (#350): drop the presentation; the rest of the game is played
    /// instantly (the turn already on screen completes first).
    public func skipFinish() {
        guard isFinishing else { return }
        finishSkipping = true
        animationTimings = .off
    }

    /// A computer turn is in flight (searching, animating, or preparing its dice).
    private var isComputerBusy: Bool {
        switch phase {
        case .aiThinking, .animating: return true
        default: return false
        }
    }

    private func endFinishing() {
        guard isFinishing else { return }
        isFinishing = false
        finishSkipping = false
        finishStarted = nil
        finishOutOfTime = false
        if let t = finishTimings { animationTimings = t }
        finishTimings = nil
    }

    /// Set the presentation speed for the next turn so the remaining game fits
    /// `FinishPacing.maxDuration`: nominal speed while it fits, proportionally faster otherwise,
    /// instant once the time is spent (or skipped).
    func applyFinishPacing() {
        guard isFinishing, let started = finishStarted else { return }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed >= FinishPacing.maxDuration { finishOutOfTime = true }
        if finishInstant { animationTimings = .off; return }
        let left = FinishPacing.maxDuration * FinishPacing.targetShare - elapsed
        let nominalTurn = FinishPacing.turnGap + FinishPacing.hopDuration * FinishPacing.averageHopsPerTurn
        let turnsLeft = max(1, remainingTurnsEstimate())
        let scale = min(1, left / (turnsLeft * nominalTurn))
        if left <= 0 || scale < FinishPacing.minScale { animationTimings = .off; return }
        animationTimings = AnimationTimings(aiDiceRollDuration: FinishPacing.turnGap * scale,
                                            aiMoveAnimationDuration: FinishPacing.hopDuration * scale)
    }

    /// Rough number of turns (both sides) until the game ends: the leader's pips to go at an
    /// average roll, for both sides, with slack.
    func remainingTurnsEstimate() -> Double {
        let size = game.board.config.boardSize
        var pips: [Color: Int] = [.white: 0, .black: 0]
        for (i, point) in game.board.points.enumerated() {
            for c in point.pieces {
                let path = game.variant.pathIndex(of: i, for: c, boardSize: size)
                pips[c, default: 0] += max(0, size + 1 - path)
            }
        }
        let lead = Double(min(pips[.white] ?? 0, pips[.black] ?? 0))
        return 2 * lead / FinishPacing.pipsPerTurn * FinishPacing.lengthSlack
    }

    /// Stop everything the current turn has in flight: the computer's search result
    /// (discarded by the epoch bump), its dice tumble and hop animation, and a pending
    /// auto-roll or auto-roll forced pass. Shared by `newGame` and `surrender`.
    private func stopTurnInFlight() {
        endFinishing()
        aiTurnEpoch += 1
        aiAnimationTask?.cancel()
        aiAnimationTask = nil
        aiDiceRolling = false
        aiHopInFlight = nil
        autoRollTask?.cancel()
        autoRollTask = nil
        autoRollPassing = false
        humanDiceRolling = false
        remoteRollEpoch += 1
        remoteRollFailed = false
        remoteTurnTarget = nil
        remoteDriverRunning = false
        isShowingRemoteTurn = false
    }

    /// Reset to a fresh game, current player rolling first. Interrupts any
    /// pending AI turn: the animation task is cancelled and the epoch bumped so
    /// a still-running search cannot apply a stale move to the fresh board.
    public func newGame(startingPlayer: Color = .black) {
        stopTurnInFlight()
        pendingRoll = nil
        restoreRollOnStart = false
        // Same handicap (its final values if it was adjusted, #236), fresh tokens (#148).
        let next = record.handicap?.forNextGame
        let setup = next?.isActive == true ? next : nil
        let starter = setup?.forcedStarter ?? startingPlayer
        if handicap != nil {
            discardPendingHandicapRoll()
            clearHint()
            lastComputerReroll = nil
            handicap = setup.map(HandicapGameState.init(setup:))
        }
        record.setUpInitialPosition(on: game.board)
        game.dice.set(1, 1)
        game.setPlayer(starter)
        record = GameRecord(startingPlayer: starter, aiColor: record.aiColor,
                            variantID: record.variantID, handicap: setup,
                            aiLevel: record.aiLevel)
        legalMoves = []
        moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
        clearSelection()
        selectableSources = []
        winProbability = 0.5
        undoHistory = []
        diceReplays = []
        phase = .awaitingRoll
        maybeStartAITurn()
        maybeAutoRoll()
    }

    // ── Internal transitions ──────────────────────────────────────────────────

    private func beginTurn() {
        if handicap != nil { clearHint() }
        legalMoves = game.variant.legalMoves(on: game.board, color: game.currentPlayer, dice: game.dice)

        guard !legalMoves.isEmpty else {
            // Forced pass: no legal moves, advance the turn.
            moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
            if autoRoll {
                // Pause 0.5 s so the player can see the rolled dice before the
                // turn passes automatically. `autoRollPassing` blocks a concurrent
                // manual tap-to-roll during this window.
                autoRollPassing = true
                let mover = game.currentPlayer
                autoRollTask = Task { @MainActor [weak self] in
                    await GameSession.sleep(0.5)
                    guard let self, !Task.isCancelled else { return }
                    self.autoRollPassing = false
                    self.recordTurn(mover: mover, move: nil)
                    self.finishTurn()
                }
            } else {
                recordTurn(mover: game.currentPlayer, move: nil)
                finishTurn()
            }
            return
        }

        moveBuilder = MoveBuilder(legalMoves: legalMoves, board: game.board,
                                  die1: game.dice.die1.value, die2: game.dice.die2.value)
        clearSelection()
        refreshSources()
    }

    private func refreshSources() {
        selectableSources = moveBuilder.selectableSourcePoints
        phase = .picking
        refreshEvaluation()
    }

    /// Re-score the live board from the current player's view and publish it as
    /// WHITE's win probability, keeping the overlay live on the human's turn (after
    /// a roll, a committed half-move, or an undo). No-op without a model, so the
    /// random fallback leaves `winProbability` at its 0.5 default. The AI's turn is
    /// covered separately by `applyAIMove`.
    private func refreshEvaluation() {
        guard let agent,
              let v = try? agent.winProbability(game.board, color: currentPlayer) else { return }
        winProbability = currentPlayer.isWhite ? Double(v) : 1 - Double(v)
    }

    private func clearSelection() {
        selectedPoint = nil
        validTargets = []
        routeChoice = nil
    }

    /// Advance the turn (or end the game). Call `recordPly` first so the mover
    /// and dice are captured before `switchTurn` hands the turn to the opponent.
    private func finishTurn() {
        clearSelection()
        selectableSources = []

        if game.isOver() {
            let (winner, points) = recordOutcome()
            endFinishing()
            phase = .gameOver(winner: winner)
            if let winner { onGameOver?(winner) }
            onGameFinished?(winner, points)
            return
        }

        game.switchTurn()
        phase = .awaitingRoll
        maybeStartAITurn()
        maybeAutoRoll()
    }

    /// Write the finished game's result into `record` (winner, draw flag, and —
    /// for variants with 2-point wins — the points) and return it.
    @discardableResult
    private func recordOutcome() -> (winner: Color?, points: Int) {
        let result = game.outcome()
        record.outcome = result.winner
        record.isDraw = result.winner == nil
        if game.variant.maxPoints > 1 { record.points = result.points }
        return result
    }

    // ── Decision-point undo ──────────────────────────────────────────────────

    /// Undo is offered only while it's the human's move or between turns — never
    /// mid-AI-think, mid-animation, or once the game is over.
    private var isUndoablePhase: Bool {
        if preparingDice || hintPending { return false }   // only in handicap games (#148)
        switch phase {
        case .awaitingRoll, .picking, .moving: return true
        case .aiThinking, .animating, .gameOver: return false
        }
    }

    /// True when a half-move can be peeled back (something has been built this turn).
    /// False while a drill attempt is held (#114): its half-moves stay built but were
    /// already submitted.
    public var canUndo: Bool {
        isUndoablePhase && heldAttempt == nil && !moveBuilder.built.isEmpty
    }

    /// True when stepping back a whole decision is available (independent of any
    /// in-progress half-move build).
    public var canUndoLastDecision: Bool {
        isUndoablePhase && lastDecisionIndex() != nil
    }

    /// Index of the ply to rewind to: the most recent real move (not a pass) made by
    /// the side that gets to re-decide. With an AI that's the human; in a
    /// human-vs-human session it's simply the last move played. Passes are skipped
    /// because they were never a real choice — undo lands on the prior decision.
    private func lastDecisionIndex() -> Int? {
        let undoColor = aiColor?.opponent
        var i = undoHistory.count - 1
        while i >= 0 {
            let entry = undoHistory[i]
            if entry.move != nil, undoColor == nil || entry.mover == undoColor {
                return i
            }
            i -= 1
        }
        return nil
    }

    /// Step back to the previous decision point: pop every ply from the target
    /// forward (reversing each on the board), restore that ply's player and dice, and
    /// re-enter the human's turn so the same position can be re-decided. No-op when
    /// there's nothing to rewind.
    public func undoLastDecision() {
        guard isUndoablePhase, let target = lastDecisionIndex() else { return }
        // A reroll still tumbling (#148) must not land on the rewound position.
        if handicap != nil { discardPendingHandicapRoll(); humanDiceRolling = false }

        // Discard any half-moves built this turn but not yet recorded.
        for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }

        let restoredColor = undoHistory[target].mover
        let (d1, d2) = undoHistory[target].dice

        // Collect dice for the plies being removed so re-plays reproduce the same
        // rolls. Start from target+1 (target's dice are restored directly below);
        // append the current in-progress roll last if already rolled this turn.
        var toReplay: [(Int, Int)] = []
        for i in (target + 1)..<undoHistory.count { toReplay.append(undoHistory[i].dice) }
        if phase == .picking || phase == .moving {
            toReplay.append((game.dice.die1.value, game.dice.die2.value))
        }
        diceReplays = toReplay + diceReplays

        while undoHistory.count > target {
            let popped = undoHistory.removeLast()
            if let move = popped.move { game.variant.undo(move, on: game.board) }
        }
        // Keep record.plies in sync with undoHistory (both track one entry per turn).
        record.plies = Array(record.plies.prefix(target))

        game.setPlayer(restoredColor)
        game.dice.set(d1, d2)
        markRolled()
        // The target was a real move, so the restored position has legal moves —
        // `beginTurn` lands in `picking` rather than auto-passing.
        beginTurn()
    }

    // ── AI turn ────────────────────────────────────────────────────────────────

    private func maybeStartAITurn() {
        guard isAITurn, phase == .awaitingRoll else { return }
        takeAITurn()
    }

    /// Fire the human's roll automatically (#116). No-op when auto-roll is off,
    /// when the AI owns the turn or outside `.awaitingRoll`.
    /// With animation on: pre-rolls (so the engine has the values), raises
    /// `humanDiceRolling` (the view masks faces like the AI tumble), waits out
    /// `aiDiceRollDuration`, then lowers the flag and calls `beginTurn`.
    /// With animation off: goes straight to `roll()`.
    private func maybeAutoRoll() {
        guard autoRoll, !isAITurn, phase == .awaitingRoll else { return }
        if remoteRoller != nil { roll(); return }   // the server's dice tumble the same way (#286)
        let rollDuration = animationTimings.aiDiceRollDuration
        autoRollTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            if rollDuration > 0 {
                if self.currentRollIsWeighted {
                    guard await self.finishHandicappedRoll(self.startHandicappedRoll()) else { return }
                } else {
                    self.rollDice()
                }
                self.humanDiceRolling = true
                await GameSession.sleep(rollDuration)
                guard !Task.isCancelled else {
                    self.humanDiceRolling = false
                    return
                }
                self.humanDiceRolling = false
                self.beginTurn()
            } else {
                self.roll()
            }
        }
    }

    /// Roll for the AI, then either play a random move (no model) or compute the
    /// best move off the main actor and apply it back on the main actor.
    ///
    /// With `animationTimings.isAnimated` (#93) the turn is additionally
    /// *presented*: the dice tumble for `aiDiceRollDuration` (concurrently with
    /// the search, which already knows the values), then `animateAITurn` replays
    /// the chosen half-moves one at a time. With `.off` everything below is
    /// synchronous exactly as before.
    private func takeAITurn() {
        if isFinishing { applyFinishPacing() }
        if handicap != nil, currentRollIsWeighted || computerMayReroll {
            takeHandicappedAITurn()
            return
        }
        rollDice()
        playAITurn(animateDiceRoll: true)
    }

    /// Continue the AI's turn with the dice already on the board: generate legal
    /// moves and either pass, play randomly (no model), or search off the main
    /// actor, then present the result. `animateDiceRoll` is true for a normal
    /// secret roll (tumble + masked reveal, #93) and false when resuming a restored
    /// pending roll (#171) — those dice are already shown, so we skip straight to
    /// the move animation.
    private func playAITurn(animateDiceRoll: Bool) {
        legalMoves = game.variant.legalMoves(on: game.board, color: game.currentPlayer, dice: game.dice)

        let timings = animationTimings
        let epoch = aiTurnEpoch
        let diceRollStarted = Date()
        let rollDuration = animateDiceRoll ? timings.aiDiceRollDuration : 0
        if timings.isAnimated { aiDiceRolling = rollDuration > 0 }

        guard !legalMoves.isEmpty else {
            moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
            guard timings.isAnimated else {
                recordTurn(mover: game.currentPlayer, move: nil)
                finishTurn()
                return
            }
            // Forced pass: still show the roll the AI could not play.
            animateAITurn(move: nil, score: nil, diceRollStarted: diceRollStarted,
                          rollDuration: rollDuration, epoch: epoch)
            return
        }
        moveBuilder = MoveBuilder(legalMoves: legalMoves, board: game.board,
                                  die1: game.dice.die1.value, die2: game.dice.die2.value)

        guard let agent else {
            // No model available — fall back to a random legal move.
            let move = legalMoves.randomElement()!
            guard timings.isAnimated else {
                applyAIMove(move, score: nil)
                return
            }
            animateAITurn(move: move, score: nil, diceRollStarted: diceRollStarted,
                          rollDuration: rollDuration, epoch: epoch)
            return
        }

        phase = .aiThinking
        let liveMoves = legalMoves
        let color = game.currentPlayer
        // Finishing (#350): full strength, except in the instant phase (skipped / out of time) where
        // a 1-ply search keeps the rest of the game to a few seconds.
        let search = isFinishing ? (finishInstant ? FinishPacing.instantSearch : SearchConfig.standard) : searchConfig
        // Run the multi-ply search OFF the main actor so the UI stays responsive
        // while the AI thinks. It scores an *isolated copy* of the board (rebuilt
        // from a stack snapshot) rather than `game.board`: the main actor keeps
        // reading/scoring the live board (UI render, debug overlay), and the search
        // applies/undoes thousands of times — sharing one board across the two would
        // interleave the unbalanced pop/push and corrupt the checker counts. Move
        // generation is deterministic, so the copy's move list matches `liveMoves`
        // index-for-index; the search returns the chosen index, which we map back to
        // the live move on the main actor.
        let config = game.board.config
        let stacks = game.board.captureStacks()
        let d1 = game.dice.die1.value
        let d2 = game.dice.die2.value
        Task.detached { [weak self] in
            let copyBoard = GameBoard(config: config)
            copyBoard.restoreStacks(stacks)
            let dice = Dice(numberOfSides: config.dieSides)
            dice.set(d1, d2)
            let copyMoves = config.variant.legalMoves(on: copyBoard, color: color, dice: dice)

            // try? — a Core ML failure yields nil and a random fallback.
            let result = try? agent.getBestMove(
                copyBoard, copyMoves, color: color,
                timeBudget: search.timeBudget,
                beamThreshold: search.beamThreshold,
                relativeCutoff: search.relativeCutoff,
                maxBranch: search.maxBranch,
                maxDepth: search.maxDepth,
                rootSoftBudget: search.rootSoftBudget,
                minRootBranches: search.minRootBranches,
                maxRootBranches: search.maxRootBranches,
                selectionNoise: search.selectionNoise
            )
            let chosenIndex = result?.index
            let chosenScore = result?.score

            await MainActor.run { [weak self] in
                guard let self, self.aiTurnEpoch == epoch else { return }
                let chosen: Move
                if let chosenIndex, chosenIndex < liveMoves.count {
                    chosen = liveMoves[chosenIndex]
                } else {
                    chosen = liveMoves.randomElement()!
                }
                if self.animationTimings.isAnimated {
                    self.animateAITurn(move: chosen, score: chosenScore,
                                       diceRollStarted: diceRollStarted,
                                       rollDuration: rollDuration, epoch: epoch)
                } else {
                    self.applyAIMove(chosen, score: chosenScore)
                }
            }
        }
    }

    private func applyAIMove(_ move: Move, score: Float?) {
        let mover = game.currentPlayer
        game.variant.apply(move, on: game.board)
        recordTurn(mover: mover, move: move)
        if let score {
            // `score` is the win probability for the side that just moved.
            winProbability = (mover == .white) ? Double(score) : 1 - Double(score)
        }
        finishTurn()
    }

    /// How long the settled dice of a forced pass stay on screen before the
    /// turn passes, so the player registers the roll the AI could not play.
    /// Scales down with the configured timings so near-zero test timings keep
    /// the whole animated turn near-instant; 0.45 s at the standard timings.
    private var passBeat: TimeInterval {
        min(0.45, 2 * max(animationTimings.aiDiceRollDuration,
                          animationTimings.aiMoveAnimationDuration))
    }

    /// Replay the AI's already-chosen turn visually (#93): wait out the rest of
    /// the dice tumble, then for each half-move publish it as in flight, wait
    /// its flight time, and only then land it on the board — so every
    /// intermediate position (all four hops of a Pasch included) is visible.
    /// Recording and `finishTurn` happen after the last hop lands, keeping the
    /// usual ordering guarantees; phase guards block human input throughout.
    /// `move == nil` is a forced pass (dice settle, short beat, turn passes).
    /// `rollDuration` is the dice-tumble window to wait out before the move (the
    /// configured duration for a secret roll, 0 for a restored roll where the dice
    /// are already on screen, #171).
    private func animateAITurn(move: Move?, score: Float?,
                               diceRollStarted: Date,
                               rollDuration: TimeInterval, epoch: Int,
                               alreadyApplied: Int = 0) {
        phase = .animating
        let timings = animationTimings
        let beat = passBeat
        let mover = game.currentPlayer
        aiAnimationTask = Task { @MainActor [weak self] in
            // Re-validate after every suspension: the session may be gone, the
            // task cancelled, or a new game started (epoch bumped) meanwhile.
            @MainActor func live() -> GameSession? {
                guard let self, !Task.isCancelled, self.aiTurnEpoch == epoch else { return nil }
                return self
            }

            // The search ran concurrently with the tumble — sleep only the rest.
            let elapsed = Date().timeIntervalSince(diceRollStarted)
            await Self.sleep(rollDuration - elapsed)
            guard let settled = live() else { return }
            settled.aiDiceRolling = false

            guard let move else {
                await Self.sleep(beat)
                guard let s = live() else { return }
                s.recordTurn(mover: mover, move: nil)
                s.finishTurn()
                return
            }

            // `alreadyApplied` (#269): the first hops are on the board already (the
            // opponent's live-turn preview showed them), so only the rest fly.
            for (i, hop) in move.halfMoves.enumerated() where i >= alreadyApplied {
                guard let s = live() else { return }
                s.aiHopInFlight = AIAnimatedHop(id: i,
                                                from: hop.from.position,
                                                to: hop.to.position,
                                                color: mover,
                                                duration: timings.aiMoveAnimationDuration,
                                                start: s.takeDroppedHand(fromSource: hop.from.position))
                await Self.sleep(timings.aiMoveAnimationDuration)
                guard let landed = live() else { return }
                landed.game.variant.applyHalfMove(hop, on: landed.game.board)
                landed.moveBuilder.commit(halfMove: hop)
                landed.aiHopInFlight = nil
            }

            guard let s = live() else { return }
            // Fresh builder so the finished turn leaves no built half-moves
            // behind (a stale `built` would re-enable the within-turn Undo).
            s.moveBuilder = MoveBuilder(legalMoves: [], board: s.game.board)
            if let score {
                s.winProbability = (mover == .white) ? Double(score) : 1 - Double(score)
            }
            s.recordTurn(mover: mover, move: move)
            s.finishTurn()
        }
    }

    /// Sleep helper for the animation driver; a non-positive duration returns
    /// immediately, so zeroed timings degrade to back-to-back publishes.
    private static func sleep(_ seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // ── Handicap (#148, tier 1) ─────────────────────────────────────────────────
    // Only reached when `handicap != nil`.

    /// Whether the side on move rolls weighted dice: either side holds weighted dice (#271:
    /// the favoured side's own rolls lean its way, its opponent's rolls are bent the mirrored
    /// way). False when the dice are fair (no handicap, weighted dice off on both sides, no
    /// evaluator, or an undo replay queued — replays reproduce the recorded dice exactly).
    private var currentRollIsWeighted: Bool {
        guard let handicap, handicapAgent != nil, diceReplays.isEmpty else { return false }
        return handicap.setup.hasWeightedDice
    }

    /// This turn's tilt β_t for `color` from its 21 roll values (#261: per turn, by the
    /// weighted-dice mode; #271: its own bend plus the opponent's mirrored one; 0 = fair).
    /// The draw and the computer's reroll rule both read it, so they see the same
    /// distribution.
    private func handicapBeta(for color: Color, values: [Float]?) -> Double {
        guard let values, let setup = handicap?.setup, setup.hasWeightedDice else { return 0 }
        return HandicapDice.rollBeta(values: values, roller: color, setup: setup,
                                     maxPoints: game.variant.maxPoints)
    }

    /// The computer on move has rerolls left (and a net to decide with).
    private var computerMayReroll: Bool {
        guard let handicap, handicapAgent != nil, isAITurn, diceReplays.isEmpty else { return false }
        return handicap.rerollsLeft[currentPlayer] > 0
    }

    /// The side on move is a human (vs the computer: the human; two players: both).
    private var isHumanTurn: Bool { aiColor == nil || currentPlayer != aiColor }

    /// Whether the human on move may reroll now: a handicap game, rerolls left, their
    /// own turn with the dice rolled (anything built this turn is taken back first).
    public var canReroll: Bool {
        guard let handicap, onMoveAttempt == nil, isHumanTurn, !preparingDice, !hintPending,
              phase == .picking || phase == .moving else { return false }
        return handicap.rerollsLeft[currentPlayer] > 0
    }

    /// Rerolls left for `color` (0 outside handicap games).
    public func rerollsLeft(_ color: Color) -> Int { handicap?.rerollsLeft[color] ?? 0 }
    /// Hints left for `color` (0 outside handicap games).
    public func hintsLeft(_ color: Color) -> Int { handicap?.hintsLeft[color] ?? 0 }

    /// Whether `color` is played by a human here (vs the computer: the human; two players:
    /// both). Hints are only ever for a human side.
    public func isHumanSide(_ color: Color) -> Bool { aiColor == nil || color != aiColor }

    /// Change the adjustable handicap items for `color` during the game (#236): the
    /// weighted dice (#261: mode + level, clamped), the rerolls left and the
    /// hints left (a human side only). Head start, moves first and the tier-2 rules never
    /// change mid-game — replays and the review rebuild the game from them.
    ///
    /// Takes effect from the **next** roll: every roll (the human's, auto-roll, the
    /// computer's and its reroll decisions) reads the live setup when it is drawn; a roll
    /// already being rated keeps going and draws with the dice in force when it lands. A new
    /// rerolls / hints count is both the tokens left this game and the per-game allowance
    /// the next games of a best-of-three start with. Marks the setup `adjusted` (and
    /// `alteredDiceEarlier` when the dice were not fair before the change), mirrored into
    /// `record.handicap` so the save, the game log, My Record and the review's fair-dice
    /// note see the final setup. No-op outside a handicap game, after it ended, or when
    /// nothing changes.
    public func adjustHandicap(for color: Color, weightedDice: WeightedDice? = nil,
                               rerollsLeft: Int? = nil, hintsLeft: Int? = nil) {
        guard var state = handicap, !isTerminal else { return }
        let before = state
        var items = state.setup[color]
        if let dice = weightedDice { items.weightedDice = dice.clamped }
        if let n = rerollsLeft {
            let n = min(max(n, 0), HandicapSetup.maxRerolls)
            items.rerolls = n
            state.rerollsLeft[color] = n
        }
        if let n = hintsLeft, isHumanSide(color) {
            let n = min(max(n, 0), HandicapSetup.maxHints)
            items.hints = n
            state.hintsLeft[color] = n
        }
        let diceWereAltered = state.setup.altersDice
        state.setup[color] = items
        guard state != before else { return }
        state.setup.adjusted = true
        state.setup.alteredDiceEarlier = state.setup.alteredDiceEarlier || diceWereAltered
        handicap = state
        record.handicap = state.setup
    }

    /// The online shared slider (#272): `favouring` holds `dice` (its mirrored bend,
    /// #271, reaches the opponent's rolls too), the other side holds none; `nil` or an
    /// off level = fair dice for both. Unlike `adjustHandicap` it also works in a game
    /// that started without a handicap — it creates the state (needs a `handicapAgent`
    /// to switch weighted dice on). From the next roll, exactly like `adjustHandicap`; a
    /// change after the first ply marks the setup `adjusted` (`alteredDiceEarlier` when
    /// the dice were already bent). No-op after the game ended or when nothing changes.
    public func setSharedWeightedDice(favouring color: Color?, dice: WeightedDice) {
        guard !isTerminal else { return }
        let dice = dice.clamped
        let on = color != nil && dice.isOn
        if handicap == nil && (!on || handicapAgent == nil) { return }
        var state = handicap ?? HandicapGameState(setup: HandicapSetup())
        let before = handicap
        let diceWereAltered = state.setup.altersDice
        for c in [Color.white, .black] {
            state.setup[c].weightedDice = (on && c == color) ? dice : .off
        }
        guard state != before else { return }
        if !record.plies.isEmpty {
            state.setup.adjusted = true
            state.setup.alteredDiceEarlier = state.setup.alteredDiceEarlier || diceWereAltered
        }
        handicap = state
        record.handicap = state.setup
    }

    /// Whether the human on move may ask for a hint now: hints left, a net to search
    /// with, their own turn with the dice rolled, and no hint already showing.
    public var canHint: Bool {
        guard let handicap, handicapAgent != nil, onMoveAttempt == nil, isHumanTurn,
              !preparingDice, !hintPending, hint == nil,
              phase == .picking || phase == .moving else { return false }
        return handicap.hintsLeft[currentPlayer] > 0
    }

    /// Spend a reroll (#148): take back anything built this turn and roll again —
    /// weighted when this side has weighted dice, fair otherwise.
    public func reroll() {
        guard canReroll else { return }
        takeBackBuiltMove()
        clearHint()
        selectableSources = []
        legalMoves = []
        handicap?.rerollsLeft[currentPlayer] -= 1
        phase = .awaitingRoll
        let tumble = animationTimings.aiDiceRollDuration
        if !currentRollIsWeighted && tumble <= 0 {
            drawHandicapRoll(values: nil)
            beginTurn()
            return
        }
        // Weighted dice rate the rolls off the main actor first; with animation on, the new
        // dice then tumble like an auto-roll (`humanDiceRolling`) before the turn resumes.
        let weighted = currentRollIsWeighted
        let pending: Int
        if weighted {
            pending = startHandicappedRoll()
        } else {
            pending = handicapEpoch
            drawHandicapRoll(values: nil)
            humanDiceRolling = true
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if weighted {
                guard await self.finishHandicappedRoll(pending) else { return }
            }
            if tumble > 0 {
                self.humanDiceRolling = true
                await GameSession.sleep(tumble)
                self.humanDiceRolling = false
                guard self.handicapEpoch == pending, !Task.isCancelled else { return }
            }
            self.beginTurn()
        }
    }

    /// Spend a hint (#148): search the turn's position at full strength (2-ply, the
    /// level-8 computer) off the main actor and publish the best move in `hint`
    /// without playing it. Anything built this turn is taken back first, since the hint
    /// is for the whole roll. The hint is only charged once it arrives; if the turn
    /// moves on first, it is dropped and not charged.
    public func requestHint() {
        guard canHint, let agent = handicapAgent else { return }
        if !moveBuilder.built.isEmpty {
            takeBackBuiltMove()
            refreshSources()
        }
        hintPending = true
        let epoch = hintEpoch
        let color = game.currentPlayer
        let config = game.board.config
        let stacks = game.board.captureStacks()
        let d1 = game.dice.die1.value
        let d2 = game.dice.die2.value
        let search = SearchConfig.standard
        Task.detached(priority: .userInitiated) { [weak self] in
            let board = GameBoard(config: config)
            board.restoreStacks(stacks)
            let dice = Dice(numberOfSides: config.dieSides)
            dice.set(d1, d2)
            let moves = config.variant.legalMoves(on: board, color: color, dice: dice)
            let best = try? agent.getBestMove(
                board, moves, color: color, timeBudget: search.timeBudget,
                beamThreshold: search.beamThreshold, relativeCutoff: search.relativeCutoff,
                maxBranch: search.maxBranch, maxDepth: search.maxDepth,
                rootSoftBudget: search.rootSoftBudget, minRootBranches: search.minRootBranches,
                maxRootBranches: search.maxRootBranches)
            let pairs = best?.move.halfMoves.map { [$0.from.position, $0.to.position] }
            await MainActor.run { [weak self] in
                guard let self, self.hintEpoch == epoch else { return }
                self.hintPending = false
                guard let pairs, !pairs.isEmpty else { return }
                self.hint = pairs
                // Never below zero: the count may have been set to 0 while it computed (#236).
                if let left = self.handicap?.hintsLeft[color] {
                    self.handicap?.hintsLeft[color] = max(left - 1, 0)
                }
            }
        }
    }

    /// Await a pending hint (tests).
    func awaitHintForTesting() async {
        while hintPending { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// Stand the session at the start of a turn whose roll was restored from a save
    /// (#171) — what `resume` does — so tests can exercise `start()` on a custom board.
    func restorePendingRollForTesting(_ roll: PendingRoll) {
        game.dice.set(roll.die1, roll.die2)
        pendingRoll = roll
        restoreRollOnStart = true
    }

    /// Await a pending weighted roll (tests).
    func awaitDiceForTesting() async {
        while preparingDice { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// Drop any shown or pending hint (a pending one is then never charged).
    private func clearHint() {
        hintEpoch += 1
        hint = nil
        hintPending = false
    }

    /// Undo every half-move built this turn (reroll / hint start from the full roll).
    private func takeBackBuiltMove() {
        for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        moveBuilder = MoveBuilder(legalMoves: legalMoves, board: game.board,
                                  die1: game.dice.die1.value, die2: game.dice.die2.value)
        clearSelection()
    }

    /// Discard a weighted roll still being prepared.
    private func discardPendingHandicapRoll() {
        handicapEpoch += 1
        preparingDice = false
    }

    /// Rate the side on move's 21 rolls with the net, off the main actor (an isolated
    /// board copy, as the AI search does). `nil` without an evaluator or on a Core ML
    /// failure (the roll is then fair).
    private func computeRollValues() async -> [Float]? {
        guard let agent = handicapAgent else { return nil }
        let color = game.currentPlayer
        let config = game.board.config
        let stacks = game.board.captureStacks()
        return await Task.detached(priority: .userInitiated) {
            let board = GameBoard(config: config)
            board.restoreStacks(stacks)
            return try? HandicapDice.rollValues(agent: agent, board: board, color: color)
        }.value
    }

    /// Online: may this device roll the **opponent's** first roll of the game? Either player
    /// starts a game (the server draws it as the starter's roll, both see it). The caller
    /// (the online view) knows it is the opponent's turn; this checks the session's side.
    public var canRollForRemoteMover: Bool {
        remoteRoller != nil && aiColor == nil && onMoveAttempt == nil
            && phase == .awaitingRoll && record.plies.isEmpty
            && !humanDiceRolling && !isShowingRemoteTurn && !preparingDice
    }

    /// Roll the opponent's first roll of the game (`canRollForRemoteMover`): the same server
    /// roll and tumble as a local roll, but the dice then show as the opponent's turn
    /// (`showRemoteTurn`, no moves yet) — the opponent's live turn takes it from there.
    public func rollForRemoteMover() {
        guard canRollForRemoteMover else { return }
        startRemoteRoll(forRemoteMover: true)
    }

    /// Ask the server for this turn's dice (#286): the tumble starts at once and the dice
    /// are revealed when the answer is in and the usual tumble time has passed, then the
    /// turn begins as after any roll. The roll is stamped with the server's bend. A late
    /// answer for a turn that moved on is dropped; a failure leaves `.awaitingRoll`.
    /// `forRemoteMover`: the waiting device rolled the opponent's opening — show, don't play.
    private func startRemoteRoll(forRemoteMover: Bool = false) {
        guard let roller = remoteRoller else { return }
        remoteRollEpoch += 1
        let epoch = remoteRollEpoch
        let plyIndex = record.plies.count
        let player = currentPlayer
        let tumble = animationTimings.aiDiceRollDuration
        let started = Date()
        remoteRollFailed = false
        humanDiceRolling = true
        let request = RemoteRollRequest(plyIndex: plyIndex, player: player, rollValues: { [weak self] in
            guard let self else { return nil }
            return await self.computeRollValues()
        })
        Task { @MainActor [weak self] in
            let result: Result<RemoteRoll, Error>
            do { result = .success(try await roller(request)) } catch { result = .failure(error) }
            guard let self, self.remoteRollEpoch == epoch else { return }
            if case .success = result {
                let left = tumble - Date().timeIntervalSince(started)
                if left > 0 { await GameSession.sleep(left) }
                guard self.remoteRollEpoch == epoch else { return }
            }
            self.humanDiceRolling = false
            guard self.phase == .awaitingRoll, self.record.plies.count == plyIndex,
                  self.currentPlayer == player else { return }
            switch result {
            case .success(let roll) where forRemoteMover:
                // Not shown yet by the opponent's own live turn: show the dice it starts with.
                if !self.isShowingRemoteTurn {
                    self.remoteRevealAlreadyTumbled = true
                    if !self.showRemoteTurn(plyIndex: plyIndex, die1: roll.die1, die2: roll.die2, halfMoves: []) {
                        self.remoteRevealAlreadyTumbled = false
                    }
                }
            case .success(let roll) where (1...6).contains(roll.die1) && (1...6).contains(roll.die2):
                self.game.dice.set(roll.die1, roll.die2)
                self.rollWeighting = roll.weighted
                self.markRolled()
                self.beginTurn()
            default:
                self.remoteRollFailed = true
            }
        }
    }

    /// Await a pending server roll (tests).
    func awaitRemoteRollForTesting() async {
        for _ in 0..<2000 where humanDiceRolling && remoteRoller != nil {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// Mark a weighted roll as being prepared (synchronously, so `preparingDice` blocks
    /// input at once) and return its epoch for `finishHandicappedRoll`.
    private func startHandicappedRoll() -> Int {
        preparingDice = true
        return handicapEpoch
    }

    /// Rate the rolls and draw a weighted roll for the side on move. Returns `false`
    /// when the roll went stale meanwhile (new game, scripted dice): nothing is set.
    private func finishHandicappedRoll(_ epoch: Int) async -> Bool {
        let values = await computeRollValues()
        guard handicapEpoch == epoch else { return false }
        preparingDice = false
        guard !Task.isCancelled else { return false }
        drawHandicapRoll(values: values)
        return true
    }

    /// Draw the side on move's dice from its handicap distribution — tilted by this
    /// turn's β_t when `values` are known, fair otherwise — with `handicapUniform`, and
    /// publish them as the pending roll.
    private func drawHandicapRoll(values: [Float]?) {
        let beta = handicapBeta(for: currentPlayer, values: values)
        let (d1, d2) = HandicapDice.weightedFaces(u1: handicapUniform(), u2: handicapUniform(),
                                                  values: values, beta: beta)
        game.dice.set(d1, d2)
        // The bend in force when the roll was drawn (no values = the net failed: fair).
        rollWeighting = values == nil ? nil : handicap?.setup.whiteWeightedLevel
        markRolled()
    }

    /// The computer's turn in a handicap game whose dice need the net: rate the rolls,
    /// draw (weighted or fair), apply the reroll rule while rerolls remain
    /// (`HandicapDice.shouldReroll`, the harness policy), then play as usual.
    private func takeHandicappedAITurn() {
        lastComputerReroll = nil
        phase = .aiThinking
        let epoch = handicapEpoch
        let turnEpoch = aiTurnEpoch
        preparingDice = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let values = await self.computeRollValues()
            guard self.handicapEpoch == epoch, self.aiTurnEpoch == turnEpoch else { return }
            self.preparingDice = false
            self.drawHandicapRoll(values: values)
            self.applyComputerRerolls(values: values)
            self.playAITurn(animateDiceRoll: true)
        }
    }

    /// The harness reroll rule for the computer on move, on the dice already set: reroll
    /// while tokens remain and the roll is worth less than a fresh one (minus the margin).
    /// Returns whether it rerolled.
    @discardableResult
    private func applyComputerRerolls(values: [Float]?) -> Bool {
        guard let values else { return false }
        let mover = currentPlayer
        let beta = handicapBeta(for: mover, values: values)
        var rerolled = false
        while rerollsLeft(mover) > 0,
              HandicapDice.shouldReroll(values: values, d1: game.dice.die1.value,
                                        d2: game.dice.die2.value, beta: beta) {
            handicap?.rerollsLeft[mover] -= 1
            lastComputerReroll = mover
            rerolled = true
            drawHandicapRoll(values: values)
        }
        return rerolled
    }

    /// A restored mid-turn roll for the computer (#171) in a handicap game: make the same
    /// reroll decision a live roll gets, then play (tumbling only if the dice changed).
    private func resumeHandicappedAIRoll() {
        lastComputerReroll = nil
        phase = .aiThinking
        let epoch = handicapEpoch
        let turnEpoch = aiTurnEpoch
        preparingDice = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let values = await self.computeRollValues()
            guard self.handicapEpoch == epoch, self.aiTurnEpoch == turnEpoch else { return }
            self.preparingDice = false
            let rerolled = self.applyComputerRerolls(values: values)
            self.playAITurn(animateDiceRoll: rerolled)
        }
    }

    // ── Remote move (online multiplayer, #134) ──────────────────────────────────

    /// Apply a single ply received from a networked opponent (a Game Center
    /// turn-based match, #134). The session is a pure human-vs-human game
    /// (`aiColor == nil`); a remote move is structurally the AI move we already
    /// animate, so it funnels through the same presentation path — only the move's
    /// source differs (the wire, not a search).
    ///
    /// The ply carries its own dice (the active player rolled locally and broadcast
    /// them). We set those dice, regenerate the legal moves, and **validate by
    /// outcome**: the ply is legal iff applying it reaches the same board as some
    /// legal move for these dice. Outcome comparison (not half-move identity) is
    /// required because the same physical move is recorded differently depending on
    /// who composed it — a single-checker two-die move is stored *merged* (`1→9`) by
    /// the move generator but *unmerged* (`1→4,4→9`) when a human plays it through
    /// `MoveBuilder`; both replay to the identical position.
    ///
    /// Returns `false` without mutating the game when the ply is illegal, malformed,
    /// or arrives outside `.awaitingRoll` (a desync); the caller should then rebuild
    /// from the authoritative match log via `resume`. An empty `halfMoves` is a
    /// forced pass, legal only when there are no legal moves.
    ///
    /// **After a live-turn preview (#269).** If the board shows the opponent's turn in
    /// progress (`showRemoteTurn`), the preview is taken back first (synchronously, so
    /// nothing flickers), the ply is validated from the turn's start as usual, and —
    /// when it begins with the previewed half-moves on the same dice — those go
    /// straight back on the board and only the remaining hops animate. (A rejected ply
    /// leaves the board at the turn's start, ready for the caller's rebuild.)
    @discardableResult
    public func applyRemoteMove(_ ply: PlyRecord) -> Bool {
        let previewed = endRemoteTurnPreview()
        guard phase == .awaitingRoll else { return false }

        game.dice.set(ply.die1, ply.die2)
        rollWeighting = ply.weighted   // what the roller drew it with (#272)
        let mover = game.currentPlayer
        let legal = game.variant.legalMoves(on: game.board, color: mover, dice: game.dice)

        // Forced pass: legal only when the mover genuinely has no move.
        if ply.halfMoves.isEmpty {
            guard legal.isEmpty else { return false }
            moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
            if animationTimings.isAnimated {
                animateAITurn(move: nil, score: nil, diceRollStarted: Date(),
                              rollDuration: 0, epoch: aiTurnEpoch)
            } else {
                recordTurn(mover: mover, move: nil)
                finishTurn()
            }
            return true
        }

        guard let move = reconstructMove(ply, mover: mover),
              isLegalOutcome(move, among: legal) else { return false }

        moveBuilder = MoveBuilder(legalMoves: legal, board: game.board,
                                  die1: ply.die1, die2: ply.die2)
        if animationTimings.isAnimated {
            // Continue from the preview when the ply extends it on the same dice.
            var shown = 0
            if let previewed, previewed.die1 == ply.die1, previewed.die2 == ply.die2,
               !previewed.halfMoves.isEmpty,
               previewed.halfMoves.count <= ply.halfMoves.count,
               Array(ply.halfMoves.prefix(previewed.halfMoves.count)) == previewed.halfMoves {
                shown = previewed.halfMoves.count
                for hop in move.halfMoves.prefix(shown) {
                    game.variant.applyHalfMove(hop, on: game.board)
                    moveBuilder.commit(halfMove: hop)
                }
            }
            animateAITurn(move: move, score: nil, diceRollStarted: Date(),
                          rollDuration: 0, epoch: aiTurnEpoch, alreadyApplied: shown)
        } else {
            game.variant.apply(move, on: game.board)
            recordTurn(mover: mover, move: move)
            finishTurn()
        }
        return true
    }

    /// Rebuild a `Move` from a ply's `[from, to]` index pairs against the live board,
    /// or `nil` if any pair is malformed or out of range. The half-moves hold the
    /// board's live `Point` objects, so the move can be applied/animated directly.
    private func reconstructMove(_ ply: PlyRecord, mover: Color) -> Move? {
        let upper = game.board.boardSize + 1
        var halfMoves: [HalfMove] = []
        for pair in ply.halfMoves {
            guard pair.count == 2 else { return nil }
            let from = pair[0], to = pair[1]
            guard (0...upper).contains(from), (0...upper).contains(to) else { return nil }
            halfMoves.append(HalfMove(from: game.board.points[from],
                                      to: game.board.points[to],
                                      color: mover))
        }
        return halfMoves.isEmpty ? nil : Move(halfMoves)
    }

    /// Whether `move` reaches the same position as some legal move for the current
    /// dice. Board mutations are bracketed by capture/restore so the live board is
    /// left exactly as found regardless of which branch matches.
    private func isLegalOutcome(_ move: Move, among legal: [Move]) -> Bool {
        let before = game.board.captureSnapshot()
        game.variant.apply(move, on: game.board)
        let target = game.board.captureStacks()
        game.board.restore(before)

        for candidate in legal {
            game.variant.apply(candidate, on: game.board)
            let outcome = game.board.captureStacks()
            game.board.restore(before)
            if outcome == target { return true }
        }
        return false
    }

    // ── Live turn preview (online multiplayer, #269) ────────────────────────────

    /// Show a networked opponent's **turn in progress** read-only (#269): their roll and
    /// the half-moves they have played so far (`[from, to]` single-die hops in play
    /// order — what their `MoveBuilder` holds). Call again with every newer state; the
    /// board chases the latest one: the dice appear (a short tumble when animated), new
    /// hops fly in one at a time like the computer's, hops the opponent took back are
    /// undone, and different dice restart the preview from the turn's start.
    ///
    /// `plyIndex` is the ply the turn will become (`record.plies.count`); a state for any
    /// other ply is stale and ignored. Only in a human-vs-human session in
    /// `.awaitingRoll` (or already previewing). Purely presentational: `record` is never
    /// touched, so nothing is saved or sent; the finished ply still arrives through
    /// `applyRemoteMove`, which continues from the previewed position. A hop that is not
    /// legal here ends the preview at the last legal one (the board never corrupts).
    /// Returns whether the state was accepted.
    @discardableResult
    public func showRemoteTurn(plyIndex: Int, die1: Int, die2: Int, halfMoves: [[Int]]) -> Bool {
        // A shared-dice online game (#272) has a handicap state too; the preview never
        // rolls, so only a weighted roll being prepared here would be in the way.
        guard aiColor == nil, onMoveAttempt == nil, !preparingDice,
              plyIndex == record.plies.count,
              (1...6).contains(die1), (1...6).contains(die2),
              phase == .awaitingRoll || isShowingRemoteTurn else { return false }
        remoteTurnTarget = RemoteTurnTarget(plyIndex: plyIndex, die1: die1, die2: die2,
                                            halfMoves: halfMoves)
        driveRemoteTurn()
        return true
    }

    /// Take a live-turn preview back off the board (the opponent left, the match
    /// ended): the position returns to the turn's start in `.awaitingRoll`. No-op when
    /// nothing is previewed.
    public func clearRemoteTurn() {
        endRemoteTurnPreview()
        clearRemoteHand()
    }

    // ── Live hand (online real-time play, #280) ──────────────────────────────────

    /// The opponent's hand to draw now: only for the turn being shown (`plyIndex` =
    /// `record.plies.count`) while the game runs, and only on a slot of this board.
    public var visibleRemoteHand: RemoteHand? {
        guard let hand = remoteHand, hand.plyIndex == record.plies.count,
              !isTerminal, (0..<BoardLayout.slotCount).contains(hand.slot) else { return nil }
        return hand
    }

    /// Show the online opponent's hand (#280), the latest state each time. `slot == nil`
    /// empties it — except a dropped checker, which waits for its half-move (it then
    /// flies the rest of the way from where it was let go, `AIAnimatedHop.start`) or
    /// `droppedHandTimeout`. Only in a human-vs-human game; the caller (the online
    /// controller) passes only the opponent's hands for the turn on the board.
    public func showRemoteHand(_ hand: LocalHand, plyIndex: Int) {
        guard aiColor == nil, onMoveAttempt == nil, plyIndex == record.plies.count else { return }
        guard let slot = hand.slot, (0..<BoardLayout.slotCount).contains(slot) else {
            if remoteHand?.dropped != true { clearRemoteHand() }
            return
        }
        let next = RemoteHand(slot: slot, location: hand.location, dropped: hand.dropped,
                              plyIndex: plyIndex)
        guard next != remoteHand else { return }
        droppedHandTimeout?.cancel()
        droppedHandTimeout = nil
        remoteHand = next
        if hand.dropped {
            let wait = droppedHandWait
            droppedHandTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self, !Task.isCancelled, self.remoteHand == next else { return }
                self.remoteHand = nil
            }
        }
    }

    /// Put the opponent's hand away (the turn ended, the match closed).
    public func clearRemoteHand() {
        droppedHandTimeout?.cancel()
        droppedHandTimeout = nil
        if remoteHand != nil { remoteHand = nil }
    }

    /// A dropped checker taken off the opponent's hand by the hop that moves it: the
    /// spot it was let go at, or `nil` when the hand held no dropped checker there.
    private func takeDroppedHand(fromSource position: Int) -> HandPoint? {
        guard let hand = remoteHand, hand.dropped,
              hand.slot == BoardLayout.displaySlot(forSource: position, variant: game.variant,
                                                   boardSize: game.board.boardSize)
        else { return nil }
        let spot = hand.location
        clearRemoteHand()
        return spot
    }

    /// The board view reports the local player's hand (#280): the checker picked by a
    /// tap or a drag, the finger while dragging, a drop on a legal target. Relayed to
    /// `onLocalHand` while a human may move here (picking / moving); repeats are not.
    public func reportLocalHand(_ hand: LocalHand) {
        guard let onLocalHand else { return }
        let next = (phase == .picking || phase == .moving) ? hand : .empty
        // An emptied hand after a drop: the drop already said what happens next.
        if next.slot == nil, lastLocalHand.dropped { lastLocalHand = next; return }
        guard next != lastLocalHand else { return }
        lastLocalHand = next
        onLocalHand(next)
    }

    /// The previewed half-moves on the board now (`[from, to]` pairs), empty when none.
    public var remoteTurnHalfMoves: [[Int]] {
        isShowingRemoteTurn ? moveBuilder.built.map { [$0.from.position, $0.to.position] } : []
    }

    /// Stop the preview driver (also one queued but not yet started) and undo every
    /// previewed hop: back to `.awaitingRoll` at the turn's start. Returns what had been
    /// shown (dice + hops on the board), or `nil` when the board showed nothing yet.
    @discardableResult
    private func endRemoteTurnPreview() -> RemoteTurnTarget? {
        guard isShowingRemoteTurn || remoteDriverRunning || remoteTurnTarget != nil else { return nil }
        let wasShowing = isShowingRemoteTurn
        let shown = RemoteTurnTarget(plyIndex: record.plies.count,
                                     die1: game.dice.die1.value, die2: game.dice.die2.value,
                                     halfMoves: remoteTurnHalfMoves)
        aiTurnEpoch += 1
        aiAnimationTask?.cancel()
        aiAnimationTask = nil
        aiHopInFlight = nil
        aiDiceRolling = false
        remoteDriverRunning = false
        remoteTurnTarget = nil
        remoteRevealAlreadyTumbled = false
        guard wasShowing else { return nil }
        // Only previewed hops are in the builder while showing (the reveal made it fresh).
        for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
        moveBuilder = MoveBuilder(legalMoves: [], board: game.board)
        legalMoves = []
        isShowingRemoteTurn = false
        phase = .awaitingRoll
        return shown
    }

    /// One step of the preview towards `remoteTurnTarget`.
    private enum RemoteTurnStep {
        case reveal(die1: Int, die2: Int)   // (re)start the turn with these dice
        case undo                           // take back the last shown hop
        case play(HalfMove)                 // show the next hop
    }

    /// The next step towards the target, or `nil` when the board shows it (or its next
    /// hop is not legal here, which ends the preview where it is).
    private func nextRemoteTurnStep() -> RemoteTurnStep? {
        guard let target = remoteTurnTarget else { return nil }
        if !isShowingRemoteTurn
            || game.dice.die1.value != target.die1 || game.dice.die2.value != target.die2 {
            return .reveal(die1: target.die1, die2: target.die2)
        }
        let shown = remoteTurnHalfMoves
        var common = 0
        while common < shown.count, common < target.halfMoves.count,
              shown[common] == target.halfMoves[common] { common += 1 }
        if shown.count > common { return .undo }
        guard shown.count < target.halfMoves.count else { return nil }
        let pair = target.halfMoves[shown.count]
        let upper = game.board.boardSize + 1
        guard pair.count == 2, (0...upper).contains(pair[0]), (0...upper).contains(pair[1]),
              let route = moveBuilder.routeOptions(from: pair[0], to: pair[1]).first,
              route.count == 1 else { return nil }
        return .play(HalfMove(from: game.board.points[pair[0]], to: game.board.points[pair[1]],
                              color: game.currentPlayer))
    }

    /// Run the preview up to the target: synchronously with `.off` timings, otherwise as
    /// an animated loop (dice tumble, one hop in flight at a time) that re-reads the
    /// target after every step — a newer state just replaces the target.
    private func driveRemoteTurn() {
        guard !remoteDriverRunning else { return }
        let timings = animationTimings
        guard timings.isAnimated else {
            while let step = nextRemoteTurnStep() { performRemoteTurnStep(step) }
            return
        }
        remoteDriverRunning = true
        let epoch = aiTurnEpoch
        aiAnimationTask = Task { @MainActor [weak self] in
            @MainActor func live() -> GameSession? {
                guard let self, !Task.isCancelled, self.aiTurnEpoch == epoch else { return nil }
                return self
            }
            while let s = live(), let step = s.nextRemoteTurnStep() {
                switch step {
                case .reveal:
                    s.performRemoteTurnStep(step)
                    // This device just tumbled these dice itself (`rollForRemoteMover`).
                    if s.remoteRevealAlreadyTumbled {
                        s.remoteRevealAlreadyTumbled = false
                        continue
                    }
                    s.aiDiceRolling = timings.aiDiceRollDuration > 0
                    await Self.sleep(timings.aiDiceRollDuration)
                    live()?.aiDiceRolling = false
                case .undo:
                    s.performRemoteTurnStep(step)
                    await Self.sleep(timings.aiMoveAnimationDuration / 2)
                case .play(let hop):
                    // A running id: a hop replayed after an undo restarts its flight.
                    s.remoteHopCounter += 1
                    s.aiHopInFlight = AIAnimatedHop(id: s.remoteHopCounter,
                                                    from: hop.from.position, to: hop.to.position,
                                                    color: hop.color,
                                                    duration: timings.aiMoveAnimationDuration,
                                                    start: s.takeDroppedHand(fromSource: hop.from.position))
                    await Self.sleep(timings.aiMoveAnimationDuration)
                    guard let landed = live() else { return }
                    landed.aiHopInFlight = nil
                    landed.performRemoteTurnStep(step)
                }
            }
            live()?.remoteDriverRunning = false
        }
    }

    private func performRemoteTurnStep(_ step: RemoteTurnStep) {
        switch step {
        case .reveal(let d1, let d2):
            // A fresh start of the turn (or new dice): back to the turn's start. Before
            // the first reveal the builder still holds the previous turn's hops — they
            // are on the board for good, so only previewed hops are taken back.
            if isShowingRemoteTurn {
                for hm in moveBuilder.built.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
            }
            game.dice.set(d1, d2)
            legalMoves = game.variant.legalMoves(on: game.board, color: game.currentPlayer, dice: game.dice)
            moveBuilder = MoveBuilder(legalMoves: legalMoves, board: game.board, die1: d1, die2: d2)
            clearSelection()
            selectableSources = []
            isShowingRemoteTurn = true
            phase = .animating
        case .undo:
            let gesture = moveBuilder.lastGesture
            for hm in gesture.reversed() { game.variant.undoHalfMove(hm, on: game.board) }
            moveBuilder.undoGesture()
            objectWillChange.send()
        case .play(let hop):
            game.variant.applyHalfMove(hop, on: game.board)
            moveBuilder.commit(halfMove: hop)
            objectWillChange.send()
        }
    }

    // ── Dice rolling ─────────────────────────────────────────────────────────

    /// Set the dice for the next ply. Pops a saved roll from `diceReplays` when
    /// one is queued (so re-plays after `undoLastDecision` reproduce the original
    /// dice); falls back to a fresh random roll when the queue is empty.
    private func rollDice() {
        if diceReplays.isEmpty {
            game.dice.roll()
        } else {
            let (d1, d2) = diceReplays.removeFirst()
            game.dice.set(d1, d2)
        }
        rollWeighting = nil
        markRolled()
    }

    /// Publish the dice now on the board as the current turn's pending roll (#171).
    private func markRolled() {
        pendingRoll = PendingRoll(die1: game.dice.die1.value, die2: game.dice.die2.value)
        rollRevision += 1
    }

    /// Re-enter the turn a save was taken in (#171) with its restored dice — no new
    /// roll, no tumble: the human lands in `.picking` (or the forced-pass path runs as
    /// it would have live); the AI searches and plays those dice.
    private func resumePendingRoll() {
        restoreRollOnStart = false
        guard phase == .awaitingRoll, let roll = pendingRoll else { return }
        game.dice.set(roll.die1, roll.die2)
        if isAITurn {
            if handicap != nil, computerMayReroll {
                resumeHandicappedAIRoll()   // #148: the restored roll gets its reroll decision
            } else {
                playAITurn(animateDiceRoll: false)
            }
        } else {
            beginTurn()
        }
    }

    // ── History recording ─────────────────────────────────────────────────────

    /// Append a finished turn to both `record.plies` (for replay/save) and
    /// `undoHistory` (for decision-point undo). Must be called before `finishTurn`
    /// switches the turn, while the dice still hold this ply's values.
    private func recordTurn(mover: Color, move: Move?) {
        pendingRoll = nil   // the roll is now part of the ply (#171)
        record.plies.append(PlyRecord(
            die1: game.dice.die1.value,
            die2: game.dice.die2.value,
            halfMoves: (move?.halfMoves ?? []).map { [$0.from.position, $0.to.position] },
            weighted: recordsDiceWeighting ? rollWeighting : nil,
            // Finish for me (#350): the computer played this human side's ply.
            autoplayed: isFinishing && isHumanSide(mover)
        ))
        rollWeighting = nil
        undoHistory.append(UndoRecord(
            mover: mover,
            move: move,
            dice: (game.dice.die1.value, game.dice.die2.value)
        ))
    }

    // ── Background analysis (#243) ────────────────────────────────────────────

    /// Keep `analysisJob` on this game: a new `gameId` (a new game) takes a new job,
    /// every other record change (a ply, a step-back, the outcome) is passed on.
    private func syncAnalysisJob() {
        guard let service = analysisService, onMoveAttempt == nil else {
            analysisJob = nil
            return
        }
        if let job = analysisJob, job.gameId == record.gameId {
            job.update(record: record)
        } else {
            analysisJob = service.job(for: record, agent: agent ?? handicapAgent, seed: restoredAnalysis)
        }
    }

    /// Hold the analysis gate while the player waits on the session: the computer's
    /// search, a hint, a weighted roll / reroll decision being prepared (#243).
    private func updateAnalysisGate() {
        guard let gate = analysisService?.gate else { return }
        gate.setHeld(phase == .aiThinking || hintPending || preparingDice, by: self)
    }

    /// Take back the analysis a save carried (#146), so a resumed game keeps what was
    /// computed before the save. Only entries that still describe the replayed ply
    /// (same number, same recorded move; passes: an empty move) are kept.
    private func restoreAnalysis(_ entries: [AnalysisEntry]) {
        restoredAnalysis = entries.filter { e in
            e.plyNumber >= 1 && e.plyNumber <= record.plies.count
                && record.plies[e.plyNumber - 1].halfMoves == e.playedMove
        }
    }

    // ── Drill seeding (#63) ───────────────────────────────────────────────────

    /// Stand up a session at an arbitrary position for the post-game drill: seed the
    /// board from `boardStacks`, set `mover` to play under the given dice, and land
    /// in `.picking`. Always **human-vs-human** (`aiColor: nil`) so no AI auto-moves;
    /// the caller sets `onMoveAttempt` to evaluate the player's tries. The agent is
    /// kept only so the live win-probability overlay still works.
    public static func drill(boardStacks: [[Color]],
                             die1: Int, die2: Int,
                             mover: Color,
                             agent: Agent? = nil,
                             config: GameConfig? = nil) -> GameSession {
        // Default to the agent's variant (#136), else Plakoto.
        let config = config ?? agent.map { GameConfig(variant: $0.variant) } ?? .standard
        let session = GameSession(startingPlayer: mover, config: config, agent: agent, aiColor: nil)
        for i in session.game.board.points.indices where i < boardStacks.count {
            session.game.board.setPoint(i, pieces: boardStacks[i])
        }
        session.setDice(die1, die2)   // → beginTurn → .picking at this position
        return session
    }

    // ── Resume from a save ────────────────────────────────────────────────────

    /// Rebuild a session from a save by replaying its history from the initial
    /// position. The returned session sits at the resumed player's `awaitingRoll`
    /// (or `gameOver` if the recorded game already ended). Call `start()` afterward
    /// — exactly as for a new game — so the AI takes its turn if it owns the move.
    /// A save taken mid-turn carries that turn's `pendingRoll` (#171): the session is
    /// returned at `.awaitingRoll` with those dice set and published, and `start()`
    /// re-enters the turn with them (human → `.picking`, AI → plays them) instead of
    /// rolling — regardless of auto-roll.
    /// `config` defaults to the save's own variant (#136; Plakoto for pre-variant saves).
    public static func resume(from save: GameSave,
                              config: GameConfig? = nil,
                              agent: Agent? = nil,
                              searchConfig: SearchConfig = .standard,
                              animationTimings: AnimationTimings = .standard,
                              autoRoll: Bool = false,
                              handicapAgent: Agent? = nil) -> GameSession {
        let starting = Color(rawValue: save.startingPlayer) ?? .black
        let aiColor = save.aiColor.flatMap { Color(rawValue: $0) }
        let session = GameSession(startingPlayer: starting,
                                  config: config ?? GameConfig(variantID: save.variant),
                                  agent: agent,
                                  aiColor: aiColor,
                                  searchConfig: searchConfig,
                                  animationTimings: animationTimings,
                                  autoRoll: autoRoll,
                                  handicap: save.handicap?.setup,
                                  handicapAgent: handicapAgent,
                                  aiLevel: save.aiLevel)
        // Restore the tokens left (#148); the start position already has the head start.
        if let saved = save.handicap, let live = session.handicap {
            session.handicap = HandicapGameState(setup: live.setup,
                                                 rerollsLeft: saved.rerollsLeft,
                                                 hintsLeft: saved.hintsLeft)
        }
        // The same game keeps its identity (#104, #243): its background analysis job, the
        // autosave patches and the game-log entry all follow `gameId`. (Before, every
        // resume minted a new id, so the analysis landing after a relaunch could not find
        // the autosave it belonged to.) Pre-#104 saves have none and keep the fresh one.
        if let id = save.gameId { session.record.gameId = id }
        session.replay(save.history)
        session.restoreAnalysis(save.analysis ?? [])
        // Restore the roll of the turn in progress (#171); `start()` re-enters that
        // turn with it. Invalid dice (already dropped on decode) or a finished game
        // fall back to awaiting a roll, as before.
        if let roll = save.pendingRoll, roll.isValid, !session.isTerminal {
            session.game.dice.set(roll.die1, roll.die2)
            session.pendingRoll = roll
            session.restoreRollOnStart = true
        }
        return session
    }

    /// Apply each recorded half-move directly to the board, alternating the mover
    /// every ply (a pass still passes the turn). Uses the variant's `applyHalfMove`
    /// without re-deriving legal moves, so the
    /// reconstruction is exact and independent of the bundled model. Each replayed
    /// ply is also pushed onto `undoHistory` — its `Move` rebuilt from the very
    /// half-moves just applied (on the live board's points), with the ply's dice — so
    /// decision-point undo reaches back past the resume exactly as in a game played
    /// in one sitting (a resumed Full Tavli leg included). A ply with no half-moves is
    /// a pass (`move == nil`).
    private func replay(_ plies: [PlyRecord]) {
        let board = game.board
        let upper = board.boardSize + 1
        var mover = startingPlayer
        record.plies = []
        undoHistory = []
        diceReplays = []
        pendingRoll = nil
        restoreRollOnStart = false

        for ply in plies {
            var applied: [HalfMove] = []
            for pair in ply.halfMoves where pair.count == 2 {
                let from = pair[0], to = pair[1]
                guard (0...upper).contains(from), (0...upper).contains(to) else { continue }
                let hm = HalfMove(from: board.points[from], to: board.points[to], color: mover)
                game.variant.applyHalfMove(hm, on: board)
                applied.append(hm)
            }
            record.plies.append(ply)
            undoHistory.append(UndoRecord(mover: mover,
                                          move: applied.isEmpty ? nil : Move(applied),
                                          dice: (ply.die1, ply.die2)))
            if game.isOver() { break }
            mover = mover.opponent
            game.setPlayer(mover)
        }

        game.dice.set(1, 1)
        legalMoves = []
        moveBuilder = MoveBuilder(legalMoves: [], board: board)
        clearSelection()
        selectableSources = []

        if game.isOver() {
            phase = .gameOver(winner: recordOutcome().winner)
        } else {
            phase = .awaitingRoll
            refreshEvaluation()
        }
    }
}
