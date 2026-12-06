import SwiftUI
import TavliEngine


/// The game history, app side: the shared stores, logging (offline game over, online
/// games), the launch-time analysis catch-up, the restored review, and the "My games"
/// sheet (games in progress + every finished game, each opening its review and drill).
/// Storage and rules live in the engine (`GameLogStore`, `GameHistoryInfo`,
/// `ReviewResumeStore`).
@MainActor
enum GameHistory {
    /// Every finished game (`Application Support/GameHistory`).
    static let store = GameLogStore.default()
    /// The review / drill on screen, for a relaunch.
    static let resume = ReviewResumeStore.default()

    /// Move the pre-history log (`Documents/GameLog`) in. Once per launch, before anything
    /// reads the history (`App.init`).
    nonisolated static func migrate() {
        GameLogStore.default().importLegacy(from: GameLogStore.legacyDirectory)
    }

    // ── Logging ──────────────────────────────────────────────────────────────

    /// Log an online match's finished games (once each), carrying the analysis that ran
    /// during play, so they are in the history and the background analysis saves into
    /// them from now on.
    static func logOnline(_ records: [GameRecord], localColor: TavliEngine.Color, opponentName: String?,
                          matchID: String, isSeries: Bool) {
        for (i, record) in records.enumerated() where !store.contains(gameId: record.gameId) {
            let entries = AnalysisService.app.existingJob(for: record.gameId)?.entries ?? []
            var save = GameSave(record: record, name: "", analysis: entries.isEmpty ? nil : entries)
            save.logInfo = .online(localColor: localColor, opponentName: opponentName,
                                   matchID: matchID, gameIndex: i, isSeries: isSeries)
            _ = try? store.appendIfAbsent(save)
        }
    }

    // ── Analysis catch-up ────────────────────────────────────────────────────

    /// How many unfinished analyses one launch picks up (newest first). The rest follow
    /// on later launches, or at once when their review is opened.
    static let catchUpLimit = 5

    /// Hand the newest games whose analysis never finished (the app was left or ended
    /// while it ran) back to the background analysis; it continues from what was saved.
    static func catchUpAnalysis() async {
        let available = Set(GameVariants.all.filter { ModelCatalog.main.isAvailable($0) }.map(\.id))
        let store = self.store
        let limit = catchUpLimit
        let pending = await Task.detached(priority: .utility) {
            store.pendingAnalysis(limit: limit) { available.contains($0.variantID) }
        }.value
        for save in pending { AnalysisService.app.analyseIfNeeded(save.record) }
    }

    // ── Opening a finished game ──────────────────────────────────────────────

    /// A logged game ready for its review, or `nil` when it isn't logged.
    static func reviewItem(gameId: UUID, restore: ReviewResumePoint? = nil) -> HistoryReviewItem? {
        guard let save = store.load(gameId: gameId) else { return nil }
        let info = save.resolvedLogInfo
        return HistoryReviewItem(record: save.record, localColor: info.local,
                                 opponentName: info.kind == .online
                                    ? (info.opponentName ?? String(localized: "Opponent")) : nil,
                                 restore: restore)
    }

    /// The review / drill to bring back at launch, or `nil`. Never for a DEBUG scene or
    /// UI test launch, and never twice in one run.
    static func restoredReview() -> HistoryReviewItem? {
        guard !didRestore else { return nil }
        didRestore = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains(where: { $0.hasPrefix("-debug") || $0.hasPrefix("-screenshot") || $0.hasPrefix("-uiTest") }) {
            return nil
        }
        guard let point = resume.takeForRestore() else { return nil }
        guard let item = reviewItem(gameId: point.gameId, restore: point) else {
            resume.clear()   // not a logged game (a sample): nothing to bring back
            return nil
        }
        // Up and running for a while: the crash guard resets.
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            resume.markSettled()
        }
        return item
    }

    private static var didRestore = false
}

/// A finished game opened from the history (or restored at launch).
struct HistoryReviewItem: Identifiable {
    var id: UUID { record.gameId }
    let record: GameRecord
    let localColor: TavliEngine.Color
    /// The online opponent's name; `nil` vs the computer and for two players.
    let opponentName: String?
    /// Where the review / drill was when the app ended (`nil` = a fresh open).
    let restore: ReviewResumePoint?
}

/// The full-screen review of a history game.
struct HistoryReviewScreen: View {
    let item: HistoryReviewItem

    var body: some View {
        GameReviewView(record: item.record,
                       agent: AnalysisService.app.agent(for: item.record.replayConfig),
                       humanColor: item.localColor,
                       opponentName: item.opponentName,
                       restore: item.restore)
    }
}

// ── The "My games" sheet ──────────────────────────────────────────────────────

/// "My games" (was "Saved games"): the games in progress (the last game + manual saves,
/// tap to continue) and every finished game, newest first (tap for its review and drill).
struct MyGamesSheet: View {
    let saveStore: SaveStore
    let onResume: (SaveMetadata) -> Void
    let onReview: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var saves: [SaveMetadata] = []
    @State private var finished: [GameLogMetadata] = []
    @State private var loaded = false

    var body: some View {
        ZStack {
            ChromeKit.pageColor.ignoresSafeArea()
            VStack(spacing: 16) {
                HStack {
                    Text("My games")
                        .font(ChromeType.title3.bold())
                        .foregroundStyle(ChromeTheme.ink)
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(ChromeButton(role: .secondary))
                }
                if loaded && saves.isEmpty && finished.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(ChromeType.title2)
                        Text("No games yet")
                            .font(ChromeType.body.weight(.semibold))
                        Text("Every game you finish is kept here, with its review and drill.")
                            .font(ChromeType.caption)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(ChromeKit.inkSecondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if !saves.isEmpty {
                                sectionHeader("In progress")
                                ForEach(saves) { meta in
                                    SavedGameRow(meta: meta,
                                                 onResume: { onResume(meta) },
                                                 onDelete: meta.isAutosave ? nil : { delete(meta) })
                                }
                            }
                            if !finished.isEmpty {
                                sectionHeader("Finished")
                                    .padding(.top, saves.isEmpty ? 0 : 8)
                                ForEach(finished) { meta in
                                    HistoryGameRow(meta: meta) { onReview(meta.gameId) }
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .accessibilityIdentifier("myGamesList")
                }
            }
            .padding(ChromeType.isCompact ? 16 : 24)
            .frame(maxWidth: 560)
        }
        .presentationDragIndicator(.visible)
        .task { await reload() }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(ChromeType.subheadline.weight(.semibold))
            .foregroundStyle(ChromeKit.inkSecondary)
            .padding(.horizontal, 4)
    }

    private func reload() async {
        saves = saveStore.list()
        let store = GameHistory.store
        // Reading every entry is file IO: off the main thread.
        finished = await Task.detached(priority: .userInitiated) { store.list() }.value
        loaded = true
    }

    private func delete(_ meta: SaveMetadata) {
        try? saveStore.delete(filename: meta.filename)
        saves = saveStore.list()
    }
}

/// One finished game: result, variant (+ wolf tag for house rules), who it was against
/// and when, a ⚖ when a handicap was on; tap opens the review.
struct HistoryGameRow: View {
    let meta: GameLogMetadata
    let onOpen: () -> Void

    private var variant: GameVariantSetting { GameVariantSetting(variantID: meta.variantID) }
    private var canReview: Bool { meta.hasMoves }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(ChromeType.title3)
                    .foregroundStyle(iconTint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(HistoryCopy.title(meta))
                            .font(ChromeType.body.weight(.semibold))
                            .foregroundStyle(CaramelPalette.frameText)
                        if meta.hasHandicap {
                            Image(systemName: "scalemass")
                                .font(ChromeType.caption)
                                .foregroundStyle(ChromeKit.inkSecondary)
                                .accessibilityLabel("Handicap")
                        }
                    }
                    Text(HistoryCopy.opponent(meta))
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                    Text(HistoryCopy.when(meta))
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                }
                Spacer(minLength: 0)
                if canReview {
                    DirectionalSymbol("chevron.right")
                        .font(ChromeType.callout.bold())
                        .foregroundStyle(ChromeKit.inkSecondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ChromeKit.cardColor)
            .cornerRadius(ChromeKit.buttonRadius)
            .shadow(color: ChromeKit.cardShadow, radius: 5, x: 0, y: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canReview)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch meta.result {
        case .won: return "trophy.fill"
        case .lost: return "flag.fill"
        case .draw: return "equal.circle.fill"
        case .winner, .unknown: return "person.2.fill"
        }
    }

    private var iconTint: SwiftUI.Color {
        meta.result == .won ? ChromeTheme.undoTint : ChromeKit.inkDim(0.7)
    }
}

/// The history row's wording.
enum HistoryCopy {
    /// "You won · Plakoto", "Red wins · Fevga", "Draw · Plakoto · House rules" (+ "· 2 points").
    static func title(_ meta: GameLogMetadata) -> String {
        let result: String
        switch meta.result {
        case .won: result = String(localized: "You won")
        case .lost: result = String(localized: "You lost")
        case .draw: result = String(localized: "Draw")
        case .winner(let c): result = String(localized: "\(ChromeTheme.displayName(c)) wins")
        case .unknown: result = String(localized: "Finished")
        }
        var title = String(localized: "\(result) · \(GameVariantSetting(variantID: meta.variantID).name)")
        if let points = meta.points, points > 1, meta.result != .draw {
            title = String(localized: "\(title) · \(String(localized: "Double game · 2 points"))")
        }
        return title
    }

    /// "Computer · Level 6", "Two players", "Alex", plus the series: "… · Best of 3 · Game 2",
    /// "… · Full Tavli · Game 2".
    static func opponent(_ meta: GameLogMetadata) -> String {
        var who: String
        switch meta.info.kind {
        case .computer:
            who = String(localized: "Computer")
            if let level = meta.aiLevel {
                who = String(localized: "\(who) · \(AILevelCopy.name(level))")
            }
        case .twoPlayer:
            who = String(localized: "Two players")
        case .online:
            who = meta.info.opponentName ?? String(localized: "Opponent")
        }
        if let series = meta.info.series {
            let name = series == .fullTavli ? String(localized: "Full Tavli") : String(localized: "Best of 3")
            who = String(localized: "\(who) · \(name)")
            if let n = meta.info.gameNumber {
                who = String(localized: "\(who) · \(String(localized: "Game \(n)"))")
            }
        }
        return who
    }

    /// "6 Dec 2026 at 16:40 · 23 moves".
    static func when(_ meta: GameLogMetadata) -> String {
        let date = dateFormatter.string(from: meta.playedAt)
        let moves = meta.plyCount == 1 ? String(localized: "1 move")
                                       : String(localized: "\(meta.plyCount) moves")
        return String(localized: "\(date) · \(moves)")
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

/// One game in progress: name + subtitle (variant, when, how many moves), tap to continue;
/// a trailing delete for manual saves (the last game is cleared by finishing it).
struct SavedGameRow: View {
    let meta: SaveMetadata
    let onResume: () -> Void
    let onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onResume) {
                HStack(spacing: 12) {
                    Image(systemName: meta.isAutosave ? "arrow.clockwise.circle.fill" : "doc.fill")
                        .font(ChromeType.title3)
                        .foregroundStyle(meta.isAutosave ? ChromeTheme.undoTint : ChromeKit.inkDim(0.7))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meta.isAutosave ? String(localized: "Continue last game") : meta.name)
                            .font(ChromeType.body.weight(.semibold))
                            .foregroundStyle(CaramelPalette.frameText)
                        Group {
                            Text(SaveCopy.mode(meta))
                            Text(SaveCopy.detail(meta))
                        }
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // A vs-AI save of a variant whose model isn't bundled can't be resumed
            // without a silently random opponent (#143).
            .disabled(!SaveCopy.resumable(meta))
            .opacity(SaveCopy.resumable(meta) ? 1 : 0.5)
            if !SaveCopy.resumable(meta) { AIUnavailableBadge() }

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(ChromeType.body)
                        .foregroundStyle(ChromeKit.inkSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(ChromeKit.cardColor)
        .cornerRadius(ChromeKit.buttonRadius)
        .shadow(color: ChromeKit.cardShadow, radius: 5, x: 0, y: 2)
    }
}

/// Shared save-row wording + the resumability gate (#143/#144).
enum SaveCopy {
    /// A vs-AI save needs its variant's model; a vs-AI Full Tavli save every leg's.
    static func resumable(_ meta: SaveMetadata) -> Bool {
        guard meta.isVsAI else { return true }
        if let ft = meta.fullTavli { return ft.isAIAvailable() }
        return AppSettings.aiAvailable(GameVariantSetting(variantID: meta.variantID))
    }

    /// "Plakoto · House rules", "Fevga · two players", "Full Tavli · Portes" — the save's
    /// own rule set (#258), never the current switch.
    static func mode(_ meta: SaveMetadata) -> String {
        let variant = GameVariantSetting(variantID: meta.variantID)
        let mode = meta.isVsAI ? variant.name
                               : String(localized: "\(variant.name) · two players")
        return meta.fullTavli != nil ? String(localized: "Full Tavli · \(mode)") : mode
    }

    /// "17 Nov 2026 at 10:02 · 12 moves".
    static func detail(_ meta: SaveMetadata) -> String {
        let when = HistoryCopy.dateFormatter.string(from: meta.savedAt)
        let moves = meta.plyCount == 1 ? String(localized: "1 move")
                                       : String(localized: "\(meta.plyCount) moves")
        return String(localized: "\(when) · \(moves)")
    }
}
