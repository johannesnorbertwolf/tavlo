#if DEBUG
import SwiftUI
import BoardGeometry
import TavliEngine

/// DEBUG-only shortcut into an online game with the shared weighted dice (#272), for
/// checking the tag and the card without the server or a second device. Launch with
/// `-debugOnlineDice`: a full-screen online `GameView` over an in-memory one-device match
/// (you = White, on turn, opponent "Alex"). `-debugOnlineDiceLevel N` sets the dice
/// first (−4…4 from your side: positive favours you), `-debugOnlineDiceCard` opens the
/// card over the game. Nothing is saved or sent. Compiled out of release builds.
enum DebugOnlineDice {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-debugOnlineDice") || showsRemoteHand || takebackStage != nil
    }
    /// `-debugRemoteHand` (#280): the board plays a scripted opponent's turn in progress on
    /// a loop — their roll, a checker picked by a tap, dragged, dropped, landing — so the
    /// real-time hand can be checked without a second device.
    static var showsRemoteHand: Bool { ProcessInfo.processInfo.arguments.contains("-debugRemoteHand") }
    /// `-debugRemoteHandStage pick|drag|drop`: play the scripted turn once and stop there.
    static var remoteHandStage: String? { UserDefaults.standard.string(forKey: "debugRemoteHandStage") }
    /// `-debugTakeback available|asked|declined|incoming` (#317): you play one turn, then the
    /// take-back chrome shows in that state (incoming = the Accept / Decline alert).
    static var takebackStage: OnlineTakeback.State? {
        switch UserDefaults.standard.string(forKey: "debugTakeback") {
        case "available": return .available
        case "asked": return .asked
        case "declined": return .declined
        case "incoming": return .incoming
        default: return nil
        }
    }
    static var opensCard: Bool { ProcessInfo.processInfo.arguments.contains("-debugOnlineDiceCard") }

    /// `-debugOnlineDiceVariant portes` (any registry id); house Plakoto otherwise (its
    /// model is the one always bundled).
    static var variantID: String {
        UserDefaults.standard.string(forKey: "debugOnlineDiceVariant") ?? GameVariants.defaultID
    }

    /// The value after `-debugOnlineDiceLevel` (read from the raw arguments, so "-2" works).
    static var level: Int {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-debugOnlineDiceLevel"), i + 1 < args.count else { return 0 }
        return Int(args[i + 1]) ?? 0
    }

    /// #282: `-debugOnlineDiceRatings 1350,1650` = your rating, Alex's (both established),
    /// so the "Fair game" note shows before the first roll. None by default (no note).
    static var ratings: OnlineRatingInfo {
        var info = OnlineRatingInfo(snapshot: nil, localColor: .white)
        let parts = (UserDefaults.standard.string(forKey: "debugOnlineDiceRatings") ?? "")
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return info }
        info.mine = ServerAPI.Rating(value: parts[0], provisional: false, ratedMatches: 20)
        info.opponent = ServerAPI.Rating(value: parts[1], provisional: false, ratedMatches: 20)
        return info
    }
}

/// An in-memory turn-based service: one match, every write succeeds.
@MainActor
private final class DebugOnlineService: OnlineMatchService {
    let localPlayerID = "debug-you"
    private var data: Data?
    private var current: String? = "debug-you"
    var takebackState = OnlineTakeback.State.none

    var snapshot: OnlineMatchSnapshot {
        OnlineMatchSnapshot(matchID: "debug-match", data: data,
                            participants: [OnlineParticipant(playerID: localPlayerID, displayName: "You"),
                                           OnlineParticipant(playerID: "debug-alex", displayName: "Alex")],
                            currentPlayerID: current, isEnded: false,
                            takeback: takebackState == .none ? nil : OnlineTakeback(state: takebackState))
    }

    func cachedTakeback(matchID: String) -> OnlineTakeback? { snapshot.takeback }

    func endTurn(matchID: String, data: Data, completion: @escaping OnlineCompletion) {
        self.data = data
        current = "debug-alex"
        completion(nil)
    }
    func saveTurn(matchID: String, data: Data, completion: @escaping OnlineCompletion) {
        self.data = data
        completion(nil)
    }
    func endMatch(matchID: String, data: Data, localWon: Bool, completion: @escaping OnlineCompletion) {
        self.data = data
        completion(nil)
    }
    func quit(matchID: String, data: Data, inTurn: Bool, completion: @escaping OnlineCompletion) {
        completion(nil)
    }
    func acceptInvite(matchID: String, completion: @escaping OnlineSnapshotCompletion) {
        completion(snapshot, nil)
    }
    func load(matchID: String, completion: @escaping OnlineSnapshotCompletion) {
        completion(snapshot, nil)
    }
}

@MainActor
private final class DebugOnlineMatch: ObservableObject {
    let service = DebugOnlineService()
    let controller: OnlineMatchController

    init() {
        controller = OnlineMatchController(service: service, liveTurns: nil,
                                           handicapAgent: { GameSession.makeAgent(config: $0) })
        controller.open(service.snapshot, newMatchTargetWins: 2,
                        newMatchVariantID: DebugOnlineDice.variantID)
        controller.setDiceHandicap(levelTowardsMe: DebugOnlineDice.level)
        if let stage = DebugOnlineDice.takebackStage, let session = controller.session {
            // One local turn (first legal move of a 3-1), then the chosen take-back state.
            let dice = Dice(numberOfSides: 6)
            dice.set(3, 1)
            let legal = session.game.variant.legalMoves(on: session.game.board, color: session.currentPlayer, dice: dice)
            let pairs = legal.first.map { $0.halfMoves.map { [$0.from.position, $0.to.position] } } ?? []
            _ = session.applyRemoteMove(PlyRecord(die1: 3, die2: 1, halfMoves: pairs))
            service.takebackState = stage
            Task { @MainActor [controller, service] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                controller.receive(service.snapshot)
            }
        }
        if DebugOnlineDice.showsRemoteHand, let session = controller.session {
            Self.playRemoteHand(on: session)
        }
    }

    /// The scripted opponent turn of `-debugRemoteHand` (#280), on a loop.
    private static func playRemoteHand(on session: GameSession) {
        let probe = GameSession(startingPlayer: session.currentPlayer, config: session.game.board.config,
                                agent: nil, aiColor: nil, animationTimings: .off)
        probe.start()
        probe.setDice(6, 5)
        guard let from = probe.selectableSources.sorted().first,
              let to = probe.moveBuilder.validDestinations(for: from).sorted().last(where: {
                  probe.moveBuilder.routeOptions(from: from, to: $0).first?.count == 1
              }) else { return }
        let variant = session.game.variant, size = session.game.board.boardSize
        let slot = BoardLayout.displaySlot(forSource: from, variant: variant, boardSize: size)
        let geo = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900))
        func unit(_ p: CGPoint) -> HandPoint { let u = geo.unitPoint(forScreen: p); return HandPoint(x: u.x, y: u.y) }
        let a = unit(geo.checkerCenter(point: slot, slot: 0))
        let b = unit(geo.checkerCenter(point: to, slot: 0))
        Task { @MainActor in
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            let stage = DebugOnlineDice.remoteHandStage
            while true {
                session.clearRemoteTurn()
                session.showRemoteTurn(plyIndex: 0, die1: 6, die2: 5, halfMoves: [])
                await pause(1.5)
                session.showRemoteHand(LocalHand(slot: slot), plyIndex: 0)
                if stage == "pick" { return }
                await pause(1.5)
                for i in 0...24 {
                    let t = Double(i) / 24
                    if stage == "drag", i == 12 {
                        session.showRemoteHand(LocalHand(slot: slot, location: HandPoint(
                            x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t - 0.12)), plyIndex: 0)
                        return
                    }
                    let lift = sin(t * .pi) * 0.12
                    session.showRemoteHand(LocalHand(slot: slot, location: HandPoint(
                        x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t - lift)), plyIndex: 0)
                    await pause(t > 0.45 && t < 0.55 ? 0.6 : 0.08)
                }
                session.showRemoteHand(LocalHand(slot: slot, location: b, dropped: true), plyIndex: 0)
                if stage == "drop" { return }
                await pause(0.7)
                session.showRemoteTurn(plyIndex: 0, die1: 6, die2: 5, halfMoves: [[from, to]])
                await pause(2.5)
            }
        }
    }
}

private struct DebugOnlineDiceScreen: View {
    @StateObject private var match = DebugOnlineMatch()
    @State private var showCard = DebugOnlineDice.opensCard
    let onClose: () -> Void

    var body: some View {
        if let session = match.controller.session {
            DebugOnlineGame(controller: match.controller, session: session, onClose: onClose)
                .sheet(isPresented: $showCard) {
                    OnlineDiceSheet(controller: match.controller, opponentName: "Alex",
                                    rating: DebugOnlineDice.ratings)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
        } else {
            Button(action: onClose) {
                Text(verbatim: "No online session (\(String(describing: match.controller.status)))")
            }
        }
    }
}

private struct DebugOnlineGame: View {
    @ObservedObject var controller: OnlineMatchController
    @ObservedObject var session: GameSession
    let onClose: () -> Void

    var body: some View {
        GameView(session: session, humanColor: controller.localColor, onBack: onClose,
                 online: GameView.Online(localColor: controller.localColor,
                                         isLocalTurn: controller.isLocalTurn,
                                         isMatchOver: controller.isMatchOver,
                                         opponentName: "Alex", banner: nil,
                                         onBack: onClose, onLeave: onClose,
                                         controller: controller,
                                         rating: DebugOnlineDice.ratings,
                                         takeback: controller.takeback,
                                         onAskTakeback: { controller.askTakeback() },
                                         onAnswerTakeback: { controller.answerTakeback(accept: $0) }),
                 match: controller.matchState.isMatch
                    ? GameView.Match(state: controller.matchState, localColor: controller.localColor,
                                     opponentName: "Alex", lastGameResult: nil,
                                     showResultOverlay: false, onNextGame: {}, onRematch: nil,
                                     onExit: onClose)
                    : nil)
    }
}

private struct DebugOnlineDiceModifier: ViewModifier {
    @State private var show = DebugOnlineDice.isRequested

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $show) {
            DebugOnlineDiceScreen { show = false }
        }
    }
}

extension View {
    /// DEBUG: open the online shared-dice check scene with `-debugOnlineDice` (#272).
    func debugOnlineDice() -> some View { modifier(DebugOnlineDiceModifier()) }
}
#endif
