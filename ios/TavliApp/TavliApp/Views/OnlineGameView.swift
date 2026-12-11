import SwiftUI
import TavliEngine

/// Localized copy for the controller's status.
enum OnlineStatusText {
    static func text(_ status: OnlineMatchStatus?) -> String? {
        switch status {
        case nil: return nil
        case .waitingForOpponentToStart: return String(localized: "Waiting for opponent to start…")
        case .opponentLeft: return String(localized: "Your opponent left the match. You win!")
        case .matchEnded: return String(localized: "Match ended.")
        case .sendFailed: return String(localized: "Couldn’t send your move. It’s saved and will be sent when you’re back online.")
        case .yourTurnElsewhere(let name):
            return name.isEmpty ? String(localized: "It’s your turn in another game.")
                                : String(localized: "It’s your turn against \(name).")
        case .error(let message): return message
        }
    }
}

/// A live online game: the ordinary `GameView` with an `Online` context, so the chrome
/// locks the board off-turn, shows the waiting state, offers Back (keeps the match) and
/// a confirmed forfeit. `isLocalTurn` comes from the controller on every publish. Shown by
/// the server lobby (`ServerOnlineRootView`, #286) for the open match.
struct OnlineGameView: View {
    @ObservedObject var controller: OnlineMatchController
    @ObservedObject var session: GameSession
    /// #281: the server's newest snapshot of this match (ratings), nil when unknown.
    var serverSnapshot: ServerAPI.MatchSnapshot? = nil
    /// Back to the lobby (the match is kept).
    let onClose: () -> Void
    /// Leave the match (forfeit).
    let onForfeit: () -> Void

    private var opponentName: String { controller.opponentName ?? String(localized: "Opponent") }

    /// The server's roll didn't arrive (#286) comes first; otherwise the controller's status.
    private var banner: String? {
        session.remoteRollFailed ? ServerOnlineCopy.rollFailed : OnlineStatusText.text(controller.status)
    }

    /// Best-of-three context (#145), present only for a multi-game match. The session
    /// advances behind the overlay, so the result overlay is driven by the controller's
    /// `pendingGameResult` rather than the session phase.
    private var matchContext: GameView.Match? {
        guard controller.matchState.isMatch else { return nil }
        return GameView.Match(
            state: controller.matchState,
            localColor: controller.localColor,
            opponentName: opponentName,
            lastGameResult: controller.pendingGameResult,
            showResultOverlay: controller.pendingGameResult != nil,
            onNextGame: { controller.continueToNextGame() },
            onRematch: nil,
            onExit: onClose
        )
    }

    var body: some View {
        GameView(
            session: session,
            humanColor: controller.localColor,
            onBack: onClose,
            showsBackButton: true,
            online: GameView.Online(
                localColor: controller.localColor,
                isLocalTurn: controller.isLocalTurn,
                isMatchOver: controller.isMatchOver,
                opponentName: opponentName,
                banner: banner,
                onBack: onClose,
                onLeave: onForfeit,
                canResignGame: controller.canResignGame,
                onResignGame: { controller.resignGame() },
                controller: controller,   // the shared weighted dice (#272)
                rating: OnlineRatingInfo(snapshot: serverSnapshot, localColor: controller.localColor),
                finishedGames: controller.finishedGameRecords,   // the review + drill (#315)
                takeback: controller.takeback,                    // #317
                onAskTakeback: { controller.askTakeback() },
                onAnswerTakeback: { controller.answerTakeback(accept: $0) }
            ),
            match: matchContext
        )
        // #315: each online game is analysed in the background as it is played, like an
        // offline one (RootView), so its review is ready at the end. The game's id is
        // stable per match + game, so a rebuilt session (reconnect, reopen) continues
        // the same job. In memory only: online games are not in the game log.
        .task(id: ObjectIdentifier(session)) {
            session.analysisService = .app
        }
    }
}
