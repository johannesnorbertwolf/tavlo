import SwiftUI
import TavliEngine
import BoardGeometry

/// The big round **bear-off button** (Settings → Accessibility → "Bear-off button", off by
/// default; `SettingsKey.bearOffButton`): an ivory checker with an arrow to the tray
/// (`BearOffGlyph`, pointing left on a flipped board). The tray is only the thin frame strip (~17 pt on
/// an iPhone 13 mini), so with the setting on this button sits beside Undo
/// (`UndoDoneButtons`) whenever a checker can bear off this half-move
/// (`GameSession.bearOffSources`). Tap = `bearOffSelected()`: the picked checker, or the
/// only one that can go when none is picked — the same move a tray tap makes. Dimmed while
/// several could go and none is picked. Primary amber like the chrome's primary buttons.
struct BearOffButton: View {
    @ObservedObject var session: GameSession
    @Environment(\.boardFlipped) private var flipped

    /// The mover's tray is on the board's left (a flipped board, or Fevga's split trays):
    /// the glyph's arrow points that way.
    private var trayOnLeft: Bool {
        let variant = session.game.variant
        let tray = variant.bearOffPoint(for: session.currentPlayer, boardSize: session.game.board.boardSize)
        let geo = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 100, height: 100), flipped: flipped,
                                splitTrays: BoardLayout.splitTrays(variant: variant))
        return geo.point(tray).hitRect.midX < 50
    }

    var body: some View {
        let enabled = session.bearOffButtonSource != nil
        Button {
            session.bearOffSelected()
        } label: {
            VStack(spacing: 4) {
                BearOffGlyph(pointsLeft: trayOnLeft, red: session.currentPlayer == .black)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(ChromeTheme.undoTint))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                Text("Bear off")
                    .font(ChromeType.callout.bold())
                    .foregroundStyle(ChromeTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(BearOffPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(Text("Bear off"))
        .accessibilityHint(Text("Moves the picked checker off the board."))
        .accessibilityIdentifier("bearOffButton")
    }
}

/// The button's glyph (option A): one of the mover's checkers (ivory, or red for Red) — edge and inner
/// ring in `CaramelPalette`'s checker colours — with a white arrow leaving it towards the tray.
/// Drawn, not an SF Symbol, so it matches the board in both appearances.
private struct BearOffGlyph: View {
    /// The tray is on the left: checker on the right, arrow pointing left.
    let pointsLeft: Bool
    /// The mover plays Red (engine `.black`): a red checker.
    var red: Bool = false

    var body: some View {
        Canvas { context, size in
            let u = size.width / 84                       // 84-unit design grid
            let dir: CGFloat = pointsLeft ? -1 : 1
            let cx = size.width / 2 - dir * 8 * u
            let cy = size.height / 2
            let disc = Path(ellipseIn: CGRect(x: cx - 15 * u, y: cy - 15 * u, width: 30 * u, height: 30 * u))
            context.fill(disc, with: .color(red ? CaramelPalette.redFill : CaramelPalette.whiteFill))
            context.stroke(disc, with: .color(red ? CaramelPalette.redEdge : CaramelPalette.whiteEdge), lineWidth: 2 * u)
            let ring = Path(ellipseIn: CGRect(x: cx - 9 * u, y: cy - 9 * u, width: 18 * u, height: 18 * u))
            context.stroke(ring, with: .color(red ? CaramelPalette.redRing : CaramelPalette.whiteRing), lineWidth: 1.5 * u)
            var arrow = Path()
            let x0 = size.width / 2 + dir * 10 * u, x1 = size.width / 2 + dir * 24 * u
            arrow.move(to: CGPoint(x: x0, y: cy))
            arrow.addLine(to: CGPoint(x: x1, y: cy))
            arrow.move(to: CGPoint(x: x1 - dir * 6 * u, y: cy - 6 * u))
            arrow.addLine(to: CGPoint(x: x1, y: cy))
            arrow.addLine(to: CGPoint(x: x1 - dir * 6 * u, y: cy + 6 * u))
            context.stroke(arrow, with: .color(ChromeKit.onAccent),
                           style: StrokeStyle(lineWidth: 3.5 * u, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Whether the board on screen is flipped (the local player is Black: trays on the left).
/// Set by `GameView` and the drill around their controls; the bear-off button's arrow
/// follows it.
private struct BoardFlippedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var boardFlipped: Bool {
        get { self[BoardFlippedKey.self] }
        set { self[BoardFlippedKey.self] = newValue }
    }
}

/// A gentle press: the button dips while the finger is on it.
private struct BearOffPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

#if DEBUG
/// `-debugBearOffPad` (DEBUG only): launch into a bear-off with a checker picked so the
/// tray glows (seeded by `RootView.debugBearOffPadSession`); add `-settings.bearOffButton 1`
/// (a plain UserDefaults argument) to switch the bear-off button on. Options: `-debugBearOffPadAs black` (flipped
/// board, tray on the left), `-debugBearOffPadVariant <id>` (default `plakoto_standard`;
/// `fevga` = split trays).
enum DebugBearOffPad {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-debugBearOffPad") }

    /// The argument following `flag`, if any.
    static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
#endif
