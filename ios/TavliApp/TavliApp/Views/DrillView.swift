import SwiftUI
import BoardGeometry
import TavliEngine

private typealias SColor = SwiftUI.Color

/// #63 — interactive post-game drill, the iPad analogue of the CLI's `drill`
/// command (`play/loop.py:_handle_drill` / `_drill_inner`). Reuses #62's blunder
/// detection (`GameReview`/`PlyEvaluation`): for each flagged ply it seeds a live
/// board at that position (`GameSession.drill`) and asks the player to find a
/// better move on the real board (the same tap/drag input as play). Each attempt
/// is graded against the AI's best (correct / close / wrong); "Show solution"
/// highlights the best move; "Skip"/"Next" advances; finishing shows a summary.
/// The game's Undo (`UndoDoneButtons`) takes back half-moves of the attempt being built.
///
/// Pure presentation — all analysis/scoring lives in `TavliEngine`.
struct DrillView: View {
    let record: GameRecord
    /// Reuse an already-computed review (from the review screen) to skip re-analysis.
    let precomputed: GameReviewResult?
    let agent: Agent?
    let humanColor: TavliEngine.Color
    /// Whose mistakes (#315): yours (the default, and the only choice vs the computer),
    /// the opponent's, or both in play order — chosen in the review.
    let scope: DrillScope
    /// The online opponent's name (#315), as in the review: "Alex played". `nil`
    /// offline (vs the computer / two players: White / Red).
    let opponentName: String?
    /// Game history: the progress to pick up from (a drill brought back after a
    /// relaunch), `nil` = from the first card.
    var restore: ReviewResumePoint.Drill? = nil
    /// Game history: called with the progress whenever a card opens, so a relaunch can
    /// come back to it.
    var onProgress: ((ReviewResumePoint.Drill) -> Void)? = nil

    @StateObject private var model: DrillModel
    @Environment(\.dismiss) private var dismiss

    init(record: GameRecord, precomputed: GameReviewResult?, agent: Agent?,
         humanColor: TavliEngine.Color, scope: DrillScope = .mine,
         opponentName: String? = nil, restore: ReviewResumePoint.Drill? = nil,
         onProgress: ((ReviewResumePoint.Drill) -> Void)? = nil) {
        self.record = record
        self.precomputed = precomputed
        self.agent = agent
        self.humanColor = humanColor
        self.scope = scope
        self.opponentName = opponentName
        self.restore = restore
        self.onProgress = onProgress
        _model = StateObject(wrappedValue: DrillModel())
    }

    /// Preview-only: seed a terminal phase so `#Preview`s skip analysis.
    fileprivate init(previewModel: DrillModel, humanColor: TavliEngine.Color = .white) {
        self.record = GameRecord(startingPlayer: .white, aiColor: .black)
        self.precomputed = nil
        self.agent = nil
        self.humanColor = humanColor
        self.scope = .mine
        self.opponentName = nil
        _model = StateObject(wrappedValue: previewModel)
    }

    // ── Who's who (#315) ───────────────────────────────────────────────────────

    /// The local player: you vs the computer or online; `nil` with two players.
    private var localColor: TavliEngine.Color? {
        record.aiColor != nil || opponentName != nil ? humanColor : nil
    }
    private var naming: WinnerNaming {
        WinnerNaming(localColor: localColor, opponentName: opponentName ?? String(localized: "Computer"))
    }

    /// Who made the card's move, for its labels: `nil` = you ("You played", as before);
    /// else the opponent's name online, or White / Red when two players drill both
    /// sides' moves.
    private func moverName(_ eval: PlyEvaluation) -> String? {
        let yours = eval.mover == humanColor && (localColor != nil || scope == .mine)
        return yours ? nil : naming.name(eval.mover)
    }

    /// The card is seen from the mover's side (#315): your own cards as before, the
    /// opponent's from their seat, so you stand where they stood.
    private func flipped(_ eval: PlyEvaluation) -> Bool { eval.mover == .black }

    var body: some View {
        GeometryReader { proxy in
            // iPhone landscape (#109): the header moves into the card's rail so the
            // board keeps the full safe height.
            let railHeader = ChromeLayout(proxy).mode == .compactLandscape && isDrilling
            VStack(spacing: 0) {
                if !railHeader {
                    header
                    Divider()
                }
                content(railHeader: railHeader)
            }
        }
        .background(ChromeKit.pageColor)
        .task {
            model.onProgress = onProgress
            await model.start(record: record, precomputed: precomputed,
                              agent: agent, humanColor: humanColor, scope: scope,
                              restore: restore)
        }
    }

    private var isDrilling: Bool {
        if case .drilling = model.phase { return true }
        return false
    }

    private var header: some View {
        headerRow
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
    }

    /// "Drill · 2 of 5  [?? Blunder] −12% win chance … Done" (#256): from the start of
    /// each card, the review's severity badge and what the game move gave up. One line:
    /// where it doesn't fit (iPhone, landscape rail, longer languages) the loss drops its
    /// unit ("−12%"), then the badge its name ("??").
    private var headerRow: some View {
        HStack {
            if case .drilling = model.phase, let eval = model.current {
                ViewThatFits(in: .horizontal) {
                    headerTitle(eval, badgeName: true, lossUnit: true)
                    headerTitle(eval, badgeName: true, lossUnit: false)
                    headerTitle(eval, badgeName: false, lossUnit: false)
                }
                .layoutPriority(1)
            } else {
                drillTitle
            }
            Spacer(minLength: 8)
            Button("Done") { dismiss() }
                .font(.callout.bold())
                .foregroundStyle(ChromeTheme.ink)
                .buttonStyle(.plain)
                .fixedSize()   // never wraps; the title line steps down instead (#256)
        }
    }

    private var drillTitle: some View {
        Text("Drill")
            .font(.title3.bold())
            .foregroundStyle(ChromeTheme.ink)
    }

    private func headerTitle(_ eval: PlyEvaluation, badgeName: Bool, lossUnit: Bool) -> some View {
        // The game's own scale: win chance in house Plakoto, points in a 2-point variant.
        let scale = EvalScale(variant: model.session?.game.variant ?? record.replayConfig.variant)
        return HStack(spacing: 8) {
            drillTitle
            Text("· \(model.index + 1) of \(model.total)")
                .font(.callout)
                .foregroundStyle(ChromeKit.inkDim(0.6))
            HStack(spacing: 6) {
                SeverityBadge(severity: eval.severity, showsName: badgeName)
                Text(verbatim: lossUnit ? scale.lossLabel(eval.absoluteGap)
                                        : scale.lossGap(eval.absoluteGap))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ChromeKit.inkDim(0.6))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: eval.severity.localizedName + ", "
                                     + scale.lossLabel(eval.absoluteGap)))
        }
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder
    private func content(railHeader: Bool) -> some View {
        switch model.phase {
        case .analyzing:
            centered {
                ProgressView().progressViewStyle(.circular).tint(ChromeTheme.ink)
                Text("Finding your mistakes…")
                    .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
            }
        case .empty:
            centered {
                Text("No mistakes to drill — well played!")
                    .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
            }
        case .drilling:
            if let card = model.session, let eval = model.current {
                DrillCard(session: card, eval: eval, flipped: flipped(eval),
                          moverName: moverName(eval),
                          feedback: model.feedback, showingSolution: model.showingSolution,
                          lastAttempt: model.lastAttempt, lastAttemptScore: model.lastAttemptScore,
                          awaitingRetry: model.awaitingRetry,
                          solved: model.solvedThisCard, celebrating: model.celebrating,
                          explanation: model.explanation, explainedMove: model.explainedMove,
                          explaining: model.explaining,
                          explainVocabulary: model.explainer?.vocabulary,
                          onTryAgain: { model.tryAgain() },
                          onShowSolution: { model.revealSolution() },
                          onAdvance: { model.advance() },
                          railHeader: railHeader ? AnyView(headerRow) : nil)
                .id(model.index)   // fresh card (and board) per blunder
            }
        case .complete(let s):
            completeView(s)
        }
    }

    private func completeView(_ s: DrillModel.Summary) -> some View {
        centered {
            Text("Drill complete")
                .font(.system(size: 34, weight: .bold, design: .serif))
                .foregroundStyle(ChromeTheme.ink)
            Text(drillSummary(s))
                .font(.title3)
                .foregroundStyle(ChromeKit.inkDim(0.7))
            Button("Done") { dismiss() }
                .font(.title3.bold())
                .padding(.horizontal, 28).padding(.vertical, 12)
                .background(ChromeTheme.doneTint.opacity(0.22))
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(ChromeTheme.doneTint.opacity(0.6), lineWidth: 1))
                .foregroundStyle(ChromeTheme.ink)
                .buttonStyle(.plain)
        }
    }

    private func drillSummary(_ s: DrillModel.Summary) -> String {
        var text = String(localized: "Solved \(s.solved) of \(s.total)")
        if s.skipped > 0 {
            text += String(localized: " · skipped \(s.skipped)")
        }
        return text
    }

    private func centered<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 16) { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// ── Drill controller ──────────────────────────────────────────────────────────

/// Drives the drill: analysis (or a precomputed result), the per-card seeded
/// session, attempt grading off the main actor, and progress. Same `@MainActor`
/// `ObservableObject` pattern as `GameReviewModel`.
@MainActor
final class DrillModel: ObservableObject {
    struct Summary { let solved: Int; let skipped: Int; let total: Int }

    enum Feedback: Equatable {
        case none
        case checking
        case correct(String)
        case close(String)
        case wrong(String)
    }

    enum Phase {
        case analyzing
        case empty
        case drilling
        case complete(Summary)
    }

    @Published var phase: Phase = .analyzing
    @Published private(set) var index = 0
    @Published private(set) var session: GameSession?
    @Published var feedback: Feedback = .none
    @Published private(set) var showingSolution = false
    /// The player's most recent attempt on this card, as `[from, to]` pairs (shown in
    /// writing, and compared with the best move by "Show solution", #232). `nil` until
    /// they move; kept through "Try again" — it is replaced by the next attempt.
    @Published private(set) var lastAttempt: [[Int]]?
    /// Win-probability score of `lastAttempt` (#114), shown alongside it.
    @Published private(set) var lastAttemptScore: Float?
    /// Whether a non-solving attempt is held on the board, awaiting "Try again" (#114).
    @Published private(set) var awaitingRetry = false
    /// Whether the current card has been solved (a correct attempt was made).
    @Published private(set) var solvedThisCard = false
    /// A correct attempt is being confirmed ("Well done ✓") over the board for a moment
    /// (#232). #346: the drill no longer moves on by itself — the card stays, explains,
    /// and waits for Next.
    @Published private(set) var celebrating = false
    /// Ends the brief confirmation.
    private var advanceTask: Task<Void, Never>?

    // ── Move explainer (#327 house Plakoto, #333 Fevga) ───────────────────────
    /// Why the compared move (your latest attempt, else the game move) falls short of the
    /// best: the facts behind the "What's wrong?" hint, the nudge and the "Why?" text.
    @Published private(set) var explanation: ExplanationPacket?
    /// The move `explanation` describes, as `[from, to]` pairs.
    @Published private(set) var explainedMove: [[Int]]?
    /// An explanation is being computed (the hint button shows a spinner).
    @Published private(set) var explaining = false
    private var explainTask: Task<Void, Never>?
    private var gameId: UUID?
    /// Holds the analysis gate while the player waits for an explanation.
    private final class ExplainHold {}
    private let explainHold = ExplainHold()

    /// Whether this drill's games can be explained (house Plakoto or Fevga, explainer bundled).
    var canExplain: Bool { explainer != nil }

    /// The explainer for this drill's variant, if any.
    var explainer: MoveExplainer? {
        guard let config, MoveExplainer.supports(config) else { return nil }
        return AnalysisService.app.explainer(for: config)
    }

    // `play/loop.py` drill tolerances (drill_correct_floor / drill_correct_relative).
    // Hard-coded for now; candidates for the #77 settings work.
    private let correctFloor = 0.01
    private let correctRelative = 0.03
    private let closeFloor = 0.04
    private let closeRelative = 0.10

    private var blunders: [PlyEvaluation] = []
    private var agent: Agent?
    private var humanColor: TavliEngine.Color = .white
    private var scope: DrillScope = .mine
    /// The game's rules (variant + any tier-2 handicap, #148), for the drill positions.
    private var config: GameConfig?
    private var started = false
    private var solvedCount = 0
    private var skippedCount = 0

    var total: Int { blunders.count }
    var current: PlyEvaluation? { index < blunders.count ? blunders[index] : nil }
    /// Game history: told the progress whenever a card opens (`DrillView.onProgress`).
    var onProgress: ((ReviewResumePoint.Drill) -> Void)?

    init() {}

    /// Preview-only: seed straight into a drilling card or a terminal phase.
    fileprivate init(preview phase: Phase, blunders: [PlyEvaluation] = [], agent: Agent? = nil) {
        self.phase = phase
        self.blunders = blunders
        self.agent = agent
        self.started = true
        if case .drilling = phase, let first = blunders.first {
            session = GameSession.drill(boardStacks: first.boardStacks,
                                        die1: first.die1, die2: first.die2,
                                        mover: first.mover, agent: agent)
        }
    }

    func start(record: GameRecord, precomputed: GameReviewResult?, agent: Agent?,
               humanColor: TavliEngine.Color, scope: DrillScope = .mine,
               restore: ReviewResumePoint.Drill? = nil) async {
        guard !started else { return }
        started = true
        self.agent = agent
        self.humanColor = humanColor
        self.scope = scope
        self.config = record.replayConfig
        self.gameId = record.gameId

        let result: GameReviewResult
        if let precomputed {
            result = precomputed
        } else if let agent {
            result = await Task.detached(priority: .userInitiated) {
                GameReview.analyze(record: record, agent: agent, humanColor: humanColor)
            }.value
        } else {
            phase = .empty
            return
        }

        // Mistakes and blunders (? and ??) of the chosen side(s), in play order: your own
        // by default (#132: the result holds both sides' plies); the opponent's, or both,
        // when the review offered that choice (#315, a person as the opponent). The
        // absolute severity scale (#231) puts the old relative 10% line (~5 pp in an even
        // position) between ? and ??, so drilling both keeps the drill's volume while
        // grading every position alike.
        blunders = result.drillPositions(scope, for: humanColor)
        guard !blunders.isEmpty else { phase = .empty; return }
        if let restore {
            // Back where the drill was (game history): its card, by ply, and its tally.
            solvedCount = restore.solved
            skippedCount = restore.skipped
            loadCard(restore.cardIndex(in: blunders.map(\.plyNumber)))
        } else {
            loadCard(0)
        }
        phase = .drilling
        #if DEBUG
        // App Store drill scene (#184): the last card (not the review scene's position),
        // optionally on its solution.
        if ScreenshotScenes.isDrill { loadCard(blunders.count - 1) }
        if ScreenshotScenes.drillSolution { revealSolution() }
        if ScreenshotScenes.drillSolved, let b = current {
            applyFeedback(attempt: b.bestMove, score: b.bestScore, best: b.bestScore)
        }
        #endif
    }

    private func loadCard(_ i: Int) {
        index = i
        feedback = .none
        showingSolution = false
        lastAttempt = nil
        lastAttemptScore = nil
        awaitingRetry = false
        solvedThisCard = false
        let b = blunders[i]
        let s = GameSession.drill(boardStacks: b.boardStacks, die1: b.die1, die2: b.die2,
                                  mover: b.mover, agent: agent, config: config)
        s.onMoveAttempt = { [weak self] move in self?.grade(move) }
        s.holdAttempts = true   // keep the attempt on the board until "Try again" (#114)
        session = s
        onProgress?(ReviewResumePoint.Drill(scope: scope, cardPly: b.plyNumber,
                                            solved: solvedCount, skipped: skippedCount))
        // #327: explain the game move — from the background analysis when it already
        // did (saved with the game), else now.
        explainTask?.cancel()
        explanation = nil
        explainedMove = nil
        if canExplain {
            if let id = gameId,
               let saved = AnalysisService.app.existingJob(for: id)?.explanation(forPly: b.plyNumber),
               saved.playedMove == b.playedMove, saved.bestMove == b.bestMove {
                explanation = saved
                explainedMove = b.playedMove
            } else {
                explain(b.playedMove, gapPP: Double(b.bestScore - b.playedScore) * 100)
            }
        }
    }

    /// Explain why `move` falls short of the card's best move (#327), off the main actor,
    /// with the background analysis paused meanwhile (the player is waiting).
    private func explain(_ move: [[Int]], gapPP: Double) {
        guard canExplain, let b = current, let base = explainer,
              move != b.bestMove else { return }
        explainTask?.cancel()
        explaining = true
        let card = index
        let explainer = base.with(settings: MoveExplainer.interactive)
        let stacks = b.boardStacks, mover = b.mover, d1 = b.die1, d2 = b.die2, best = b.bestMove
        let config = config ?? GameConfig(variant: GameVariants.plakoto)
        AnalysisService.app.gate.setHeld(true, by: explainHold)
        explainTask = Task { [weak self] in
            let packet = await Task.detached(priority: .userInitiated) { () -> ExplanationPacket? in
                let board = GameBoard(config: config)
                for (i, pieces) in stacks.enumerated() where i < board.points.count { board.setPoint(i, pieces: pieces) }
                return try? explainer.explain(before: board, mover: mover, die1: d1, die2: d2,
                                              played: move, best: best, gapPP: gapPP, seed: 1)
            }.value
            guard let self else { return }
            AnalysisService.app.gate.setHeld(false, by: self.explainHold)
            guard !Task.isCancelled, self.index == card else { return }
            self.explaining = false
            if let packet {
                self.explanation = packet
                self.explainedMove = move
            }
        }
    }

    /// Grade a player's attempt: score it off the main actor and set feedback.
    private func grade(_ move: Move) {
        guard let b = current, let agent else { return }
        feedback = .checking
        let pairs = move.halfMoves.map { [$0.from.position, $0.to.position] }
        let stacks = b.boardStacks
        let mover = b.mover
        let best = b.bestScore
        let bestMove = b.bestMove
        let played = b.playedMove
        let playedScore = b.playedScore
        // Score at the review's own depth: a deeper (3-ply) best score against a 2-ply
        // attempt made the best move itself read "51% vs 53%" — "close, try again".
        let depth = max(1, b.depth)
        let config = config
        // The player waits on this grade: pause the background analysis (#243) meanwhile.
        AnalysisService.app.gate.setHeld(true, by: self)
        Task.detached(priority: .userInitiated) { [weak self] in
            // An attempt that reaches the best move's (or the game move's) position takes
            // that move's known score, so it can never grade as different from itself.
            let score: Float?
            if agent.sameOutcome(boardStacks: stacks, pairs, bestMove, mover: mover, config: config) {
                score = best
            } else if agent.sameOutcome(boardStacks: stacks, pairs, played, mover: mover, config: config) {
                score = playedScore
            } else {
                score = try? agent.scoreCandidate(boardStacks: stacks, move: pairs, mover: mover,
                                                  depth: depth, config: config)
            }
            await MainActor.run { self?.applyFeedback(attempt: pairs, score: score, best: best) }
        }
    }

    private func applyFeedback(attempt: [[Int]], score: Float?, best: Float) {
        AnalysisService.app.gate.setHeld(false, by: self)
        // Attempt + score land together, so the "You tried" row swaps in one step.
        lastAttempt = attempt
        lastAttemptScore = score
        guard let score else {
            awaitingRetry = true
            feedback = .wrong(String(localized: "Couldn't evaluate — try again."))
            return
        }
        let gap = Double(best - score)
        let correctThreshold = max(correctFloor, Double(best) * correctRelative)
        let closeThreshold = max(closeFloor, Double(best) * closeRelative)
        if gap <= correctThreshold {
            // Solved: leave the move on the board (#114), confirm briefly, and stay on the
            // card (#346): it explains the solution against the game move; Next moves on.
            awaitingRetry = false
            if !solvedThisCard { solvedThisCard = true; solvedCount += 1 }
            let message = gap < 0.001 ? String(localized: "Excellent — that's the best move!")
                                      : String(localized: "Great — very close to optimal.")
            feedback = .correct(message)
            celebrate(announcing: message)
            // #346: the "why" contrasts the solution with the move played in the game.
            // A close/wrong attempt before this may have replaced it with its own.
            if let b = current, explainedMove != b.playedMove {
                explanation = nil
                explainedMove = nil
                explain(b.playedMove, gapPP: Double(b.bestScore - b.playedScore) * 100)
            }
        } else if gap <= closeThreshold {
            awaitingRetry = true
            feedback = .close(String(localized: "Close — there's a better move. Try again."))
            explain(attempt, gapPP: gap * 100)
        } else {
            awaitingRetry = true
            feedback = .wrong(String(localized: "Not quite — think a little harder."))
            explain(attempt, gapPP: gap * 100)
        }
    }

    /// Roll the held attempt back to the start so the player can try again (#114).
    /// The attempt stays in `lastAttempt` (#232: "Show solution" compares your latest).
    func tryAgain() {
        session?.retryAttempt()
        awaitingRetry = false
        feedback = .none
    }

    /// Reveal the best move, compared with your latest attempt (or the game move when
    /// you haven't tried, #232). The highlight is drawn from the pre-move position, so
    /// first put the board back there: roll back a held attempt (#114) and undo any
    /// half-built move / pending pick.
    func revealSolution() {
        if let session {
            if session.heldAttempt != nil { session.retryAttempt() }
            if session.routeChoice != nil { session.cancelRouteChoice() }
            for _ in 0..<4 where !session.moveBuilder.built.isEmpty { session.undo() }
            if session.selectedPoint != nil { session.selectPoint(-1) }
        }
        awaitingRetry = false
        showingSolution = true
    }

    /// How long the "Well done ✓" confirmation stays over the board (#232).
    static let celebrationSeconds: Double = 1.2
    /// With VoiceOver on, the longest we wait for the announcement to finish.
    private static let voiceOverCelebrationCap: Double = 6

    /// Show the "Well done ✓" confirmation (`celebrating`) and announce it to VoiceOver;
    /// it clears itself after a moment (with VoiceOver, once the announcement is read).
    /// The card stays until the player taps Next (#346).
    private func celebrate(announcing message: String) {
        celebrating = true
        let card = index
        let announcement = String(localized: "Well done ✓") + " " + message
        let voiceOver = UIAccessibility.isVoiceOverRunning
        if voiceOver {
            AccessibilityNotification.Announcement(announcement).post()
        }
        advanceTask?.cancel()
        advanceTask = Task { @MainActor [weak self] in
            if voiceOver {
                await Self.waitForAnnouncement(cap: Self.voiceOverCelebrationCap)
            } else {
                try? await Task.sleep(nanoseconds: UInt64(Self.celebrationSeconds * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, self.index == card else { return }
            self.celebrating = false
        }
    }

    /// Resolves when VoiceOver finishes an announcement, or after `cap` seconds.
    private static func waitForAnnouncement(cap: Double) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let finished = NotificationCenter.default.notifications(
                    named: UIAccessibility.announcementDidFinishNotification)
                for await _ in finished { break }
            }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(cap * 1_000_000_000)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Move to the next blunder (or finish). A card left unsolved counts as skipped.
    func advance() {
        explainTask?.cancel()
        explaining = false
        AnalysisService.app.gate.setHeld(false, by: explainHold)
        advanceTask?.cancel()
        advanceTask = nil
        celebrating = false
        if !solvedThisCard { skippedCount += 1 }
        if index + 1 < blunders.count {
            loadCard(index + 1)
        } else {
            session = nil
            phase = .complete(Summary(solved: solvedCount, skipped: skippedCount, total: blunders.count))
        }
    }
}

// ── Drill card ────────────────────────────────────────────────────────────────

/// One blunder card: the position the player faced, a feedback line, and the
/// Show-solution / Skip-or-Next controls. The board is the real `PlayableBoardView`
/// bound to the seeded session, so taps/drags drive `onMoveAttempt`.
private struct DrillCard: View {
    @ObservedObject var session: GameSession
    let eval: PlyEvaluation
    let flipped: Bool
    /// Who made the drilled move: `nil` = you; else their name (#315: "Alex played",
    /// "find a better move for Alex").
    var moverName: String? = nil
    let feedback: DrillModel.Feedback
    let showingSolution: Bool
    /// The player's latest attempt on this card, as `[from, to]` pairs (shown in writing).
    let lastAttempt: [[Int]]?
    let lastAttemptScore: Float?
    let awaitingRetry: Bool
    let solved: Bool
    /// A correct attempt is being confirmed before the drill advances by itself (#232).
    let celebrating: Bool
    /// #327: the explanation of `explainedMove` (your latest attempt or the game move).
    var explanation: ExplanationPacket? = nil
    var explainedMove: [[Int]]? = nil
    var explaining = false
    /// The drill variant's concept names (house Plakoto or Fevga vocabulary).
    var explainVocabulary: ExplainerVocabulary? = nil
    let onTryAgain: () -> Void
    let onShowSolution: () -> Void
    let onAdvance: () -> Void
    /// The drill header, when the screen moved it into this card's rail (iPhone
    /// landscape, #109).
    var railHeader: AnyView? = nil

    /// A checker is being dragged on the board (from `PlayableBoardView.onLiftChange`).
    @State private var dragLifted = false
    /// #327: how far the player opened the hint (0 closed, 1 "what's wrong", 2 + nudge)
    /// and whether the "Why?" text is open after the solution.
    @State private var hintLevel = 0
    @State private var showWhy = false
    /// "More detail" is open: the facts with numbers under the plain line.
    @State private var showDetail = false
    /// #348: the glossary term whose popover is open.
    @State private var openTerm: GlossaryTerm?

    var body: some View {
        bodyContent
        #if DEBUG
            // #351 App Store scene: once the (live computed) explanation is on screen, open
            // one glossary term's popover after the card has settled.
            .onChange(of: currentExplanation != nil, initial: true) { _, shown in
                guard shown, let id = ScreenshotScenes.glossaryTerm else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    openTerm = Glossary.terms(vocabulary: explainVocabulary, language: explainLanguage)
                        .first { $0.id == id || $0.id == "rule." + id }
                }
            }
        #endif
    }

    private var bodyContent: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width >= proxy.size.height
            let layout = ChromeLayout(proxy)
            if layout.mode == .compactLandscape {
                // Board at full safe height; header, prompt, feedback, scores and
                // the actions in the rail.
                HStack(spacing: ChromeLayout.compactRailGap) {
                    board
                        .frame(width: layout.boardSide, height: layout.boardSide)
                    FitOrScroll {
                        VStack(alignment: .leading, spacing: 10) {
                            if let railHeader { railHeader }
                            prompt
                                .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
                            feedbackLine
                            movesPanel
                            if solved { controls(alignment: .leading) }
                            explainPanel(compact: true)
                            Spacer(minLength: 0)
                            if !solved { controls(alignment: .leading) }
                        }
                        .padding(.vertical, 8)
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .frame(width: layout.panelRect.width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else if layout.mode == .compactPortrait {
                // Board edge-to-edge; actions directly under the feedback.
                VStack(spacing: 10) {
                    prompt
                        .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
                        .padding(.horizontal, 12)
                    board
                        .frame(width: layout.boardSide, height: layout.boardSide)
                    FitOrScroll {
                        VStack(spacing: 10) {
                            feedbackLine
                            movesPanel
                            // #346: a solved card's Next stays in view above the long "why".
                            if solved { controls(alignment: .center) }
                            explainPanel(compact: true)
                                .id("screenshotWhy")
                                #if DEBUG
                                .onChange(of: currentExplanation != nil, initial: true) { _, shown in if shown { ScreenshotScenes.whyShown = true } }
                                #endif
                            if !solved { controls(alignment: .center) }
                        }
                        .padding(.horizontal, 12)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if landscape {
                HStack(spacing: 0) {
                    board
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(12)
                    VStack(alignment: .leading, spacing: 18) {
                        prompt
                            .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
                        feedbackLine
                        movesPanel
                        explainPanel(compact: false)
                        Spacer(minLength: 0)
                        controls(alignment: .leading)
                    }
                    .frame(width: 320, alignment: .leading)
                    .padding(.vertical, 16).padding(.trailing, 16)
                }
            } else {
                VStack(spacing: 14) {
                    prompt
                        .font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
                    board.layoutPriority(1).padding(.horizontal, 12)
                    feedbackLine
                    movesPanel
                    explainPanel(compact: false).padding(.horizontal, 20)
                    controls(alignment: .center).padding(.horizontal, 20)
                }
                .padding(.vertical, 12)
            }
        }
    }

    /// "Dice 6 · 5 — find a better move" (+ "for Alex" on the opponent's move, #315).
    private var prompt: Text {
        if let moverName {
            return Text("Dice \(eval.die1) · \(eval.die2) — find a better move for \(moverName)")
        }
        return Text("Dice \(eval.die1) · \(eval.die2) — find a better move")
    }

    /// The move "Show solution" sets against the best (#232): your latest attempt,
    /// or the move you played in the game when you haven't tried yet.
    private var comparedMove: [[Int]] { lastAttempt ?? eval.playedMove }

    /// Whether the board overlays may show (#232). They are drawn from the pre-move
    /// position, so never while it has changed (an attempt held, #114, or half a move
    /// built), and they step aside while a checker is picked (tapped, dragged or
    /// awaiting a route choice) so the live amber play highlight reads on its own.
    private var showsOverlay: Bool {
        session.heldAttempt == nil && session.moveBuilder.built.isEmpty
            && session.selectedPoint == nil && session.routeChoice == nil && !dragLifted
    }

    /// The ghost of the game move is on the board (before an attempt, nothing picked).
    private var ghostDrawn: Bool { showsOverlay && !showingSolution && !solved }
    /// The solution comparison is on the board.
    private var solutionDrawn: Bool { showsOverlay && showingSolution }
    /// Which marks the solution actually draws (your compared move may equal the best,
    /// then only the blue shows).
    private var solutionMarks: (played: Bool, best: Bool) {
        guard solutionDrawn else { return (false, false) }
        return MoveHighlightView.drawnMarks(playedMove: comparedMove, bestMove: eval.bestMove)
    }

    /// #347: the frame's point numbers, from the mover's seat, with the points the visible
    /// explanation names softly highlighted (the hint only once opened; the whole text once
    /// the solution or the solved card shows it).
    private var pointNumbering: PointNumbering {
        var marked = Set<Int>()
        if let x = currentExplanation {
            if solved || showingSolution {
                marked = x.mentionedPoints(solution: true)
            } else if hintLevel >= 1 {
                marked = x.mentionedPoints(solution: false)
            }
        }
        return PointNumbering(mover: eval.mover, highlighted: marked)
    }

    private var board: some View {
        ZStack {
            PlayableBoardView(session: session, flipped: flipped,
                              pointNumbers: pointNumbering,
                              onLiftChange: { dragLifted = $0 })
            if solutionDrawn {
                // Your latest attempt (amber) against the best (blue); shared points
                // carry both marks (#232).
                MoveHighlightView(playedMove: comparedMove, bestMove: eval.bestMove,
                                  stacks: eval.boardStacks, flipped: flipped,
                                  variant: session.game.variant)
            } else if ghostDrawn {
                // The move you played in the game, as a grey dashed ghost — "you did
                // this; find better" (#114, #232). Your attempt is the live amber.
                MoveHighlightView(playedMove: eval.playedMove, bestMove: nil,
                                  stacks: eval.boardStacks, flipped: flipped,
                                  variant: session.game.variant, playedStyle: .ghost)
            }
            if celebrating {
                // A correct attempt (#232): a brief confirmation over the board, then the
                // drill moves on by itself. VoiceOver hears it via the model's announcement.
                Text("Well done ✓")
                    .font(ChromeType.title2.bold())
                    .foregroundStyle(ChromeKit.onAccent)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(DrillTint.correct, in: Capsule())
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: celebrating)
        .aspectRatio(1, contentMode: .fit)
        .boardLayoutDirection()   // #185: the physical board never mirrors
    }

    @ViewBuilder
    private var feedbackLine: some View {
        switch feedback {
        case .none:
            // A pending two-dice route choice (#169) asks for the in-between point.
            Text(session.routeChoice != nil ? LocalizedStringKey("Choose where to land in between")
                                            : LocalizedStringKey("Make your move on the board."))
                .font(.callout).foregroundStyle(ChromeKit.inkDim(0.55))
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking…").font(.callout).foregroundStyle(ChromeKit.inkDim(0.7))
            }
        case .correct(let msg):
            Text(msg).font(.callout.bold()).foregroundStyle(DrillTint.correct)
        case .close(let msg):
            Text(msg).font(.callout.bold()).foregroundStyle(DrillTint.close)
        case .wrong(let msg):
            Text(msg).font(.callout.bold()).foregroundStyle(DrillTint.wrong)
        }
    }

    // ── Move explainer (#327) ─────────────────────────────────────────────────

    /// The app language for explanation texts (the five app languages; else English).
    private var explainLanguage: String {
        let code = String((Bundle.main.preferredLocalizations.first ?? "en").prefix(2))
        return ExplanationText.languages.contains(code) ? code : "en"
    }

    /// The explanation, only while it describes the move the card is talking about:
    /// before the solution your latest attempt (else the game move), after it the move
    /// the solution compares (the same).
    private var currentExplanation: ExplanationPacket? {
        // #346: a solved card explains the solution against the move played in the game.
        guard let explanation, explainedMove == (solved ? eval.playedMove : comparedMove) else { return nil }
        return explanation
    }

    /// Before the solution: "What's wrong?" → one plain sentence on what is wrong with the
    /// move (no solution; "More detail" opens the facts with numbers) → "Give me a hint" →
    /// a plain direction. After the solution: the plain reason the best move is better,
    /// with "More detail" for the full comparison — shown at once where there is room
    /// (iPad), behind the "Why?" info button on the compact (iPhone) layouts.
    /// Nothing at all for games the explainer does not cover (other variants).
    @ViewBuilder
    private func explainPanel(compact: Bool) -> some View {
        if explaining && currentExplanation == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking at this move…").font(.caption).foregroundStyle(ChromeKit.inkDim(0.6))
            }
        } else if let x = currentExplanation {
            if solved {
                // #346: the point of a solved card — open at once, also on a phone.
                solvedWhyPanel(x)
            } else if showingSolution {
                whyPanel(x, compact: compact)
            } else {
                hintPanel(x)
            }
        }
    }

    @ViewBuilder
    private func hintPanel(_ x: ExplanationPacket) -> some View {
        let hints = ExplanationHints.hints(x, language: explainLanguage)
        if !hints.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if hintLevel == 0 {
                    explainButton(Text("What's wrong?"), systemImage: "questionmark.circle") { hintLevel = 1 }
                } else {
                    let plain = hints.simpleProblem ?? hints.problems.first
                    let detail = hints.problems.filter { $0 != plain }
                    explainCard {
                        if let plain { linked(plain) }
                        if !detail.isEmpty {
                            detailToggle
                            if showDetail {
                                ForEach(Array(detail.enumerated()), id: \.offset) { _, line in
                                    linked(line).foregroundStyle(ChromeKit.inkDim(0.75))
                                }
                            }
                        }
                        if hintLevel >= 2 {
                            ForEach(Array(hints.nudges.enumerated()), id: \.offset) { _, line in
                                Label { linked(line).bold() } icon: { Image(systemName: "lightbulb") }
                            }
                        }
                    }
                    if hintLevel == 1 && !hints.nudges.isEmpty {
                        explainButton(Text("Give me a hint"), systemImage: "lightbulb") { hintLevel = 2 }
                    }
                }
            }
        }
    }

    /// #346: the solved card's reason — the solution set against the move played in the game.
    @ViewBuilder
    private func solvedWhyPanel(_ x: ExplanationPacket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            (moverName == nil ? Text("Why this beats the move you played")
                              : Text("Why this beats the move played"))
                .font(.caption.bold()).foregroundStyle(ChromeKit.inkDim(0.6))
            whyPanel(x, compact: false)
        }
    }

    @ViewBuilder
    private func whyPanel(_ x: ExplanationPacket, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                explainButton(Text("Why?"), systemImage: showWhy ? "info.circle.fill" : "info.circle") {
                    showWhy.toggle()
                }
            }
            if !compact || showWhy, let voc = explainVocabulary {
                let why = ExplanationText.render(x, vocabulary: voc, language: explainLanguage)
                let plain = ExplanationSimple.why(x, vocabulary: voc, language: explainLanguage)
                explainCard {
                    if let plain {
                        linked(plain)
                        detailToggle
                    }
                    if plain == nil || showDetail {
                        linked(why.headline).bold()
                        ForEach(Array(why.sentences.dropFirst().enumerated()), id: \.offset) { _, line in
                            linked(line).foregroundStyle(plain == nil ? ChromeTheme.ink : ChromeKit.inkDim(0.75))
                        }
                    }
                }
            }
        }
    }

    /// "More detail ›" — opens the explanation's facts with numbers under the plain line.
    private var detailToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { showDetail.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text("More detail")
                // forward = right, left under Persian; down while open
                Image(systemName: showDetail ? "chevron.down" : "chevron.forward")
                    .font(.caption.bold())
            }
            .font(.callout.bold())
            .foregroundStyle(ChromeKit.inkDim(0.7))
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func explainButton(_ title: Text, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { title } icon: { Image(systemName: systemImage) }
                .font(.callout.bold())
                .foregroundStyle(ChromeTheme.ink)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    /// The glossary popover opens below the card; the App Store scene (#351) opens it above,
    /// where the scrolled phone card leaves room.
    private var termArrowEdge: Edge {
        #if DEBUG
        if ScreenshotScenes.glossaryTerm != nil { return .bottom }
        #endif
        return .top
    }

    private func explainCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .font(.callout)
            .foregroundStyle(ChromeTheme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .chromeCard(padding: 12)
            // #348: a tapped term opens its definition here (a popover on the phone too).
            .popover(item: $openTerm, attachmentAnchor: .rect(.bounds), arrowEdge: termArrowEdge) { term in
                GlossaryPopover(term: term)
            }
    }

    /// One explanation sentence with its glossary terms as subtle links (#348).
    private func linked(_ text: String) -> LinkedExplanationText {
        LinkedExplanationText(text: text,
                              terms: Glossary.terms(vocabulary: explainVocabulary, language: explainLanguage),
                              onTerm: { openTerm = $0 })
    }

    /// The scores behind the drill (#114): the move you originally played and its win
    /// chance, your latest attempt and its win chance, and — once revealed — the best
    /// move with the gap. Mirrors the review's number language. A row leads with a
    /// swatch **only while its mark is drawn on the board** (#232), else an empty
    /// swatch-sized gap so the rows stay aligned: the game move grey dashed while its
    /// ghost shows (amber when the solution compares it), your attempt amber while the
    /// solution compares it, the best blue in the solution.
    @ViewBuilder
    private var movesPanel: some View {
        let marks = solutionMarks
        VStack(alignment: .leading, spacing: 6) {
            moveRow(label: moverName.map { Text("\($0) played") } ?? Text("You played"),
                    move: notation(eval.playedMove),
                    pct: Double(eval.playedScore),
                    style: ghostDrawn ? .ghost
                        : (lastAttempt == nil && marks.played ? .played : nil))
            if let lastAttempt, let s = lastAttemptScore {
                moveRow(label: Text("You tried"), move: notation(lastAttempt),
                        pct: Double(s), style: marks.played ? .played : nil)
            }
            if showingSolution {
                moveRow(label: Text("Best move"), move: notation(eval.bestMove),
                        pct: Double(eval.bestScore), style: marks.best ? .best : nil)
                gapLine
                    .font(.caption).foregroundStyle(ChromeKit.inkDim(0.55))
            }
        }
    }

    /// How far the best is ahead of the move the board compares it with (#232).
    @ViewBuilder
    private var gapLine: some View {
        if lastAttempt != nil, let tried = lastAttemptScore {
            let gap = scale.lossGap(Double(eval.bestScore - tried))
            if scale.isEquity {
                Text("\(gap) points vs your try")
            } else {
                Text("\(gap) win chance vs your try")
            }
        } else {
            let gap = scale.lossGap(Double(eval.bestScore - eval.playedScore))
            if moverName != nil {
                // The opponent's move (#315).
                if scale.isEquity {
                    Text("\(gap) points vs the move played")
                } else {
                    Text("\(gap) win chance vs the move played")
                }
            } else if scale.isEquity {
                Text("\(gap) points vs your move")
            } else {
                Text("\(gap) win chance vs your move")
            }
        }
    }

    private func moveRow(label: Text, move: MoveNotation, pct: Double,
                         style: MoveMarkStyle?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if let style {
                MoveMarkSwatch(style: style)
            } else {
                Color.clear.frame(width: MoveMarkSwatch.size.width, height: MoveMarkSwatch.size.height)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                label.font(.caption).foregroundStyle(ChromeKit.inkDim(0.55))
                MoveNotationLine(notation: move, font: .callout.bold(), color: ChromeTheme.ink)
                Text("\(percent(pct))").font(.caption.monospacedDigit()).foregroundStyle(ChromeKit.inkDim(0.5))
            }
        }
    }

    /// Win chance vs equity for the drilled game's rules (#143).
    private var scale: EvalScale { EvalScale(variant: session.game.variant) }
    private func percent(_ p: Double) -> String { scale.value(p) }

    /// A move from the drilled position in readable notation (#178).
    private func notation(_ move: [[Int]]) -> MoveNotation {
        MoveNotation.describe(move, die1: eval.die1, die2: eval.die2, mover: eval.mover,
                              stacks: eval.boardStacks, config: session.game.board.config)
    }

    /// The card's actions, with the game's Undo/Done pair (`UndoDoneButtons`) beneath
    /// them — at the bottom, where the game keeps it. Undo takes back half-moves of the
    /// attempt being built (never graded, never a previous card); it greys out with
    /// nothing built and while an attempt is held (that one is reset by "Try again").
    /// `alignment` follows the column: leading in a side panel/rail, centred under the
    /// board in portrait.
    private func controls(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 10) {
            cardActions
            UndoDoneButtons(session: session)
                .environment(\.boardFlipped, flipped)
        }
    }

    @ViewBuilder
    private var cardActions: some View {
        HStack(spacing: 16) {
            if solved || showingSolution {
                // Solved (#346) or the solution shown: the result stays on the board and
                // the player moves on with Next.
                Button("Next →", action: onAdvance)
                    .buttonStyle(DrillButton(tint: ChromeTheme.doneTint))
            } else if awaitingRetry {
                // An attempt is held on the board: reset to retry, or reveal the answer.
                Button("Try again", action: onTryAgain)
                    .buttonStyle(DrillButton(tint: ChromeTheme.doneTint))
                Button("Show solution", action: onShowSolution)
                    .buttonStyle(DrillButton(tint: ChromeTheme.undoTint))
            } else {
                // Before the first attempt.
                Button("Show solution", action: onShowSolution)
                    .buttonStyle(DrillButton(tint: ChromeTheme.undoTint))
                Button("Skip", action: onAdvance)
                    .buttonStyle(DrillButton(tint: ChromeTheme.undoTint))
            }
        }
    }
}

/// Caramel pill matching the in-game control buttons.
private struct DrillButton: ButtonStyle {
    let tint: SColor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.bold())
            .padding(.horizontal, 18).padding(.vertical, 9)
            .background(tint.opacity(configuration.isPressed ? 0.45 : 0.22))
            .cornerRadius(10)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.6), lineWidth: 1))
            .foregroundStyle(ChromeTheme.ink)
    }
}

private enum DrillTint {
    static let correct = SColor(light: 0x6a8a4a, dark: 0x86c46c)   // olive-green
    static let close = SColor(light: 0xa87a3e, dark: 0xe09a42)     // amber
    static let wrong = SColor(light: 0xa83a2a, dark: 0xff8d72)     // deep red
}

// MARK: - Previews

#Preview("Drilling") {
    let board = GameBoard()
    board.initializeBoard()
    let eval = PlyEvaluation(
        plyNumber: 5, die1: 6, die2: 5,
        boardStacks: board.points.map(\.pieces), mover: .white,
        playedMove: [[1, 7]], playedScore: 0.42,
        bestMove: [[1, 12]], bestScore: 0.58
    )
    return DrillView(previewModel: DrillModel(preview: .drilling, blunders: [eval]))
}

#Preview("No blunders") {
    DrillView(previewModel: DrillModel(preview: .empty))
}

#Preview("Complete") {
    DrillView(previewModel: DrillModel(preview: .complete(.init(solved: 3, skipped: 1, total: 4))))
}
