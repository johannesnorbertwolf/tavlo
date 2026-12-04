import Foundation
import XCTest
@testable import TavliEngine

/// Real-time online play (#280): the hand's wire form and `GameSession`'s rules for the
/// local and the remote hand. Two devices over the server: `ServerMatchServiceTests`.
@MainActor
final class LiveHandTests: XCTestCase {

    private let fast = AnimationTimings(aiDiceRollDuration: 0.01, aiMoveAnimationDuration: 0.01)

    private func session(_ timings: AnimationTimings = .off) -> GameSession {
        let s = GameSession(startingPlayer: .white, agent: nil, aiColor: nil, animationTimings: timings)
        s.start()
        return s
    }

    private func settle(_ s: GameSession) async {
        for _ in 0..<200 {
            if s.aiHopInFlight == nil, !s.aiDiceRolling {
                try? await Task.sleep(nanoseconds: 30_000_000)
                if s.aiHopInFlight == nil, !s.aiDiceRolling { return }
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func slot(_ s: GameSession, _ position: Int) -> Int {
        BoardLayout.displaySlot(forSource: position, variant: s.game.variant, boardSize: s.game.board.boardSize)
    }

    // MARK: - Wire form

    func testWireFormMatchesTheServerContract() throws {
        let hand = LiveHand(gameIndex: 1, plyIndex: 7, seq: 3,
                            hand: LocalHand(slot: 8, location: HandPoint(x: 0.25, y: 0.75), dropped: true))
        let text = try XCTUnwrap(ServerAPI.HandMessage.text(hand))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "hand")
        let body = try XCTUnwrap(object["hand"] as? [String: Any])
        XCTAssertEqual(body["slot"] as? Int, 8)
        XCTAssertEqual(body["x"] as? Double, 0.25)
        XCTAssertEqual(body["dropped"] as? Bool, true)
        XCTAssertEqual(try JSONDecoder().decode(LiveHand.self, from: try JSONEncoder().encode(hand)), hand)

        // An empty hand carries no spot and no drop.
        let empty = LiveHand(gameIndex: 0, plyIndex: 0, seq: 1, hand: LocalHand(slot: nil, location: HandPoint(x: 0.5, y: 0.5), dropped: true))
        XCTAssertNil(empty.x)
        XCTAssertNil(empty.dropped)
        XCTAssertEqual(empty.local, .empty)

        // …but it still sends `"slot": null`: the server requires the key, and without it
        // putting a checker back never reached the opponent.
        let emptyText = try XCTUnwrap(ServerAPI.HandMessage.text(empty))
        let emptyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(emptyText.utf8)) as? [String: Any])
        let emptyBody = try XCTUnwrap(emptyObject["hand"] as? [String: Any])
        XCTAssertTrue(emptyBody["slot"] is NSNull, "slot must be present as null")
        XCTAssertNil(emptyBody["x"])
        XCTAssertEqual(try JSONDecoder().decode(LiveHand.self, from: try JSONEncoder().encode(empty)), empty)
    }

    func testSpotsAreClampedToTheBoard() {
        XCTAssertEqual(HandPoint(x: -0.2, y: 1.7), HandPoint(x: 0, y: 1))
        var wire = LiveHand(gameIndex: 0, plyIndex: 0, seq: 1, hand: LocalHand(slot: 3))
        wire.x = .nan
        wire.y = 0.5
        XCTAssertNil(wire.local.location, "a broken spot is dropped, the pick stays")
        XCTAssertEqual(wire.local.slot, 3)
    }

    // MARK: - Local hand

    func testTheLocalHandIsReportedOnlyWhileAHumanMayMoveAndOnlyWhenItChanges() {
        let s = session()
        var got: [LocalHand] = []
        s.onLocalHand = { got.append($0) }
        let picked = LocalHand(slot: 12)
        s.reportLocalHand(picked)
        XCTAssertEqual(got, [], "awaiting the roll: nothing to pick")

        s.setDice(6, 5)
        s.reportLocalHand(picked)
        s.reportLocalHand(picked)
        let dragged = LocalHand(slot: 12, location: HandPoint(x: 0.4, y: 0.6))
        s.reportLocalHand(dragged)
        s.reportLocalHand(LocalHand(slot: 12, location: HandPoint(x: 0.4, y: 0.6), dropped: true))
        s.reportLocalHand(.empty)   // the drop already said what follows
        s.reportLocalHand(picked)
        XCTAssertEqual(got, [picked, dragged,
                             LocalHand(slot: 12, location: HandPoint(x: 0.4, y: 0.6), dropped: true), picked])
    }

    // MARK: - Remote hand

    func testTheRemoteHandShowsForTheTurnOnTheBoardOnly() {
        let s = session()
        s.showRemoteHand(LocalHand(slot: 1), plyIndex: 3)
        XCTAssertNil(s.visibleRemoteHand, "another turn's hand")
        s.showRemoteHand(LocalHand(slot: 99), plyIndex: 0)
        XCTAssertNil(s.visibleRemoteHand, "not a slot of this board")
        s.showRemoteHand(LocalHand(slot: 1, location: HandPoint(x: 0.3, y: 0.3)), plyIndex: 0)
        XCTAssertEqual(s.visibleRemoteHand, RemoteHand(slot: 1, location: HandPoint(x: 0.3, y: 0.3),
                                                       dropped: false, plyIndex: 0))
        s.showRemoteHand(.empty, plyIndex: 0)
        XCTAssertNil(s.visibleRemoteHand)

        let vsComputer = GameSession(startingPlayer: .white, agent: nil, aiColor: .black, animationTimings: .off)
        vsComputer.showRemoteHand(LocalHand(slot: 1), plyIndex: 0)
        XCTAssertNil(vsComputer.visibleRemoteHand, "only in a game between two people")
    }

    func testADroppedCheckerWaitsForItsHalfMoveThenFliesFromWhereItWasLetGo() async {
        let s = session(fast)
        XCTAssertTrue(s.showRemoteTurn(plyIndex: 0, die1: 6, die2: 5, halfMoves: []))
        await settle(s)
        let probe = session()
        probe.setDice(6, 5)
        let from = probe.selectableSources.sorted().first!
        let to = probe.moveBuilder.validDestinations(for: from).sorted().first {
            probe.moveBuilder.routeOptions(from: from, to: $0).first?.count == 1
        }!
        let spot = HandPoint(x: 0.2, y: 0.9)
        s.showRemoteHand(LocalHand(slot: slot(s, from), location: spot, dropped: true), plyIndex: 0)
        s.showRemoteHand(.empty, plyIndex: 0)
        XCTAssertEqual(s.visibleRemoteHand?.dropped, true, "an emptied hand keeps the dropped checker")

        var starts: [HandPoint?] = []
        let watch = s.$aiHopInFlight.sink { if let hop = $0 { starts.append(hop.start) } }
        XCTAssertTrue(s.showRemoteTurn(plyIndex: 0, die1: 6, die2: 5, halfMoves: [[from, to]]))
        await settle(s)
        watch.cancel()
        XCTAssertEqual(starts, [spot])
        XCTAssertNil(s.visibleRemoteHand, "the hop took the checker")
        XCTAssertEqual(s.remoteTurnHalfMoves, [[from, to]])
    }

    func testADroppedCheckerWhoseMoveNeverComesIsPutBack() async {
        let s = session()
        s.droppedHandWait = 0.02
        s.showRemoteHand(LocalHand(slot: 1, location: HandPoint(x: 0.5, y: 0.5), dropped: true), plyIndex: 0)
        XCTAssertNotNil(s.visibleRemoteHand)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(s.visibleRemoteHand)
    }

    func testClearingTheRemoteTurnPutsTheHandAway() {
        let s = session()
        s.showRemoteHand(LocalHand(slot: 1, location: HandPoint(x: 0.5, y: 0.5), dropped: true), plyIndex: 0)
        s.clearRemoteTurn()
        XCTAssertNil(s.visibleRemoteHand)
    }
}
