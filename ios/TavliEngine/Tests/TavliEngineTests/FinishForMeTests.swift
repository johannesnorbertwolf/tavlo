import Foundation
import XCTest
import CoreML
@testable import TavliEngine

/// "Finish for me" (#350): the computer plays both sides to the end.
@MainActor
final class FinishForMeTests: XCTestCase {

    private func loadAgent() throws -> Agent {
        let bundle = Bundle.module
        let url = bundle.url(forResource: "PlakotoValue", withExtension: "mlpackage", subdirectory: "Fixtures")
            ?? bundle.url(forResource: "PlakotoValue", withExtension: "mlpackage")
        guard let url else { throw XCTSkip("PlakotoValue.mlpackage not found") }
        let compiled = try MLModel.compileModel(at: url)
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        return Agent(model: try MLModel(contentsOf: compiled, configuration: cfg),
                     encoder: BoardEncoder(config: .standard))
    }

    private func waitForGameOver(_ s: GameSession, timeout: TimeInterval = 120) async {
        let end = Date().addingTimeInterval(timeout)
        while !s.isTerminal, Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// From the opening (the human's turn, nothing rolled) to the end, with both sides played.
    func testFinishesTheWholeGameFromTheStart() async throws {
        let agent = try loadAgent()
        let s = GameSession(startingPlayer: .white, agent: agent, aiColor: .black,
                            searchConfig: SearchConfig(maxDepth: 1), animationTimings: .off)
        s.start()
        XCTAssertTrue(s.canFinishForMe)
        var finished: [(Color?, Int)] = []
        s.onGameFinished = { finished.append(($0, $1)) }
        s.finishForMe()
        XCTAssertTrue(s.isFinishing)
        await waitForGameOver(s)
        XCTAssertTrue(s.isTerminal)
        XCTAssertFalse(s.isFinishing)
        XCTAssertEqual(finished.count, 1)
        XCTAssertNotNil(s.record.outcome)
        XCTAssertFalse(s.canFinishForMe)
    }

    /// Tapped mid-turn: the half-built move is taken back, then the computer plays on.
    func testMidTurnResetsThePartialTurn() async throws {
        let agent = try loadAgent()
        let s = GameSession(startingPlayer: .white, agent: agent, aiColor: .black,
                            searchConfig: SearchConfig(maxDepth: 1), animationTimings: .off)
        s.start()
        s.setDice(3, 1)
        if let h = s.moveBuilder.activeMoves.first?.halfMoves.first {
            s.selectPoint(h.from.position)
            s.commitHalfMove(from: h.from.position, to: h.to.position)
        }
        XCTAssertFalse(s.moveBuilder.built.isEmpty)
        s.finishForMe()
        XCTAssertTrue(s.moveBuilder.built.isEmpty)
        await waitForGameOver(s)
        XCTAssertTrue(s.isTerminal)
        // The record replays to the final board (nothing partial leaked in).
        let resumed = GameSession.resume(from: s.snapshot(name: "t"), animationTimings: .off)
        XCTAssertEqual(resumed.game.board.captureStacks(), s.game.board.captureStacks())
    }

    /// Skip is accepted at any point; timings are dropped, then restored once the game ends.
    func testSkipEndsAndRestoresTimings() async throws {
        let s = GameSession(startingPlayer: .white, config: GameConfig(variantID: "portes"),
                            agent: nil, aiColor: .black, animationTimings: .standard)
        s.start()
        s.finishForMe()
        s.skipFinish()
        XCTAssertEqual(s.animationTimings, .off)
        await waitForGameOver(s)
        XCTAssertTrue(s.isTerminal)
        XCTAssertEqual(s.animationTimings, .standard)
    }

    /// A 2-point variant ends with its real 1- or 2-point result; not offered afterwards.
    func testNotAvailableAfterGameOver() async throws {
        let s = GameSession(startingPlayer: .white, config: GameConfig(variantID: "portes"),
                            agent: nil, aiColor: .black, animationTimings: .off)
        s.start()
        s.finishForMe()
        await waitForGameOver(s)
        XCTAssertTrue([1, 2].contains(s.record.points))
        s.finishForMe()
        XCTAssertFalse(s.isFinishing)
    }

    /// The pacing estimate is sane at the start, and the speed-up fits the time cap.
    func testPacingFitsTheTimeCap() {
        for id in ["plakoto", "plakoto_standard", "portes", "fevga"] {
            let s = GameSession(startingPlayer: .white, config: GameConfig(variantID: id),
                                agent: nil, aiColor: .black, animationTimings: .standard)
            let turns = s.remainingTurnsEstimate()
            XCTAssertGreaterThan(turns, 30)
            XCTAssertLessThan(turns, 200)
            s.finishForMe()
            let nominal = FinishPacing.turnGap + FinishPacing.hopDuration * FinishPacing.averageHopsPerTurn
            let scaled = (s.animationTimings.aiDiceRollDuration + s.animationTimings.aiMoveAnimationDuration * FinishPacing.averageHopsPerTurn)
            XCTAssertLessThanOrEqual(scaled * turns, FinishPacing.maxDuration + 0.5)
            XCTAssertLessThanOrEqual(scaled, nominal + 1e-9)
        }
    }

    /// Plies the computer played for the human are marked, and a review of the finished game
    /// grades none of them: no mistakes, no drill cards, no accuracy (#350 follow-up).
    func testAutoplayedPliesAreNotGradedAsTheHumans() async throws {
        let agent = try loadAgent()
        let s = GameSession(startingPlayer: .white, agent: agent, aiColor: .black,
                            searchConfig: SearchConfig(maxDepth: 1), animationTimings: .off)
        s.start()
        s.finishForMe()
        await waitForGameOver(s)
        XCTAssertTrue(s.isTerminal)
        let human = s.record.plies.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        XCTAssertFalse(human.isEmpty)
        XCTAssertTrue(human.allSatisfy(\.isAutoplayed))
        XCTAssertTrue(s.record.plies.enumerated().filter { $0.offset % 2 == 1 }.allSatisfy { !$0.element.isAutoplayed })

        // Survives the save format.
        let resumed = GameSession.resume(from: s.snapshot(name: "t"), animationTimings: .off)
        XCTAssertEqual(resumed.record.plies.map(\.isAutoplayed), s.record.plies.map(\.isAutoplayed))

        let result = GameReview.analyze(record: s.record, agent: agent, humanColor: .white, depth: 1)
        XCTAssertFalse(result.evaluations.isEmpty)
        XCTAssertTrue(result.evaluations.allSatisfy(\.autoplayed))
        XCTAssertTrue(result.drillPositions(.mine, for: .white).isEmpty)
        let summary = result.summary(for: .white)
        XCTAssertEqual(summary.mistakes + summary.blunders + summary.inaccuracies, 0)
        XCTAssertEqual(summary.choicePlies, 0)
        XCTAssertNil(summary.accuracy)
    }

    func testNormalPliesEncodeWithoutTheFlag() throws {
        let ply = PlyRecord(die1: 3, die2: 1, halfMoves: [[1, 4]])
        XCTAssertFalse(String(data: try JSONEncoder().encode(ply), encoding: .utf8)!.contains("autoplayed"))
        XCTAssertFalse(ply.isAutoplayed)
    }
}
