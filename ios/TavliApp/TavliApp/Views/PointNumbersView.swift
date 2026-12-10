import SwiftUI
import BoardGeometry
import TavliEngine

/// #347 — the point numbers engraved in the board's wooden frame (mockup "A"): a small
/// digit in the frame strip above / below each of the 24 points. Only the analysis
/// (review) board and the drill show them — never a live game.
///
/// The numbers count from the mover's side, 24 → 1 along their path: exactly what the
/// move notation and the explanation texts say (`boardSize + 1 − pathIndex`, so Fevga's
/// wrapping path works). The label belongs to the engine point, so it follows the board
/// when it is flipped.
///
/// Mockup "C" (subtle): the points the current explanation mentions get a bolder, fuller
/// digit on a faint pill. It sits behind `PointNumbersView.highlightsMentioned` — set it
/// to `false` and the highlight is gone, everything else stays.
struct PointNumbering: Equatable {
    /// Whose path the numbers follow (the card's / the ply's mover).
    var mover: TavliEngine.Color
    /// Mentioned point numbers (mover-relative, 1…24) to highlight; empty = none.
    var highlighted: Set<Int> = []
}

struct PointNumbersView: View {
    /// The one switch for the "C" highlight of mentioned points (#347).
    static let highlightsMentioned = true

    let numbering: PointNumbering
    var flipped: Bool = false
    var variant: any GameVariant = GameVariants.plakoto
    private var splitTrays: Bool { BoardLayout.splitTrays(variant: variant) }

    var body: some View {
        Canvas { context, size in
            let geo = BoardGeometry(rect: CGRect(origin: .zero, size: size), flipped: flipped,
                                    splitTrays: splitTrays)
            let strip = geo.frameInset
            let fontSize = strip * 0.6
            let marked = Self.highlightsMentioned ? numbering.highlighted : []
            for index in 1...24 {
                let n = MoveNotation.number(ofPoint: index, mover: numbering.mover, variant: variant)
                guard (1...24).contains(n) else { continue }
                let g = geo.point(index)
                // The strip is the frame between the board edge and the play surface; the
                // baseline sits on the surface edge, so the label's centre is half a strip out.
                let c = CGPoint(x: g.center.x, y: g.center.y + (g.isTop ? -strip / 2 : strip / 2))
                let on = marked.contains(n)
                let text = Text(verbatim: "\(n)")
                    .font(.system(size: fontSize, weight: on ? .heavy : .semibold, design: .rounded))
                    .monospacedDigit()
                if on {
                    let w = strip * 1.15, h = strip * 0.82
                    let pill = Path(roundedRect: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h),
                                    cornerRadius: h / 2)
                    context.fill(pill, with: .color(CaramelPalette.pointNumberMarkFill))
                }
                // Engraved: a light edge a hair below the dark digit.
                let off = max(0.5, strip * 0.04)
                context.draw(context.resolve(text.foregroundStyle(CaramelPalette.pointNumberEdge)),
                             at: CGPoint(x: c.x, y: c.y + off), anchor: .center)
                context.draw(context.resolve(text.foregroundStyle(on ? CaramelPalette.pointNumberMark
                                                                      : CaramelPalette.pointNumber)),
                             at: c, anchor: .center)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension CaramelPalette {
    /// Engraved digits in the frame strip (#347): dark brown on the beechwood, cream on the
    /// dark-mode walnut; `…Edge` is the lit lip below each digit.
    static let pointNumber = Color(light: 0x3a2008, lightOpacity: 0.85, dark: 0xf0d3a0, darkOpacity: 0.8)
    static let pointNumberEdge = Color(light: 0xf4d6a3, lightOpacity: 0.6, dark: 0x1c0e04, darkOpacity: 0.7)
    /// The "C" highlight: a fuller digit on a faint pill.
    static let pointNumberMark = Color(light: 0x2a1608, dark: 0xfff0d2)
    static let pointNumberMarkFill = Color(light: 0xfff3d9, lightOpacity: 0.5, dark: 0xf0d3a0, darkOpacity: 0.22)
}
