import Foundation
import XCTest
@testable import TavliEngine

// The game history: every finished game kept with its analysis (`GameLogStore` +
// `GameHistoryInfo`), the move from `Documents/GameLog`, the "analyse again" trigger
// for incomplete analysis, the review / drill resume point, and the online import.

private func tempDir(_ test: XCTestCase, _ name: String = "history") -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

/// Whole-second dates: `.iso8601` drops sub-seconds.
private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

private func save(id: UUID = UUID(), aiColor: String? = "B", outcome: String? = "W",
                  at date: Date = t0, analysis: [AnalysisEntry]? = nil,
                  info: GameHistoryInfo? = nil, moved: Bool = true) -> GameSave {
    var s = GameSave(schemaVersion: analysis == nil ? 1 : 2, gameId: id, name: "Game", savedAt: date, startingPlayer: "W",
                     aiColor: aiColor, outcome: outcome,
                     history: [PlyRecord(die1: 3, die2: 5, halfMoves: moved ? [[1, 4], [1, 6]] : [])],
                     analysis: analysis)
    s.logInfo = info
    return s
}

private func entry(_ ply: Int, depth: Int, luck: Double? = nil) -> AnalysisEntry {
    AnalysisEntry(plyNumber: ply, playedMove: [[1, 4], [1, 6]], playedScore: 0.4,
                  bestMove: [[1, 9]], bestScore: 0.5, depth: depth, luck: luck)
}

final class GameHistoryInfoTests: XCTestCase {
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func testInfoRoundTripsAndIsOmittedWhenAbsent() throws {
        let info = GameHistoryInfo(kind: .online, localColor: .black, opponentName: "Alex",
                                   matchID: "m-1", gameIndex: 1, series: .bestOfThree,
                                   gameNumber: 2, analysisComplete: true)
        let s = save(aiColor: nil, info: info)
        let back = try decoder.decode(GameSave.self, from: encoder.encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.logInfo?.local, .black)

        let plain = try encoder.encode(save(info: nil))
        let obj = try JSONSerialization.jsonObject(with: plain) as! [String: Any]
        XCTAssertNil(obj["logInfo"], "no key without info: the file is unchanged for older readers")
        XCTAssertEqual(obj["schemaVersion"] as? Int, 1)
    }

    func testUnreadableInfoIsDerivedNotFatal() throws {
        let json = """
        {"schemaVersion":1,"name":"g","savedAt":"2026-06-01T00:00:00Z","startingPlayer":"W",
         "aiColor":"W","history":[],"logInfo":{"kind":"spaceship","localColor":"B"}}
        """
        let s = try decoder.decode(GameSave.self, from: Data(json.utf8))
        XCTAssertNil(s.logInfo)
        XCTAssertEqual(s.resolvedLogInfo.kind, .computer)
        XCTAssertEqual(s.resolvedLogInfo.local, .black, "you played the colour the computer didn't")
    }

    func testDerivedInfoForOldEntries() {
        XCTAssertEqual(save(aiColor: "B").resolvedLogInfo, GameHistoryInfo(kind: .computer, localColor: .white))
        XCTAssertEqual(save(aiColor: nil).resolvedLogInfo, GameHistoryInfo(kind: .twoPlayer, localColor: .white))
    }
}

final class GameHistoryStoreTests: XCTestCase {

    func testListShowsResultOpponentAndState() throws {
        let store = GameLogStore(directory: tempDir(self))
        let won = save(aiColor: "B", outcome: "W", at: t0)
        var lost = save(aiColor: "W", outcome: "W", at: t0.addingTimeInterval(60))
        lost.aiLevel = 5
        let draw = save(aiColor: "B", outcome: GameSave.drawOutcome, at: t0.addingTimeInterval(120))
        let twoPlayer = save(aiColor: nil, outcome: "B", at: t0.addingTimeInterval(180))
        let online = save(aiColor: nil, outcome: "B", at: t0.addingTimeInterval(240),
                          info: .online(localColor: .black, opponentName: "Sam", matchID: "m",
                                        gameIndex: 0, isSeries: false))
        for s in [won, lost, draw, twoPlayer, online] { try store.append(s) }

        let list = store.list()
        XCTAssertEqual(list.map(\.gameId), [online, twoPlayer, draw, lost, won].map { $0.gameId! },
                       "newest first")
        XCTAssertEqual(list.map(\.result), [.won, .winner(.black), .draw, .lost, .won])
        XCTAssertEqual(list[0].info.opponentName, "Sam")
        XCTAssertEqual(list[0].localColor, .black)
        XCTAssertEqual(list[3].aiLevel, 5)
        XCTAssertTrue(list.allSatisfy(\.needsAnalysis))
        XCTAssertEqual(store.loggedMatchIDs(), ["m"])
    }

    func testAppendIfAbsentKeepsTheFirstWrite() throws {
        let store = GameLogStore(directory: tempDir(self))
        let id = UUID()
        XCTAssertTrue(try store.appendIfAbsent(save(id: id, analysis: [entry(1, depth: 2)])))
        XCTAssertFalse(try store.appendIfAbsent(save(id: id, analysis: nil)))
        XCTAssertEqual(store.analysis(forGameId: id)?.first?.depth, 2)
        XCTAssertTrue(store.contains(gameId: id))
        XCTAssertFalse(store.contains(gameId: UUID()))
    }

    /// The recompute trigger: an entry is pending until a complete job is written for it.
    func testPendingAnalysisUntilMarkedComplete() throws {
        let store = GameLogStore(directory: tempDir(self))
        let old = save(at: t0)
        let new = save(at: t0.addingTimeInterval(10))
        let noMoves = save(at: t0.addingTimeInterval(20), moved: false)
        let done = save(at: t0.addingTimeInterval(30),
                        info: GameHistoryInfo(kind: .computer, localColor: .white, analysisComplete: true))
        for s in [old, new, noMoves, done] { try store.append(s) }

        XCTAssertEqual(store.pendingAnalysis(limit: 5).map(\.gameId), [new.gameId, old.gameId],
                       "newest first; nothing to analyse without a move; complete ones skipped")
        XCTAssertEqual(store.pendingAnalysis(limit: 1).map(\.gameId), [new.gameId])
        XCTAssertEqual(store.pendingAnalysis(limit: 5, where: { $0.gameId != new.gameId }).map(\.gameId),
                       [old.gameId])

        // A partial write keeps it pending; a complete one ends it.
        XCTAssertTrue(try store.mergeAnalysis([entry(1, depth: 1)], forGameId: new.gameId!))
        XCTAssertTrue(store.pendingAnalysis(limit: 5).contains { $0.gameId == new.gameId })
        XCTAssertTrue(try store.mergeAnalysis([entry(1, depth: 2)], forGameId: new.gameId!, complete: true))
        XCTAssertFalse(store.pendingAnalysis(limit: 5).contains { $0.gameId == new.gameId })
        XCTAssertEqual(store.load(gameId: new.gameId!)?.logInfo?.kind, .computer, "derived info written")

        XCTAssertTrue(try store.markAnalysisComplete(gameId: old.gameId!))
        XCTAssertTrue(store.pendingAnalysis(limit: 5).isEmpty)
        XCTAssertFalse(try store.markAnalysisComplete(gameId: UUID()), "not logged")
    }

    /// Migration: `Documents/GameLog` → the history directory, nothing lost.
    func testImportLegacyMovesMergesAndKeepsUnreadable() throws {
        let legacyDir = tempDir(self, "legacy")
        let legacy = GameLogStore(directory: legacyDir)
        let store = GameLogStore(directory: tempDir(self))

        let onlyOld = save(analysis: [entry(1, depth: 2, luck: 0.1)])
        let both = save(analysis: [entry(1, depth: 3)])
        try legacy.append(onlyOld)
        try legacy.append(both)
        try store.append(save(id: both.gameId!, analysis: [entry(1, depth: 1, luck: 0.2)]))
        try Data("not json".utf8).write(to: legacyDir.appendingPathComponent("broken.json"))

        XCTAssertEqual(store.importLegacy(from: legacyDir), 2)
        XCTAssertEqual(store.load(gameId: onlyOld.gameId!), onlyOld, "moved as is")
        let merged = try XCTUnwrap(store.analysis(forGameId: both.gameId!))
        XCTAssertEqual(merged.first?.depth, 3, "the deeper analysis wins")
        XCTAssertEqual(merged.first?.luck, 0.2, "luck kept")
        let left = try FileManager.default.contentsOfDirectory(atPath: legacyDir.path)
        XCTAssertEqual(left, ["broken.json"], "unreadable files are never deleted")

        // Again: nothing more to do. Once the old folder is empty it goes.
        XCTAssertEqual(store.importLegacy(from: legacyDir), 0)
        try FileManager.default.removeItem(at: legacyDir.appendingPathComponent("broken.json"))
        _ = store.importLegacy(from: legacyDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyDir.path))
        XCTAssertEqual(store.list().count, 2)
    }

    func testImportFromAMissingFolderIsANoOp() {
        let store = GameLogStore(directory: tempDir(self))
        XCTAssertEqual(store.importLegacy(from: tempDir(self, "missing")), 0)
    }
}

final class ReviewResumeStoreTests: XCTestCase {
    private func store() -> ReviewResumeStore {
        ReviewResumeStore(fileURL: tempDir(self, "resume").appendingPathComponent("ReviewResume.json"))
    }

    func testRoundTripAndUpdate() {
        let s = store()
        XCTAssertNil(s.load())
        let id = UUID()
        s.save(ReviewResumePoint(gameId: id, selectedPly: 7))
        XCTAssertEqual(s.load()?.selectedPly, 7)

        s.update(gameId: id) { p in
            p.screen = .drill
            p.drill = .init(scope: .both, cardPly: 12, solved: 2, skipped: 1)
        }
        XCTAssertEqual(s.load()?.screen, .drill)
        XCTAssertEqual(s.load()?.drill, .init(scope: .both, cardPly: 12, solved: 2, skipped: 1))

        s.update(gameId: UUID()) { p in p.selectedPly = 99 }
        XCTAssertEqual(s.load()?.selectedPly, 7, "another game's change is ignored")
        s.clear()
        XCTAssertNil(s.load())
    }

    /// A point restored without ever settling (the app keeps crashing on it) is dropped.
    func testCrashLoopGuard() {
        let s = store()
        let id = UUID()
        s.save(ReviewResumePoint(gameId: id))
        XCTAssertEqual(s.takeForRestore()?.gameId, id)
        XCTAssertEqual(s.takeForRestore()?.gameId, id)
        XCTAssertNil(s.takeForRestore(), "third launch without settling: dropped")
        XCTAssertNil(s.load())

        s.save(ReviewResumePoint(gameId: id))
        XCTAssertNotNil(s.takeForRestore())
        s.markSettled()
        XCTAssertNotNil(s.takeForRestore())
        XCTAssertNotNil(s.takeForRestore(), "settling resets the count")
    }

    func testNewerVersionIsIgnored() throws {
        let s = store()
        var p = ReviewResumePoint(gameId: UUID())
        p.version = ReviewResumePoint.currentVersion + 1
        try FileManager.default.createDirectory(at: s.fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: s.fileURL)
        XCTAssertNil(s.load())
        XCTAssertNil(s.takeForRestore())
    }

    func testDrillCardIndexFollowsThePly() {
        let d = ReviewResumePoint.Drill(scope: .mine, cardPly: 9)
        XCTAssertEqual(d.cardIndex(in: [3, 9, 15]), 1, "the same card")
        XCTAssertEqual(d.cardIndex(in: [3, 11, 15]), 1, "its card gone: the next one")
        XCTAssertEqual(d.cardIndex(in: [3, 5]), 1, "none after it: the last")
        XCTAssertEqual(d.cardIndex(in: []), 0)
    }
}

final class OnlineHistoryImportTests: XCTestCase {
    func testFinishedGamesBecomeEntriesFromTheLocalSeat() {
        let plies = [PlyRecord(die1: 3, die2: 1, halfMoves: [[1, 4], [1, 2]])]
        let payload = OnlineMatchPayload(targetWins: 2, startingPlayer: .white,
                                         colorByPlayerID: ["alex": .white, "sam": .black],
                                         games: [GameLog(plies: plies, result: .win(.black)),
                                                 GameLog(plies: plies, result: .win(.white)),
                                                 GameLog(plies: plies, result: nil)])
        let saves = payload.historySaves(matchID: "m", opponentPlayerID: "alex",
                                         opponentName: "Alex", finishedAt: t0)
        XCTAssertEqual(saves.count, 2, "the running game is not history")
        XCTAssertEqual(saves[0].gameId, OnlineMatchPayload.gameId(matchID: "m", gameIndex: 0))
        XCTAssertEqual(saves[1].logInfo, .online(localColor: .black, opponentName: "Alex", matchID: "m",
                                                 gameIndex: 1, isSeries: true))
        XCTAssertEqual(saves[1].logInfo?.gameNumber, 2)
        XCTAssertEqual(saves[0].outcome, "B")
        XCTAssertNil(saves[0].aiColor)

        XCTAssertTrue(payload.historySaves(matchID: "m", opponentPlayerID: "nobody",
                                           opponentName: nil, finishedAt: t0).isEmpty,
                      "unknown seat: nothing")
    }
}

/// The background analysis finishes a logged game's analysis after a relaunch and marks
/// it complete, so the next launch leaves it alone (fixture model, 1-ply + luck).
@MainActor
final class HistoryAnalysisTriggerTests: XCTestCase {
    func testIncompleteAnalysisIsRecomputedAndMarked() async throws {
        let agent = try VariantAgentParity.agent(for: GameVariants.plakoto)
        let log = GameLogStore(directory: tempDir(self))
        // A short two-player game (first legal move each turn), logged without analysis
        // (left before it ran).
        let config = GameConfig.standard
        let variant = config.variant
        let board = GameBoard(config: config)
        variant.setUpInitialPosition(on: board)
        let dice = Dice(numberOfSides: config.dieSides)
        var record = GameRecord(startingPlayer: .white, variantID: variant.id)
        var mover = Color.white
        for (a, b) in [(3, 1), (6, 5), (4, 2), (5, 3), (2, 1), (6, 4)] {
            dice.set(a, b)
            let legal = variant.legalMoves(on: board, color: mover, dice: dice)
            var pairs: [[Int]] = []
            if let move = legal.first {
                pairs = move.halfMoves.map { [$0.from.position, $0.to.position] }
                variant.apply(move, on: board)
            }
            record.plies.append(PlyRecord(die1: a, die2: b, halfMoves: pairs))
            mover = mover.opponent
        }
        record.outcome = .white
        try log.append(GameSave(record: record, name: "g"))
        XCTAssertEqual(log.pendingAnalysis(limit: 5).count, 1)

        func service() -> AnalysisService {
            let svc = AnalysisService(gameLog: log) { _ in agent }
            svc.maxDepth = 1
            svc.persistDelay = 0
            return svc
        }
        let first = service()
        for pending in log.pendingAnalysis(limit: 5) { first.analyseIfNeeded(pending.record) }
        let deadline = Date().addingTimeInterval(120)
        while first.hasPendingWork, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        first.flush()
        XCTAssertTrue(log.pendingAnalysis(limit: 5).isEmpty, "complete and marked")
        XCTAssertNotNil(log.analysis(forGameId: record.gameId))

        // Already complete in the log: a new service has nothing to run.
        let second = service()
        let job = second.analyseIfNeeded(record)
        XCTAssertTrue(job.isComplete)
        XCTAssertEqual(second.unitsRun, 0)
    }
}
