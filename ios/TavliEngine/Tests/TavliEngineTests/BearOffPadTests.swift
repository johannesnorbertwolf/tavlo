import XCTest
@testable import TavliEngine

/// Bear-off help: `GameSession.bearOffTarget(from:)` / `selectedBearOffTarget` decide when
/// the tray glows, `bearOffSources` / `bearOffButtonSource` drive the optional bear-off
/// button and `bearOffSelected()` is its tap.
@MainActor
final class BearOffPadTests: XCTestCase {

    /// White to move in a bear-off: 2 on point 20, 1 on 22, the rest off; Black far away.
    private func whiteBearOff(config: GameConfig = .standard, dice: (Int, Int) = (5, 3),
                              aiColor: Color? = nil) -> GameSession {
        let s = GameSession(startingPlayer: .white, config: config, aiColor: aiColor)
        let b = s.game.board
        for i in 0...(b.boardSize + 1) { b.setPoint(i, pieces: []) }
        b.setPoint(20, pieces: [.white, .white])
        b.setPoint(22, pieces: [.white])
        b.setPoint(25, pieces: Array(repeating: .white, count: 12))
        b.setPoint(8, pieces: Array(repeating: .black, count: 15))
        s.setDice(dice.0, dice.1)
        return s
    }

    func testPadShowsOnlyForAPickedCheckerThatCanBearOff() {
        let s = whiteBearOff()
        XCTAssertNil(s.selectedBearOffTarget, "nothing picked → no pad")
        s.selectPoint(20)                                   // 20 + 5 = off
        XCTAssertEqual(s.selectedBearOffTarget, 25)
        XCTAssertEqual(s.bearOffTarget(from: 22), 25)       // 22 + 3 = off (a drag from 22)
        s.selectPoint(-1)
        XCTAssertNil(s.selectedBearOffTarget)
    }

    func testNoPadWhenThePickedCheckerCannotBearOff() {
        // 1·2: from 20 only 21 / 22 / 23, nothing reaches the tray.
        let s = whiteBearOff(dice: (1, 2))
        s.selectPoint(20)
        XCTAssertFalse(s.validTargets.contains(25))
        XCTAssertNil(s.selectedBearOffTarget)
    }

    func testNoPadWhileACheckerIsStillOutsideHome() {
        let s = GameSession(startingPlayer: .white)
        let b = s.game.board
        for i in 0...(b.boardSize + 1) { b.setPoint(i, pieces: []) }
        b.setPoint(10, pieces: [.white])
        b.setPoint(20, pieces: [.white])
        b.setPoint(25, pieces: Array(repeating: .white, count: 13))
        b.setPoint(8, pieces: Array(repeating: .black, count: 15))
        s.setDice(5, 3)
        s.selectPoint(20)
        XCTAssertNil(s.selectedBearOffTarget)
    }

    func testNoPadBeforeTheRollOrForANonSource() {
        let s = GameSession(startingPlayer: .white)
        XCTAssertNil(s.bearOffTarget(from: 20), "awaiting the roll")
        let t = whiteBearOff()
        XCTAssertNil(t.bearOffTarget(from: 8), "the opponent's checker")
        XCTAssertNil(t.bearOffTarget(from: 19), "an empty point")
    }

    func testNoPadOnTheComputersTurn() {
        // The computer plays White: its picked checker never shows the human a pad.
        let s = whiteBearOff(aiColor: .white)
        XCTAssertNil(s.bearOffTarget(from: 20))
    }

    func testPadTapMakesTheSameMoveAsATrayTap() {
        for (from, dice) in [(20, (5, 3)), (22, (5, 3)), (22, (6, 5))] {
            let viaPad = whiteBearOff(dice: dice)
            let viaTray = whiteBearOff(dice: dice)
            viaPad.selectPoint(from)
            guard viaPad.selectedBearOffTarget != nil else { continue }
            viaPad.bearOffSelected()
            viaTray.selectPoint(from)
            viaTray.commitHalfMove(from: from, to: 25)
            XCTAssertEqual(viaPad.game.board.points.map(\.pieces),
                           viaTray.game.board.points.map(\.pieces), "from \(from) \(dice)")
            XCTAssertEqual(viaPad.moveBuilder.built.map { [$0.from.position, $0.to.position] },
                           viaTray.moveBuilder.built.map { [$0.from.position, $0.to.position] })
            XCTAssertEqual(viaPad.game.board.points[25].count, 13)
            XCTAssertNil(viaPad.selectedPoint, "the pad goes once the checker is off")
        }
    }

    func testButtonWithNothingPickedBearsOffTheOnlyCandidate() {
        // Only point 20 can bear off (with the 5; 22 is empty): no need to pick it first.
        let s = whiteBearOff()
        s.game.board.setPoint(22, pieces: [])
        s.game.board.setPoint(25, pieces: Array(repeating: .white, count: 13))
        s.setDice(5, 3)
        XCTAssertEqual(s.bearOffSources, [20])
        XCTAssertEqual(s.bearOffButtonSource, 20)
        s.bearOffSelected()
        XCTAssertEqual(s.game.board.points[25].count, 14)
        XCTAssertEqual(s.game.board.points[20].count, 1)
    }

    func testButtonWithSeveralCandidatesAndNothingPickedDoesNothing() {
        let s = whiteBearOff()
        XCTAssertEqual(s.bearOffSources, [20, 22])
        XCTAssertNil(s.bearOffButtonSource)
        let before = s.game.board.points.map(\.pieces)
        s.bearOffSelected()
        XCTAssertEqual(s.game.board.points.map(\.pieces), before)
        s.selectPoint(20)
        s.selectPoint(-1)
        s.bearOffSelected()
        XCTAssertEqual(s.game.board.points.map(\.pieces), before)
    }

    func testDrillBoardShowsThePadUntilTheAttemptIsHeld() {
        var stacks = Array(repeating: [Color](), count: 26)
        stacks[20] = [.white, .white]
        stacks[25] = Array(repeating: .white, count: 13)
        stacks[8] = Array(repeating: .black, count: 15)
        let s = GameSession.drill(boardStacks: stacks, die1: 5, die2: 3, mover: .white)
        s.holdAttempts = true
        s.onMoveAttempt = { _ in }
        s.selectPoint(20)
        XCTAssertEqual(s.selectedBearOffTarget, 25)
        s.bearOffSelected()                        // 20 off with the 5
        XCTAssertEqual(s.bearOffTarget(from: 20), nil, "3 from 20 is no bear-off")
        s.commitHalfMove(from: 20, to: 23)         // the attempt is complete and held
        XCTAssertNotNil(s.heldAttempt)
        XCTAssertNil(s.bearOffTarget(from: 23))
    }

    func testBlackBearsOffToSlotZero() {
        let s = GameSession(startingPlayer: .black)
        let b = s.game.board
        for i in 0...(b.boardSize + 1) { b.setPoint(i, pieces: []) }
        b.setPoint(4, pieces: [.black, .black])
        b.setPoint(0, pieces: Array(repeating: .black, count: 13))
        b.setPoint(17, pieces: Array(repeating: .white, count: 15))
        s.setDice(4, 2)
        s.selectPoint(4)
        XCTAssertEqual(s.selectedBearOffTarget, 0)
        s.bearOffSelected()
        XCTAssertEqual(b.points[0].count, 14)
        XCTAssertEqual(b.points[4].count, 1)
    }

    func testEveryVariantUsesItsOwnTray() {
        for variant in [GameVariants.plakoto, StandardPlakotoVariant(), PortesVariant()] as [any GameVariant] {
            let s = whiteBearOff(config: GameConfig(variant: variant))
            s.selectPoint(20)
            XCTAssertEqual(s.selectedBearOffTarget,
                           variant.bearOffPoint(for: .white, boardSize: 24), variant.id)
        }
        // Fevga: White's home is 19…24 too (Black's is diagonally opposite).
        let f = GameSession(startingPlayer: .black, config: GameConfig(variant: FevgaVariant()))
        let b = f.game.board
        for i in 0...(b.boardSize + 1) { b.setPoint(i, pieces: []) }
        b.setPoint(8, pieces: [.black, .black])
        b.setPoint(0, pieces: Array(repeating: .black, count: 13))
        b.setPoint(22, pieces: Array(repeating: .white, count: 15))
        f.setDice(5, 3)
        for from in f.selectableSources {
            if let t = f.bearOffTarget(from: from) {
                XCTAssertEqual(t, FevgaVariant().bearOffPoint(for: .black, boardSize: 24))
            }
        }
        XCTAssertFalse(f.selectableSources.compactMap { f.bearOffTarget(from: $0) }.isEmpty,
                       "Fevga Black can bear off from its home")
    }
}
