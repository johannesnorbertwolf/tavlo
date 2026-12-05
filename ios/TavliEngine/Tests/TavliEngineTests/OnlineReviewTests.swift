import Foundation
import XCTest
@testable import TavliEngine

// #315 — the review and drill of online games: a finished online game as a review
// record (stable id per match + game), and choosing whose mistakes to drill.

final class OnlineGameRecordTests: XCTestCase {

    func testGameIdIsStablePerMatchAndGame() {
        let a = OnlineMatchPayload.gameId(matchID: "m-1", gameIndex: 0)
        XCTAssertEqual(a, OnlineMatchPayload.gameId(matchID: "m-1", gameIndex: 0), "same on every device")
        XCTAssertNotEqual(a, OnlineMatchPayload.gameId(matchID: "m-1", gameIndex: 1))
        XCTAssertNotEqual(a, OnlineMatchPayload.gameId(matchID: "m-2", gameIndex: 0))
        // A well-formed RFC 4122 UUID: version 8 (custom), variant 10xx.
        let text = a.uuidString
        XCTAssertEqual(Array(text)[14], "8")
        XCTAssertTrue("89AB".contains(Array(text)[19]))
    }

    func testGameRecordCarriesPliesStarterAndResult() {
        let plies1 = [PlyRecord(die1: 3, die2: 1, halfMoves: [[1, 4], [1, 2]]),
                      PlyRecord(die1: 6, die2: 5, halfMoves: [[24, 18], [24, 19]])]
        let plies2 = [PlyRecord(die1: 2, die2: 2, halfMoves: [])]
        let payload = OnlineMatchPayload(targetWins: 2, startingPlayer: .white,
                                         colorByPlayerID: ["alex": .white, "sam": .black],
                                         games: [GameLog(plies: plies1, result: .win(.black)),
                                                 GameLog(plies: plies2, result: nil)])
        let g1 = payload.gameRecord(forGameIndex: 0, matchID: "m")
        XCTAssertEqual(g1.gameId, OnlineMatchPayload.gameId(matchID: "m", gameIndex: 0))
        XCTAssertEqual(g1.plies, plies1)
        XCTAssertEqual(g1.startingPlayer, .white)
        XCTAssertNil(g1.aiColor)
        XCTAssertEqual(g1.outcome, .black)
        XCTAssertFalse(g1.isDraw)
        XCTAssertNil(g1.points, "Plakoto records no points")
        XCTAssertEqual(g1.variantID, GameVariants.defaultID)
        XCTAssertTrue(g1.opponentCanErr(of: .white), "a person can err")

        // Game 2 (alternating starter) is still running: no result.
        let g2 = payload.gameRecord(forGameIndex: 1, matchID: "m")
        XCTAssertEqual(g2.startingPlayer, .black)
        XCTAssertEqual(g2.plies, plies2)
        XCTAssertNil(g2.outcome)
        XCTAssertFalse(g2.isDraw)
    }

    func testGameRecordPointsAndDrawsInTwoPointVariants() {
        let payload = OnlineMatchPayload(targetWins: 3, startingPlayer: .black,
                                         colorByPlayerID: [:],
                                         games: [GameLog(plies: [], result: .win(.white, points: 2)),
                                                 GameLog(plies: [], result: .win(.black)),
                                                 GameLog(plies: [], result: .draw)],
                                         variant: GameVariants.portes.id)
        let double = payload.gameRecord(forGameIndex: 0, matchID: "m")
        XCTAssertEqual(double.outcome, .white)
        XCTAssertEqual(double.points, 2)
        XCTAssertEqual(payload.gameRecord(forGameIndex: 1, matchID: "m").points, 1)
        let draw = payload.gameRecord(forGameIndex: 2, matchID: "m")
        XCTAssertNil(draw.outcome)
        XCTAssertTrue(draw.isDraw)
        XCTAssertNil(draw.points)
    }
}

final class DrillScopeTests: XCTestCase {
    /// A ply with a loss of `loss` win-chance points (absolute scale, #231).
    private func eval(_ ply: Int, _ mover: Color, loss: Float) -> PlyEvaluation {
        PlyEvaluation(plyNumber: ply, die1: 3, die2: 1, boardStacks: [], mover: mover,
                      playedMove: [[1, 4]], playedScore: 0.5 - loss / 100,
                      bestMove: [[1, 2]], bestScore: 0.5, hadChoice: true)
    }

    /// White: a blunder (ply 1), an inaccuracy (3), a mistake (5); Red: a mistake (2),
    /// nothing (4), a blunder (6).
    private var result: GameReviewResult {
        GameReviewResult(evaluations: [eval(1, .white, loss: 12), eval(2, .black, loss: 6),
                                       eval(3, .white, loss: 3), eval(4, .black, loss: 0),
                                       eval(5, .white, loss: 7), eval(6, .black, loss: 20)])
    }

    func testScopeColors() {
        XCTAssertEqual(DrillScope.mine.colors(for: .white), [.white])
        XCTAssertEqual(DrillScope.opponent.colors(for: .white), [.black])
        XCTAssertEqual(DrillScope.both.colors(for: .black), [.white, .black])
    }

    func testDrillPositionsAreMistakesAndBlundersOfTheScopeInPlayOrder() {
        XCTAssertEqual(result.drillPositions(.mine, for: .white).map(\.plyNumber), [1, 5],
                       "the inaccuracy is not drilled")
        XCTAssertEqual(result.drillPositions(.opponent, for: .white).map(\.plyNumber), [2, 6])
        XCTAssertEqual(result.drillPositions(.both, for: .white).map(\.plyNumber), [1, 2, 5, 6])
        // Reviewed from Red's side the roles swap.
        XCTAssertEqual(result.drillPositions(.mine, for: .black).map(\.plyNumber), [2, 6])
        XCTAssertEqual(result.drillPositions(.opponent, for: .black).map(\.plyNumber), [1, 5])
    }

    func testAPersonOpponentOffersBothSides() {
        let online = GameRecord(startingPlayer: .white, aiColor: nil)
        XCTAssertEqual(online.drillScopes(for: .white, in: result), [.mine, .opponent, .both])
        XCTAssertEqual(online.drillScopes(for: .black, in: result), [.mine, .opponent, .both])
    }

    func testOnlyTheSideWithMistakesIsOffered() {
        let online = GameRecord(startingPlayer: .white, aiColor: nil)
        let onlyRed = GameReviewResult(evaluations: [eval(1, .white, loss: 1), eval(2, .black, loss: 8)])
        XCTAssertEqual(online.drillScopes(for: .white, in: onlyRed), [.opponent])
        XCTAssertEqual(online.drillScopes(for: .black, in: onlyRed), [.mine])
        let clean = GameReviewResult(evaluations: [eval(1, .white, loss: 1), eval(2, .black, loss: 4)])
        XCTAssertEqual(online.drillScopes(for: .white, in: clean), [])
    }

    func testVsTheComputerDrillsYourOwnMovesOnly() {
        // Even a computer below full strength (which the review marks) is not drilled.
        let vsAI = GameRecord(startingPlayer: .white, aiColor: .black, aiLevel: 3)
        XCTAssertEqual(vsAI.drillScopes(for: .white, in: result), [.mine])
        let onlyAIErred = GameReviewResult(evaluations: [eval(1, .white, loss: 1), eval(2, .black, loss: 8)])
        XCTAssertEqual(vsAI.drillScopes(for: .white, in: onlyAIErred), [])
    }
}
