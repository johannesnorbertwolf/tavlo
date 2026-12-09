import SwiftUI
import BoardGeometry

/// The big gold **"Bear off" pad**: the tray is only the thin frame strip (~17 pt on an
/// iPhone 13 mini), far under the 44 pt touch minimum, so while the checker in the
/// player's hand can bear off, `PlayableBoardView` shows this pad in the empty band
/// between the point tips, right beside the tray (`BoardGeometry.bearOffPadRect`: about
/// 57 × 65 pt on a 13 mini, about twice that on an iPad). Nothing on the board moves or
/// shrinks; the pad covers no point, checker, diamond or die.
///
/// A tap bears the picked checker off (`action` → `GameSession.bearOffSelected()`, the
/// same move a tray tap makes); a drag dropped on it bears off through the board's own
/// gesture (`targetHitTest(…, bearOffPad: true)`) — `hovered` swells it while a dragged
/// checker is over it. Gold = the board's move-highlight amber (`CaramelPalette.hlFill`
/// with the `hlEdge` rim), the same in light and dark, like the target frames.
struct BearOffPadView: View {
    let geo: BoardGeometry
    /// Logical tray slot (0 / 25) the picked checker bears off to; picks the side.
    let tray: Int
    /// A dragged checker is over the pad.
    var hovered: Bool = false
    let action: () -> Void

    var body: some View {
        let rect = geo.bearOffPadRect(tray)
        let s = geo.scale
        // The arrow points off the board, towards the tray's strip.
        let onLeft = rect.midX < geo.boardRect.midX
        let shape = RoundedRectangle(cornerRadius: 16 * s, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6 * s) {
                Image(systemName: onLeft ? "arrow.left.to.line" : "arrow.right.to.line")
                    .font(.system(size: 54 * s, weight: .bold))
                Text("Bear off")
                    .font(.system(size: 30 * s, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(CaramelPalette.padInk)
            .padding(.horizontal, 6 * s)
            .frame(width: rect.width, height: rect.height)
            .background(shape.fill(CaramelPalette.hlFill))
            .overlay(shape.strokeBorder(CaramelPalette.hlEdge, lineWidth: max(1.5, 4 * s)))
            .shadow(color: .black.opacity(0.35), radius: 6 * s, y: 3 * s)
            .contentShape(shape)
        }
        .buttonStyle(BearOffPadPress())
        .scaleEffect(hovered ? 1.08 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: hovered)
        .accessibilityLabel(Text("Bear off"))
        .accessibilityHint(Text("Moves the picked checker off the board."))
        .accessibilityIdentifier("bearOffPad")
    }
}

/// A gentle press: the pad dips while the finger is on it.
private struct BearOffPadPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

#if DEBUG
/// `-debugBearOffPad` (DEBUG only): launch into a bear-off with a checker picked so the
/// pad shows (seeded by `RootView.debugBearOffPadSession`). Options:
/// `-debugBearOffPadAs black` (flipped board, pad on the left),
/// `-debugBearOffPadVariant <id>` (default `plakoto_standard`; `fevga` = split trays).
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
