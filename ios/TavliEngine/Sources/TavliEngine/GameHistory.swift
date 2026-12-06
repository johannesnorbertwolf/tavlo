import Foundation

// The game history: every finished game, kept for good with its analysis, so any game
// can be reviewed and drilled again at any time. Stored by `GameLogStore` (one file per
// game, `GameSave` as the wire format); this file holds what the history adds on top —
// who the game was against and how it fits a series (`GameHistoryInfo`), the list's
// view of an entry (`GameLogMetadata.result` etc.), the "where was I" point that brings
// a review or drill back after a relaunch / crash (`ReviewResumePoint` +
// `ReviewResumeStore`), and the online import (`OnlineMatchPayload.historySaves`).

// MARK: - Per-game info

/// Who a finished game was against.
public enum GameHistoryKind: String, Codable, Sendable {
    /// You vs the computer on this device.
    case computer
    /// Two players on this device (pass and play).
    case twoPlayer
    /// Online, against a person.
    case online
}

/// The series a game was part of.
public enum GameHistorySeries: String, Codable, Sendable {
    case bestOfThree
    case fullTavli
}

/// What the history knows about a game beyond its record (stored as `GameSave.logInfo`).
/// Optional on disk: entries logged before the history have none, and
/// `GameHistoryInfo.derived(from:)` fills it in from the save (computer or two players).
public struct GameHistoryInfo: Codable, Equatable, Sendable {
    public var kind: GameHistoryKind
    /// The local player's colour (raw `Color`): the human vs the computer, your seat
    /// online, White for two players (the board faces White).
    public var localColor: String
    /// The online opponent's display name.
    public var opponentName: String?
    /// Online: the match and the game's 0-based index in it.
    public var matchID: String?
    public var gameIndex: Int?
    /// The series the game belongs to, and its 1-based number in it.
    public var series: GameHistorySeries?
    public var gameNumber: Int?
    /// The background analysis has nothing left to do for this game (set by the service
    /// when it writes a complete job). `nil`/`false` = analyse it again when there is time.
    public var analysisComplete: Bool?

    public init(kind: GameHistoryKind, localColor: Color, opponentName: String? = nil,
                matchID: String? = nil, gameIndex: Int? = nil,
                series: GameHistorySeries? = nil, gameNumber: Int? = nil,
                analysisComplete: Bool? = nil) {
        self.kind = kind
        self.localColor = localColor.rawValue
        self.opponentName = opponentName
        self.matchID = matchID
        self.gameIndex = gameIndex
        self.series = series
        self.gameNumber = gameNumber
        self.analysisComplete = analysisComplete
    }

    /// The local player's colour (White when unreadable).
    public var local: Color { Color(rawValue: localColor) ?? .white }

    /// Info for an entry logged without any (before the history): a computer side means
    /// you played the other colour; none means two players (online games were never
    /// logged before the history).
    public static func derived(from save: GameSave) -> GameHistoryInfo {
        if let ai = save.aiColor.flatMap(Color.init(rawValue:)) {
            return GameHistoryInfo(kind: .computer, localColor: ai.opponent)
        }
        return GameHistoryInfo(kind: .twoPlayer, localColor: .white)
    }
}

public extension GameSave {
    /// The save's history info, derived for entries logged before the history.
    var resolvedLogInfo: GameHistoryInfo { logInfo ?? GameHistoryInfo.derived(from: self) }
}

// MARK: - The list's view of an entry

/// How a finished game ended, from the local player's side.
public enum GameHistoryResult: Equatable, Sendable {
    case won
    case lost
    case draw
    /// Two players: which colour won.
    case winner(Color)
    /// No result recorded (never written by the app; tolerated on read).
    case unknown
}

public extension GameLogMetadata {
    /// The result as the history list shows it.
    var result: GameHistoryResult {
        if isDraw { return .draw }
        guard let winner = outcome.flatMap(Color.init(rawValue:)) else { return .unknown }
        if info.kind == .twoPlayer { return .winner(winner) }
        return winner == info.local ? .won : .lost
    }

    /// The local player's colour (the side a review shows as "you").
    var localColor: Color { info.local }

    /// Whether the analysis still has work to do for this game.
    var needsAnalysis: Bool { hasMoves && info.analysisComplete != true }
}

// MARK: - Where was I (review / drill)

/// The review or drill on screen, written as it changes so a relaunch — after a crash,
/// the system ending the app in the background, or a language switch in the iOS
/// Settings (which always ends the app) — opens it again where it was. Versioned; a
/// newer version than this build knows is ignored.
public struct ReviewResumePoint: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public enum Screen: String, Codable, Sendable { case review, drill }

    /// The drill's progress: whose mistakes, the card on screen (by ply, so a deeper
    /// analysis that adds or drops cards still lands on the right position), the tally.
    public struct Drill: Codable, Equatable, Sendable {
        public var scope: DrillScope
        public var cardPly: Int
        public var solved: Int
        public var skipped: Int

        public init(scope: DrillScope, cardPly: Int, solved: Int = 0, skipped: Int = 0) {
            self.scope = scope
            self.cardPly = cardPly
            self.solved = solved
            self.skipped = skipped
        }

        /// The card to reopen among the drill's positions (`plies`, play order): the
        /// one at `cardPly`, else the next one after it, else the last.
        public func cardIndex(in plies: [Int]) -> Int {
            guard !plies.isEmpty else { return 0 }
            return plies.firstIndex { $0 >= cardPly } ?? plies.count - 1
        }
    }

    public var version: Int
    public var gameId: UUID
    public var screen: Screen
    /// The review's move on screen (`plyNumber`), `nil` = its first.
    public var selectedPly: Int?
    public var drill: Drill?
    /// How often a launch has restored this point without the app settling since — a
    /// crash loop guard (`ReviewResumeStore.takeForRestore`).
    public var restoreAttempts: Int

    public init(gameId: UUID, screen: Screen = .review, selectedPly: Int? = nil,
                drill: Drill? = nil, restoreAttempts: Int = 0) {
        self.version = Self.currentVersion
        self.gameId = gameId
        self.screen = screen
        self.selectedPly = selectedPly
        self.drill = drill
        self.restoreAttempts = restoreAttempts
    }
}

/// The one `ReviewResumePoint` on disk (a small JSON file; synchronous, atomic writes
/// so a crash right after a change still finds it).
public final class ReviewResumeStore: @unchecked Sendable {
    public let fileURL: URL
    /// A point restored this many times without the app settling is dropped, so a
    /// review that crashes on open can't trap the app in a crash loop.
    public static let maxRestoreAttempts = 2

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The app's point: `Application Support/ReviewResume.json`.
    public static func `default`() -> ReviewResumeStore {
        ReviewResumeStore(fileURL: GameLogStore.applicationSupport()
            .appendingPathComponent("ReviewResume.json"))
    }

    public func load() -> ReviewResumePoint? {
        guard let data = try? Data(contentsOf: fileURL),
              let point = try? JSONDecoder().decode(ReviewResumePoint.self, from: data),
              point.version <= ReviewResumePoint.currentVersion else { return nil }
        return point
    }

    /// Write `point` (a live change: the app is running, so the crash guard resets).
    public func save(_ point: ReviewResumePoint) {
        var p = point
        p.version = ReviewResumePoint.currentVersion
        p.restoreAttempts = 0
        write(p)
    }

    /// Change the stored point for `gameId` (no-op when another game's point, or none,
    /// is stored).
    public func update(gameId: UUID, _ change: (inout ReviewResumePoint) -> Void) {
        guard var p = load(), p.gameId == gameId else { return }
        change(&p)
        save(p)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// The point to restore at launch, counting the attempt; `nil` (and the point
    /// dropped) when there is none, it is unreadable, or earlier restores of it never
    /// settled (`maxRestoreAttempts`).
    public func takeForRestore() -> ReviewResumePoint? {
        guard var p = load() else {
            clear()
            return nil
        }
        guard p.restoreAttempts < Self.maxRestoreAttempts else {
            clear()
            return nil
        }
        p.restoreAttempts += 1
        write(p)
        return p
    }

    /// The restored screen is up and running: reset the crash guard.
    public func markSettled() {
        guard var p = load(), p.restoreAttempts != 0 else { return }
        p.restoreAttempts = 0
        write(p)
    }

    private func write(_ point: ReviewResumePoint) {
        guard let data = try? JSONEncoder().encode(point) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Online games

public extension OnlineMatchPayload {
    /// The match's finished games as history entries (the lobby's import of matches that
    /// ended while this device wasn't watching): each with its stable per-game id, the
    /// local seat (the colour the opponent doesn't play), the opponent's name and the
    /// series. Empty when the local seat can't be told.
    func historySaves(matchID: String, opponentPlayerID: String?, opponentName: String?,
                      finishedAt: Date) -> [GameSave] {
        guard let opponentPlayerID, let theirs = color(forPlayerID: opponentPlayerID) else { return [] }
        let local = theirs.opponent
        return games.indices.compactMap { i -> GameSave? in
            guard games[i].isComplete else { return nil }
            let record = gameRecord(forGameIndex: i, matchID: matchID)
            var save = GameSave(record: record, name: "", savedAt: finishedAt)
            save.logInfo = GameHistoryInfo.online(localColor: local, opponentName: opponentName,
                                                  matchID: matchID, gameIndex: i,
                                                  isSeries: targetWins > 1)
            return save
        }
    }
}

public extension GameHistoryInfo {
    /// An online game's info: game `gameIndex` (0-based) of match `matchID`.
    static func online(localColor: Color, opponentName: String?, matchID: String,
                       gameIndex: Int, isSeries: Bool) -> GameHistoryInfo {
        GameHistoryInfo(kind: .online, localColor: localColor, opponentName: opponentName,
                        matchID: matchID, gameIndex: gameIndex,
                        series: isSeries ? .bestOfThree : nil,
                        gameNumber: isSeries ? gameIndex + 1 : nil)
    }
}
