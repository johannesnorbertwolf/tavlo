import SwiftUI
import TavliEngine

/// The big round **bear-off button** (Settings → Accessibility → "Bear-off button", off by
/// default; `SettingsKey.bearOffButton`). The tray is only the thin frame strip (~17 pt on
/// an iPhone 13 mini), so with the setting on this button sits beside Undo
/// (`UndoDoneButtons`) whenever a checker can bear off this half-move
/// (`GameSession.bearOffSources`). Tap = `bearOffSelected()`: the picked checker, or the
/// only one that can go when none is picked — the same move a tray tap makes. Dimmed while
/// several could go and none is picked. Primary amber like the chrome's primary buttons.
struct BearOffButton: View {
    @ObservedObject var session: GameSession

    var body: some View {
        let enabled = session.bearOffButtonSource != nil
        Button {
            session.bearOffSelected()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(ChromeKit.onAccent)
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
