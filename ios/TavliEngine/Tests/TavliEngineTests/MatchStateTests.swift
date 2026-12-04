import XCTest
@testable import TavliEngine

/// The best-of-N match score (#145): win counting, completion / short-circuit,
/// the game counter, the alternating per-game starter, and Codable round-trip.
final class MatchStateTests: XCTestCase {

    func testFreshBestOfThree() {
        let m = MatchState.bestOfThree(baseStartingPlayer: .white)
        XCTAssertEqual(m.targetWins, 2)
        XCTAssertEqual(m.maxGames, 3)
        XCTAssertEqual(m.completedGames, 0)
        XCTAssertEqual(m.currentGameNumber, 1)
        XCTAssertFalse(m.isComplete)
        XCTAssertNil(m.matchWinner)
        XCTAssertTrue(m.isMatch)
        XCTAssertEqual(m.wins(for: .white), 0)
        XCTAssertEqual(m.wins(for: .black), 0)
    }

    func testWinCountingAndCurrentGameNumber() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white)
        m.recordGame(winner: .white)
        XCTAssertEqual(m.wins(for: .white), 1)
        XCTAssertEqual(m.completedGames, 1)
        XCTAssertEqual(m.currentGameNumber, 2)
        XCTAssertFalse(m.isComplete)

        m.recordGame(winner: .black)
        XCTAssertEqual(m.wins(for: .black), 1)
        XCTAssertEqual(m.currentGameNumber, 3)
        XCTAssertFalse(m.isComplete)
        XCTAssertNil(m.matchWinner)
    }

    /// #179: while a finished game's result card is up the scoreboard keeps its number.
    func testDisplayedGameNumberHoldsFinishedGame() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white)
        XCTAssertEqual(m.displayedGameNumber(gameOver: false), 1)
        m.recordGame(winner: .white)
        XCTAssertEqual(m.displayedGameNumber(gameOver: true), 1)
        XCTAssertEqual(m.displayedGameNumber(gameOver: false), 2)   // after "Next game" / resume
        m.recordGame(winner: .black)
        XCTAssertEqual(m.displayedGameNumber(gameOver: true), 2)
        m.recordGame(winner: .white)
        XCTAssertEqual(m.displayedGameNumber(gameOver: true), 3)
        XCTAssertEqual(m.displayedGameNumber(gameOver: false), 3)   // clamped to maxGames
    }

    func testTwoZeroShortCircuit() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .black)
        m.recordGame(winner: .black)
        m.recordGame(winner: .black)
        XCTAssertTrue(m.isComplete)
        XCTAssertEqual(m.matchWinner, .black)
        XCTAssertEqual(m.completedGames, 2)
        // A stray extra game cannot overturn the settled result.
        m.recordGame(winner: .white)
        XCTAssertEqual(m.completedGames, 2)
        XCTAssertEqual(m.matchWinner, .black)
    }

    func testDecidingThirdGame() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white)
        m.recordGame(winner: .white)
        m.recordGame(winner: .black)
        m.recordGame(winner: .black)
        XCTAssertTrue(m.isComplete)
        XCTAssertEqual(m.matchWinner, .black)
    }

    func testAlternatingStartingPlayer() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white)
        XCTAssertEqual(m.currentStartingPlayer, .white)   // game 1
        m.recordGame(winner: .white)
        XCTAssertEqual(m.currentStartingPlayer, .black)   // game 2
        m.recordGame(winner: .black)
        XCTAssertEqual(m.currentStartingPlayer, .white)   // game 3
    }

    func testSingleGame() {
        var m = MatchState.single(baseStartingPlayer: .black)
        XCTAssertEqual(m.targetWins, 1)
        XCTAssertEqual(m.maxGames, 1)
        XCTAssertFalse(m.isMatch)
        m.recordGame(winner: .white)
        XCTAssertTrue(m.isComplete)
        XCTAssertEqual(m.matchWinner, .white)
    }

    func testCodableRoundTrip() throws {
        var m = MatchState.bestOfThree(baseStartingPlayer: .black)
        m.recordGame(winner: .black)
        m.recordGame(winner: .white)
        let data = try JSONEncoder().encode(m)
        let decoded = try JSONDecoder().decode(MatchState.self, from: data)
        XCTAssertEqual(decoded, m)
        XCTAssertEqual(decoded.gameWinners, [.black, .white])
        XCTAssertEqual(decoded.baseStartingPlayer, .black)
        XCTAssertEqual(decoded.targetWins, 2)
    }

    // ── Loser starts (since 1.0.3) ─────────────────────────────────────────────

    func testTheLoserStartsTheNextGame() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white, loserStarts: true)
        XCTAssertEqual(m.currentStartingPlayer, .white)
        m.recordGame(winner: .white)            // White won game 1 → Black starts game 2
        XCTAssertEqual(m.currentStartingPlayer, .black)
        m.recordGame(winner: .black)            // Black won game 2 → White starts game 3
        XCTAssertEqual(m.currentStartingPlayer, .white)

        // The starter losing means they start again.
        var n = MatchState.bestOfThree(baseStartingPlayer: .white, loserStarts: true)
        n.recordGame(winner: .black)
        XCTAssertEqual(n.currentStartingPlayer, .white)
        XCTAssertEqual(n.startingPlayer(ofGame: 0), .white)
        XCTAssertEqual(n.startingPlayer(ofGame: 1), .white)
    }

    func testADrawPassesTheStartToTheOtherSide() {
        var m = MatchState(targetWins: 2, baseStartingPlayer: .black, results: [], loserStarts: true)
        m.recordGame(winner: nil, points: 0)    // game 1 (Black started) drawn → White
        XCTAssertEqual(m.currentStartingPlayer, .white)
        m.recordGame(winner: .white, points: 1) // White won game 2 → Black
        XCTAssertEqual(m.currentStartingPlayer, .black)
    }

    func testWithoutTheRuleGamesStillAlternate() {
        var m = MatchState.bestOfThree(baseStartingPlayer: .white)
        m.recordGame(winner: .black)
        XCTAssertEqual(m.currentStartingPlayer, .black)   // alternation, not the loser (White)
    }

    func testTheRuleRoundTripsAndOlderDataAlternates() throws {
        let m = MatchState.bestOfThree(baseStartingPlayer: .white, gameWinners: [.black], loserStarts: true)
        let data = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(MatchState.self, from: data), m)
        let old = try JSONEncoder().encode(MatchState.bestOfThree(baseStartingPlayer: .white))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("loserStarts"), "absent unless on")
        XCTAssertFalse(try JSONDecoder().decode(MatchState.self, from: old).loserStarts)
    }

    func testAnOnlinePayloadCarriesTheRuleToBothDevices() throws {
        var p = OnlineMatchPayload(targetWins: 2, startingPlayer: .white,
                                   colorByPlayerID: ["a": .white, "b": .black],
                                   games: [GameLog(plies: [], result: .win(.white)), GameLog()],
                                   loserStarts: true)
        let back = try OnlineMatchPayload.decoded(from: try p.encoded())
        XCTAssertTrue(back.loserStarts)
        XCTAssertEqual(back.matchState.currentStartingPlayer, .black)   // White won game 1
        p.loserStarts = false
        XCTAssertFalse(String(decoding: try p.encoded(), as: UTF8.self).contains("loserStarts"))
        XCTAssertEqual(p.matchState.currentStartingPlayer, .black)      // alternation agrees here
    }

    func testFullTavliLegsStartWithThePreviousLegsLoser() {
        XCTAssertNil(FullTavliSession().loserOfLastLeg)                              // leg 1: the usual rules
        XCTAssertEqual(FullTavliSession(results: [.win(.white)]).loserOfLastLeg, .black)
        XCTAssertEqual(FullTavliSession(results: [.win(.white), .win(.black, points: 2)]).loserOfLastLeg, .white)
        XCTAssertNil(FullTavliSession(results: [.draw]).loserOfLastLeg)              // a draw: the usual rules
    }
}
