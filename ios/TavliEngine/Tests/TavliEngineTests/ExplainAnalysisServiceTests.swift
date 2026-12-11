import Foundation
import XCTest
@testable import TavliEngine

/// The explain step of the background analysis (tier 4): every house-Plakoto ply that
/// loses ≥ 3 points at its final depth gets an `ExplanationPacket`, persisted with its
/// `AnalysisEntry`, kept through merges and seeded back into a new job.
@MainActor
final class ExplainAnalysisServiceTests: XCTestCase {
    /// A random house-Plakoto game (both sides random: plenty of mistakes).
    private func randomRecord(plies: Int, seed: UInt64) -> GameRecord {
        let config = GameConfig(variant: GameVariants.plakoto)
        let board = GameBoard(config: config)
        config.variant.setUpInitialPosition(on: board)
        var rng = SplitMix64(seed: seed)
        var mover = Color.black
        var out: [PlyRecord] = []
        let dice = Dice(numberOfSides: 6)
        for _ in 0..<plies {
            let d1 = Int.random(in: 1...6, using: &rng), d2 = Int.random(in: 1...6, using: &rng)
            dice.set(d1, d2)
            let moves = config.variant.legalMoves(on: board, color: mover, dice: dice)
            var pairs: [[Int]] = []
            if !moves.isEmpty {
                let m = moves[Int.random(in: 0..<moves.count, using: &rng)]
                pairs = m.halfMoves.map { [$0.from.position, $0.to.position] }
                config.variant.apply(m, on: board)
            }
            out.append(PlyRecord(die1: d1, die2: d2, halfMoves: pairs))
            if config.variant.isOver(on: board) { break }
            mover = mover.opponent
        }
        return GameRecord(startingPlayer: .black, aiColor: nil, plies: out)
    }

    private func makeService(gameLog: GameLogStore? = nil) throws -> AnalysisService {
        let agent = try VariantAgentParity.agent(for: GameVariants.plakoto)
        let service = AnalysisService(gameLog: gameLog, agentProvider: { _ in agent }, explainMistakes: true,
                                      explainerProvider: { MoveExplainer.bundled(settings: .init(rolloutPairs: 16)) })
        service.maxDepth = 2
        service.persistDelay = 0
        return service
    }

    private func settle(_ service: AnalysisService, timeout: TimeInterval = 600) async {
        let deadline = Date().addingTimeInterval(timeout)
        while service.hasPendingWork {
            if Date() > deadline { XCTFail("analysis did not finish"); return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        service.flush()
    }

    func testExplainsEveryMistakeAndPersistsIt() async throws {
        let record = randomRecord(plies: 24, seed: 5)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("explain-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let log = GameLogStore(directory: dir)
        _ = try log.append(GameSave(record: record, name: "Explain test"))
        let service = try makeService(gameLog: log)
        let job = service.job(for: record)
        await settle(service)

        var mistakes = 0
        for e in job.result.evaluations where e.hadChoice && e.depth >= 2 && e.playedMove != e.bestMove {
            let gap = Double(e.bestScore - e.playedScore) * 100
            guard gap >= 3 else { continue }
            mistakes += 1
            guard let x = job.explanation(forPly: e.plyNumber) else {
                // diagnose: explain directly
                let b = GameBoard(config: GameConfig(variant: GameVariants.plakoto))
                for (i, s) in e.boardStacks.enumerated() { b.setPoint(i, pieces: s) }
                do {
                    _ = try service.explainer!.explain(before: b, mover: e.mover, die1: e.die1, die2: e.die2,
                                                       played: e.playedMove, best: e.bestMove)
                    XCTFail("ply \(e.plyNumber) not explained, but direct explain works")
                } catch { XCTFail("ply \(e.plyNumber): \(error) played \(e.playedMove) best \(e.bestMove)") }
                continue
            }
            XCTAssertEqual(x.bestMove, e.bestMove)
            XCTAssertEqual(x.playedMove, e.playedMove)
            XCTAssertEqual(x.gapPP ?? 0, gap, accuracy: 1e-3)
            XCTAssertFalse(ExplanationText.render(x, vocabulary: service.explainer!.vocabulary, language: "en").body.isEmpty)
        }
        XCTAssertGreaterThan(mistakes, 0, "a random game should contain mistakes")
        XCTAssertEqual(job.explanationsByPly.count, mistakes)

        // persisted with the entries, and a fresh job is seeded from them (no recompute)
        let saved = try XCTUnwrap(log.analysis(forGameId: record.gameId))
        XCTAssertEqual(saved.compactMap(\.explanationIfCurrent).count, mistakes)
        let service2 = try makeService(gameLog: log)
        let job2 = service2.job(for: record)
        await settle(service2)
        XCTAssertEqual(job2.explanationsByPly, job.explanationsByPly)
    }

    func testMergeKeepsAMatchingExplanation() throws {
        let explainer = try XCTUnwrap(MoveExplainer.bundled(settings: .init(rolloutPairs: 4)))
        let board = GameBoard(config: GameConfig(variant: GameVariants.plakoto))
        GameVariants.plakoto.setUpInitialPosition(on: board)
        let played = [[24, 18], [24, 20]], best = [[24, 18], [18, 14]]
        let x = try explainer.explain(before: board, mover: .black, die1: 6, die2: 4, played: played, best: best)
        let old = AnalysisEntry(plyNumber: 1, playedMove: played, playedScore: 0.4, bestMove: best, bestScore: 0.45,
                                depth: 2, explanation: x)
        let deeperSameBest = AnalysisEntry(plyNumber: 1, playedMove: played, playedScore: 0.41, bestMove: best,
                                           bestScore: 0.46, depth: 3)
        XCTAssertEqual(AnalysisEntry.merge([old], [deeperSameBest]).first?.explanationIfCurrent, x)
        let deeperOtherBest = AnalysisEntry(plyNumber: 1, playedMove: played, playedScore: 0.41,
                                            bestMove: [[24, 14]], bestScore: 0.47, depth: 3)
        XCTAssertNil(AnalysisEntry.merge([old], [deeperOtherBest]).first?.explanationIfCurrent)
        // Codable: an entry without an explanation encodes without the key
        let plain = try JSONEncoder().encode(deeperSameBest)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("explanation"))
    }

    func testOtherVariantsAreNotExplained() async throws {
        let agent: Agent? = nil
        _ = agent
        let service = AnalysisService(agentProvider: { _ in nil }, explainMistakes: true,
                                      explainerProvider: { MoveExplainer.bundled(settings: .init(rolloutPairs: 4)) })
        service.maxDepth = 1
        var record = randomRecord(plies: 6, seed: 3)
        record.variantID = GameVariants.portes.id
        record.plies = []   // only checking the switch, not playing Portes
        let job = service.job(for: record)
        XCTAssertFalse(job.explainMistakes)
        // standard Plakoto has its own explainer (#335)
        var std = randomRecord(plies: 6, seed: 4)
        std.variantID = GameVariants.plakotoStandard.id
        std.plies = []
        XCTAssertTrue(service.job(for: std).explainMistakes)
    }
}
