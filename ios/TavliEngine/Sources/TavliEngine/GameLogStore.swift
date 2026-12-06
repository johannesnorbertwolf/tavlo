import Foundation

/// Lightweight description of a logged game, for the history list (#104; the game
/// history adds variant, result, opponent and analysis state). Mirrors `SaveMetadata`.
public struct GameLogMetadata: Equatable, Identifiable {
    public var id: UUID { gameId }
    public let gameId: UUID
    public let filename: String
    public let name: String
    /// When the game finished (the entry's `savedAt`).
    public let playedAt: Date
    /// The winner's raw `Color` value ("W"/"B"), `"draw"`, or `nil` if the game was
    /// logged without a decided outcome.
    public let outcome: String?
    /// The side the AI played, raw `Color` value, or `nil` for human-vs-human.
    public let aiColor: String?
    public let plyCount: Int
    /// Whether any analysis has been written for this game.
    public let hasAnalysis: Bool
    /// `GameVariant.id` of the game's rules.
    public var variantID: String = GameVariants.defaultID
    /// A drawn game.
    public var isDraw: Bool = false
    /// Points the result was worth (2-point variants only).
    public var points: Int? = nil
    /// The game was played with a handicap (#148).
    public var hasHandicap: Bool = false
    /// The computer's level (vs-computer games since #231).
    public var aiLevel: Int? = nil
    /// Who it was against, its series, analysis state (derived for older entries).
    public var info: GameHistoryInfo = GameHistoryInfo(kind: .twoPlayer, localColor: .white)
    /// Some ply moved a checker (a review has something to show).
    public var hasMoves: Bool = false
}

/// Append-only log of **every** finished game (#104) — the game history — one JSON file
/// per game under `directory` (the app uses `Application Support/GameHistory`; it was
/// `Documents/GameLog` until the history, and `importLegacy(from:)` moves those in). Distinct from the `SaveStore`
/// autosave slot — that keeps only the last in-progress game for resume, whereas the
/// log keeps every completed game and is never pruned by default. Reuses `GameSave`
/// as the wire format, so a logged game is itself replayable; post-game analysis is
/// patched back in via `attachAnalysis` and read back on a later review/drill so it
/// never recomputes.
///
/// All IO is synchronous, matching `SaveStore` (the end-of-game append must complete
/// before the app suspends).
public final class GameLogStore: @unchecked Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The app's history: `Application Support/GameHistory`.
    public static func `default`() -> GameLogStore {
        GameLogStore(directory: applicationSupport().appendingPathComponent("GameHistory", isDirectory: true))
    }

    /// Where the log lived before the history (`Documents/GameLog`).
    public static var legacyDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GameLog", isDirectory: true)
    }

    /// The app's Application Support directory.
    public static func applicationSupport() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    // ── Migration ──────────────────────────────────────────────────────────────

    /// Move every readable game of an older log directory (`legacyDirectory`) into this
    /// store: a game not here yet is moved as is; one already here keeps the deeper
    /// analysis of both (`AnalysisEntry.merge`) and the old file goes. Unreadable files
    /// stay where they are (never deleted). The old directory is removed once empty.
    /// Returns how many games were brought over. Safe to call on every launch.
    @discardableResult
    public func importLegacy(from legacy: URL) -> Int {
        let fm = FileManager.default
        guard legacy.standardizedFileURL != directory.standardizedFileURL,
              let urls = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)
        else { return 0 }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var moved = 0
        for url in urls where url.pathExtension == "json" {
            guard let save = try? read(url), let id = save.gameId else { continue }
            let dest = directory.appendingPathComponent(Self.filename(for: id))
            if let existing = try? read(dest) {
                var merged = existing
                let analysis = AnalysisEntry.merge(save.analysis ?? [], existing.analysis ?? [])
                merged.analysis = analysis.isEmpty ? nil : analysis
                guard (try? write(merged, gameId: id)) != nil else { continue }
                try? fm.removeItem(at: url)
            } else {
                guard (try? fm.moveItem(at: url, to: dest)) != nil else { continue }
            }
            moved += 1
        }
        if let left = try? fm.contentsOfDirectory(atPath: legacy.path), left.isEmpty {
            try? fm.removeItem(at: legacy)
        }
        return moved
    }

    /// The per-game filename for a stable game id. One file per game id, so a re-log
    /// of the same game (e.g. analysis write-back) overwrites in place rather than
    /// duplicating.
    public static func filename(for gameId: UUID) -> String {
        "game-\(gameId.uuidString).json"
    }

    // ── Writing ────────────────────────────────────────────────────────────────

    /// Append (or overwrite by game id) a finished game. Called from the end-of-game
    /// hook for every game, regardless of outcome or manual save. The `gameId` must be
    /// set on the record (it always is for a live session); a `save` lacking one is
    /// given a fresh id so the write still lands somewhere addressable.
    @discardableResult
    public func append(_ save: GameSave) throws -> UUID {
        let id = save.gameId ?? UUID()
        var stamped = save
        stamped.gameId = id
        try write(stamped, gameId: id)
        return id
    }

    /// Log `save` unless its game is already logged (the online history: a game may be
    /// seen again on every reopen of its match; the first write stays, analysis merges
    /// in through `mergeAnalysis`). Returns whether it was written.
    @discardableResult
    public func appendIfAbsent(_ save: GameSave) throws -> Bool {
        guard let id = save.gameId, !contains(gameId: id) else { return false }
        try append(save)
        return true
    }

    /// Whether game `gameId` is logged.
    public func contains(gameId: UUID) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(Self.filename(for: gameId)).path)
    }

    private func write(_ save: GameSave, gameId: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(save)
        try data.write(to: directory.appendingPathComponent(Self.filename(for: gameId)),
                       options: .atomic)
    }

    /// Patch the analysis of a logged game in place (#104), bumping it to schema v2.
    /// No-op-safe: if no entry exists for `gameId` (e.g. the log was cleared), nothing
    /// is written. Returns whether a matching entry was found and updated.
    ///
    /// Carries already-stored dice luck (#231) across: a new entry without `luck`
    /// inherits the stored entry's for the same ply and played move, and stored
    /// luck-only pass entries are kept — so re-attaching a fresh review (whose entries
    /// never carry luck) never throws the luck pass's work away.
    @discardableResult
    public func attachAnalysis(_ analysis: [AnalysisEntry], forGameId gameId: UUID) throws -> Bool {
        let url = directory.appendingPathComponent(Self.filename(for: gameId))
        guard var save = try? read(url) else { return false }
        save.analysis = Self.merge(analysis, keepingLuckFrom: save.analysis ?? [])
        try write(save, gameId: gameId)
        return true
    }

    /// Attach the dice-luck pass's result (#231) to a logged game's analysis
    /// (`[AnalysisEntry].withLuck`: moved plies gain `luck`, passes become luck-only
    /// entries). Same no-op-safe contract as `attachAnalysis`.
    @discardableResult
    public func attachLuck(_ luck: [PlyLuck], forGameId gameId: UUID) throws -> Bool {
        let url = directory.appendingPathComponent(Self.filename(for: gameId))
        guard var save = try? read(url) else { return false }
        save.analysis = (save.analysis ?? []).withLuck(luck, record: save.record)
        try write(save, gameId: gameId)
        return true
    }

    /// Merge the background analysis (#243) into a logged game: per ply the deeper entry
    /// wins and luck is kept from either side (`AnalysisEntry.merge`), so a write can
    /// never lose depth or luck already stored. Same no-op-safe contract as
    /// `attachAnalysis` (returns `false` when the game isn't logged).
    /// `complete`: the job has nothing left to do — the entry is marked so
    /// (`GameHistoryInfo.analysisComplete`) and no later launch analyses it again.
    @discardableResult
    public func mergeAnalysis(_ analysis: [AnalysisEntry], forGameId gameId: UUID,
                              complete: Bool = false) throws -> Bool {
        let url = directory.appendingPathComponent(Self.filename(for: gameId))
        guard var save = try? read(url) else { return false }
        save.analysis = AnalysisEntry.merge(save.analysis ?? [], analysis)
        if complete {
            var info = save.resolvedLogInfo
            info.analysisComplete = true
            save.logInfo = info
        }
        try write(save, gameId: gameId)
        return true
    }

    /// Mark a logged game's analysis complete (a job seeded from the log that had
    /// nothing left to do). Returns whether the game is logged.
    @discardableResult
    public func markAnalysisComplete(gameId: UUID) throws -> Bool {
        let url = directory.appendingPathComponent(Self.filename(for: gameId))
        guard var save = try? read(url) else { return false }
        guard save.logInfo?.analysisComplete != true else { return true }
        var info = save.resolvedLogInfo
        info.analysisComplete = true
        save.logInfo = info
        try write(save, gameId: gameId)
        return true
    }

    /// The newest `limit` logged games whose analysis isn't complete (and that moved a
    /// checker), filtered by `include` (e.g. "its model is bundled") — what a launch
    /// hands to the background analysis again, so a game left before its analysis
    /// finished is analysed after all (continuing from what was saved).
    public func pendingAnalysis(limit: Int,
                                where include: (GameLogMetadata) -> Bool = { _ in true }) -> [GameSave] {
        list()
            .filter { $0.needsAnalysis && include($0) }
            .prefix(limit)
            .compactMap { load(gameId: $0.gameId) }
    }

    /// The online matches with at least one logged game.
    public func loggedMatchIDs() -> Set<String> {
        Set(list().compactMap { $0.info.matchID })
    }

    /// `fresh` with luck carried over from `stored` (see `attachAnalysis`).
    static func merge(_ fresh: [AnalysisEntry], keepingLuckFrom stored: [AnalysisEntry]) -> [AnalysisEntry] {
        let old = Dictionary(stored.map { ($0.plyNumber, $0) }, uniquingKeysWith: { a, _ in a })
        var out = fresh.map { e -> AnalysisEntry in
            guard e.luck == nil, let o = old[e.plyNumber], o.playedMove == e.playedMove,
                  let luck = o.luck else { return e }
            return e.withLuck(luck)
        }
        let present = Set(out.map(\.plyNumber))
        out += stored.filter { $0.isPass && $0.luck != nil && !present.contains($0.plyNumber) }
        return out.sorted { $0.plyNumber < $1.plyNumber }
    }

    // ── Reading ────────────────────────────────────────────────────────────────

    /// Every logged game, newest first. Unreadable or incompatible files are skipped
    /// (same policy as `SaveStore.list()`).
    public func list() -> [GameLogMetadata] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }

        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> GameLogMetadata? in
                guard let save = try? read(url), let id = save.gameId else { return nil }
                return GameLogMetadata(
                    gameId: id,
                    filename: url.lastPathComponent,
                    name: save.name,
                    playedAt: save.savedAt,
                    outcome: save.outcome,
                    aiColor: save.aiColor,
                    plyCount: save.history.count,
                    hasAnalysis: save.analysis != nil,
                    variantID: save.variant,
                    isDraw: save.outcome == GameSave.drawOutcome,
                    points: save.points,
                    hasHandicap: save.handicap != nil,
                    aiLevel: save.aiLevel,
                    info: save.resolvedLogInfo,
                    hasMoves: save.history.contains { !$0.halfMoves.isEmpty }
                )
            }
            .sorted { $0.playedAt > $1.playedAt }
    }

    /// Load a logged game by id, or `nil` if absent/unreadable.
    public func load(gameId: UUID) -> GameSave? {
        try? read(directory.appendingPathComponent(Self.filename(for: gameId)))
    }

    /// The saved analysis for a game (#104), or `nil` if the game isn't logged or
    /// carries no analysis yet — so a review/drill knows whether it can skip
    /// re-analysis and reuse the cached result.
    public func analysis(forGameId gameId: UUID) -> [AnalysisEntry]? {
        load(gameId: gameId)?.analysis
    }

    public func delete(gameId: UUID) throws {
        try FileManager.default.removeItem(
            at: directory.appendingPathComponent(Self.filename(for: gameId)))
    }

    private func read(_ url: URL) throws -> GameSave {
        let data = try Data(contentsOf: url)
        let save = try Self.decoder.decode(GameSave.self, from: data)
        guard save.schemaVersion <= GameSave.currentSchemaVersion else {
            throw SaveStoreError.incompatibleSchema(save.schemaVersion)
        }
        return save
    }

    // ── Codable config (shared so reads and writes agree, matching SaveStore) ─────

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
