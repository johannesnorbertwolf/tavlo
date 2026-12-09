import CoreGraphics

/// The four triangle quadrants of the Caramel board, matching the design's
/// `pointGeom`: points 1–6 bottom-right, 7–12 bottom-left, 13–18 top-left,
/// 19–24 top-right.
public enum BoardQuadrant {
    case bottomRight
    case bottomLeft
    case topLeft
    case topRight
}

/// Screen geometry for a single board slot (0…25). All points are in the same
/// coordinate space as the `CGRect` passed to `BoardGeometry`.
public struct PointGeometry {
    public let index: Int
    /// Baseline sits on the top frame (triangle points downward) when true.
    public let isTop: Bool
    /// `nil` for the bear-off slots (0, 25).
    public let quadrant: BoardQuadrant?
    /// Baseline midpoint for playable points; slot center for bear-off.
    public let center: CGPoint
    /// Triangle apex; equals `center` for bear-off slots.
    public let tip: CGPoint
    public let baselineLeft: CGPoint
    public let baselineRight: CGPoint
    /// Tappable region: the point's lane (one point wide, point-height deep from
    /// the baseline) for playable points; the tray rectangle for bear-off.
    public let hitRect: CGRect
}

/// Pure index↔screen math for the square Caramel board — no drawing, gestures,
/// or SwiftUI.
///
/// Ported from the design reference `pointGeom` and module constants in
/// `docs/design/tavli/project/Tavli Board.html`, which renders in a fixed
/// 900×900 viewBox. `BoardGeometry(rect:)` fits a centered square inside an
/// arbitrary rect and scales every constant by `side / 900`, so values match
/// the reference exactly when `rect == (0, 0, 900, 900)`.
///
/// When `flipped == true` the board is rendered from Black's perspective (180°
/// rotation): logical point `n` is drawn at the screen position that would
/// normally show point `flipIndex(n)`. All public API (point, checkerCenter,
/// hitTest) continues to accept and return **logical** indices, so callers need
/// no awareness of the orientation.
public struct BoardGeometry {
    // ── Design space (900-unit reference) ──────────────────────────────────
    private static let designSide: CGFloat = 900
    private static let frame: CGFloat = 40
    private static let bar: CGFloat = 90
    private static let inner: CGFloat = designSide - frame * 2   // 820
    private static let halfW: CGFloat = (inner - bar) / 2        // 365
    private static let pointW: CGFloat = halfW / 6               // 60.833…
    private static let pointH: CGFloat = inner * 0.40            // 328
    private static let checkerR: CGFloat = pointW * 0.42
    private static let diceFace: CGFloat = 56                    // design die size
    private static let diceGap: CGFloat = 12                     // gap between adjacent dice

    // ── Derived screen geometry ────────────────────────────────────────────
    /// When true, logical indices are mapped to their 180°-rotated visual
    /// positions before computing screen coordinates.
    public let flipped: Bool
    /// Fevga (#270): the homes are diagonally opposite, so the trays split across the
    /// board — the tray of the side whose home is bottom-left (unflipped: Black / slot 0)
    /// sits on the **left** frame strip, the other (White / slot 25) stays on the right;
    /// `flipped` rotates the whole arrangement 180°. `false` = both trays share one strip
    /// (right, or left when flipped) as Plakoto / Portes.
    public let splitTrays: Bool
    /// The fitted, centered square actually used inside the input rect.
    public let boardRect: CGRect
    public let scale: CGFloat
    public let frameInset: CGFloat
    public let pointWidth: CGFloat
    public let pointHeight: CGFloat
    public let checkerRadius: CGFloat
    public let barTop: CGPoint
    public let barBottom: CGPoint
    public let leftDiamondCenter: CGPoint
    public let rightDiamondCenter: CGPoint
    public let diamondSize: CGSize
    /// Center of the board square (and of the center bar), where the dice sit.
    public let boardCenter: CGPoint
    /// Side length of one die face, scaled from the design reference.
    public let diceSize: CGFloat

    public init(rect: CGRect, flipped: Bool = false, splitTrays: Bool = false) {
        self.flipped = flipped
        self.splitTrays = splitTrays
        let side = min(rect.width, rect.height)
        let originX = rect.minX + (rect.width - side) / 2
        let originY = rect.minY + (rect.height - side) / 2
        let s = side / Self.designSide

        boardRect = CGRect(x: originX, y: originY, width: side, height: side)
        scale = s
        frameInset = Self.frame * s
        pointWidth = Self.pointW * s
        pointHeight = Self.pointH * s
        checkerRadius = Self.checkerR * s

        func screen(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: originX + x * s, y: originY + y * s)
        }
        let barCenterX = Self.frame + Self.halfW + Self.bar / 2  // 450
        barTop = screen(barCenterX, Self.frame)
        barBottom = screen(barCenterX, Self.designSide - Self.frame)
        leftDiamondCenter = screen(Self.frame + Self.halfW / 2, Self.designSide / 2)
        rightDiamondCenter = screen(Self.frame + Self.halfW + Self.bar + Self.halfW / 2,
                                    Self.designSide / 2)
        diamondSize = CGSize(width: 78 * s, height: 138 * s)
        boardCenter = screen(barCenterX, Self.designSide / 2)
        diceSize = Self.diceFace * s
    }

    // ── Public API ─────────────────────────────────────────────────────────

    /// Maps a logical slot index to its 180°-rotated visual position.
    /// - Slots 0 ↔ 25 swap (bear-off trays exchange halves of the right strip).
    /// - Points 1–12 shift to 13–24 and vice versa.
    public static func flipIndex(_ n: Int) -> Int {
        switch n {
        case 0:      return 25
        case 25:     return 0
        case lowerBarSlot: return upperBarSlot
        case upperBarSlot: return lowerBarSlot
        case 1...12: return n + 12
        default:     return n - 12  // 13...24
        }
    }

    /// Bar slots (#143): checkers on the centre bar (Portes' hit checkers), past the
    /// 0…25 point/tray range. `lowerBarSlot` stacks up from the bottom frame along the
    /// bar, `upperBarSlot` down from the top frame (the two swap when `flipped`),
    /// leaving the middle of the bar to the dice. The caller decides which colour
    /// uses which.
    public static let lowerBarSlot = 26
    public static let upperBarSlot = 27

    private static func isBar(_ n: Int) -> Bool { n == lowerBarSlot || n == upperBarSlot }

    /// Visual quadrant of a logical index, accounting for `flipped`.
    public func quadrant(of index: Int) -> BoardQuadrant? {
        let p = flipped ? Self.flipIndex(index) : index
        switch p {
        case 1...6:   return .bottomRight
        case 7...12:  return .bottomLeft
        case 13...18: return .topLeft
        case 19...24: return .topRight
        default:      return nil
        }
    }

    /// Geometry for a slot 0…25. Slots 0 and 25 are the bear-off trays.
    /// When `flipped`, logical index `n` is drawn at the visual position of
    /// `flipIndex(n)`; `PointGeometry.index` is always the logical `index`.
    public func point(_ index: Int) -> PointGeometry {
        let physical = flipped ? Self.flipIndex(index) : index
        if physical == 0 || physical == 25 {
            let g = bearOff(physical)
            return PointGeometry(index: index, isTop: g.isTop, quadrant: nil,
                                 center: g.center, tip: g.tip,
                                 baselineLeft: g.baselineLeft,
                                 baselineRight: g.baselineRight,
                                 hitRect: g.hitRect)
        }
        let raw = Self.rawPoint(physical)
        let tipYDesign = raw.top ? raw.baseY + Self.pointH : raw.baseY - Self.pointH
        let half = Self.pointW / 2 - 1.5
        let laneY = raw.top ? raw.baseY : raw.baseY - Self.pointH
        // A bar slot's lane spans the bar's width (wider than a point), same depth.
        let laneW = Self.isBar(physical) ? Self.bar : Self.pointW
        let laneDesign = CGRect(x: raw.cx - laneW / 2, y: laneY,
                                width: laneW, height: Self.pointH)
        return PointGeometry(
            index: index,
            isTop: raw.top,
            quadrant: quadrant(of: index),
            center: toScreen(raw.cx, raw.baseY),
            tip: toScreen(raw.cx, tipYDesign),
            baselineLeft: toScreen(raw.cx - half, raw.baseY),
            baselineRight: toScreen(raw.cx + half, raw.baseY),
            hitRect: toScreen(laneDesign)
        )
    }

    /// Center of the checker at `slot` in a point's stack (slot 0 = base,
    /// closest to the baseline). Mirrors `Stack()` in the design reference.
    /// When `flipped`, uses the visual position of `flipIndex(index)`.
    public func checkerCenter(point index: Int, slot: Int) -> CGPoint {
        let physical = flipped ? Self.flipIndex(index) : index
        let r = Self.checkerR
        let step = 2 * r + 0.5
        if physical == 0 || physical == 25 {
            // A full-size checker is wider than the 40u strip; clamp the center
            // so the disc floats within the board rather than clipping the edge.
            let stripX: CGFloat
            if trayOnLeft(physical) {
                // Left strip: push center rightward away from the left edge.
                stripX = max(Self.frame / 2, r + 1)
            } else {
                // Right strip: pull center leftward away from the right edge.
                let stripCenter = Self.frame + Self.inner + Self.frame / 2  // 880
                stripX = min(stripCenter, Self.designSide - r - 1)          // ≈ 873.5
            }
            let top = physical == 25
            let cy = top
                ? Self.frame + r + 1 + CGFloat(slot) * step
                : (Self.designSide - Self.frame) - r - 1 - CGFloat(slot) * step
            return toScreen(stripX, cy)
        }
        let raw = Self.rawPoint(physical)
        let cy = raw.top
            ? raw.baseY + r + 1 + CGFloat(slot) * step
            : raw.baseY - r - 1 - CGFloat(slot) * step
        return toScreen(raw.cx, cy)
    }

    /// Centers for the dice rendered on the center bar, laid out **horizontally**
    /// in a single row centered on `boardCenter` (`diceFace + diceGap` apart): two
    /// dice for a normal roll, four side-by-side for a pasch. Returned in render
    /// order, so `diceCenters(count:)[i]` pairs with the i-th displayed die.
    public func diceCenters(count: Int) -> [CGPoint] {
        let step = (Self.diceFace + Self.diceGap) * scale
        let c = boardCenter
        let n = count >= 4 ? 4 : 2
        // Center the row: offsets are symmetric about 0 (e.g. ±0.5·step for two,
        // ±0.5·step and ±1.5·step for four).
        let mid = CGFloat(n - 1) / 2
        return (0..<n).map { CGPoint(x: c.x + (CGFloat($0) - mid) * step, y: c.y) }
    }

    /// Returns the first candidate slot whose `hitRect` contains `location`, or
    /// `nil` (e.g. a tap in the bar gap or on a non-candidate slot).
    public func hitTest(_ location: CGPoint, candidates: [Int]) -> Int? {
        for index in candidates where point(index).hitRect.contains(location) {
            return index
        }
        return nil
    }

    /// Hit test for a **move target** (a tap with a checker picked, or a drop): an exact
    /// `hitRect` hit on any of `targets` wins first, exactly like `hitTest`; only then do
    /// bear-off targets (slots 0 / 25) get their forgiving `bearOffZone`. The tray is a
    /// thin frame strip, so a finger that lands beside it — on the frame corner, or past
    /// the board's outer edge — still bears off. The zones lie wholly outside the playing
    /// surface (no point or bar lane reaches into them), so a tap or drop on a point is
    /// never read as a bear-off. Returns `nil` on a miss.
    ///
    /// `bearOffPad`: the board is showing the big bear-off pad (`bearOffPadRect`), so a
    /// tap or drop on it bears off too. The pad lies between the point tips, outside every
    /// point and bar lane, so it never steals a point's hit either.
    public func targetHitTest(_ location: CGPoint, targets: some Collection<Int>,
                              bearOffPad: Bool = false) -> Int? {
        let ordered = targets.sorted()
        if let exact = hitTest(location, candidates: ordered) { return exact }
        for tray in ordered where tray == 0 || tray == 25 {
            if bearOffZone(tray).contains(location) { return tray }
            if bearOffPad, bearOffPadRect(tray).contains(location) { return tray }
        }
        return nil
    }

    /// The big **bear-off pad** of tray `index` (logical 0 or 25): a rounded target in
    /// the empty band between the top and bottom point tips (design y 368…532), on the
    /// tray's side of the board, right beside the tray strip — between the side's diamond
    /// and the strip (design x 720…858 on the right, 42…180 on the left). It covers no
    /// point lane, no checker (stacks never reach the tips), no diamond and no die (dice
    /// sit on the centre bar, four across at most ±130 units), and it straddles the board's
    /// centre line, so both halves of the strip touch it. Follows `flipped` and
    /// `splitTrays` like the tray itself. 138 × 156 design units = about 57 × 65 pt on a
    /// 375 pt-wide iPhone board, about twice that on an iPad.
    public func bearOffPadRect(_ index: Int) -> CGRect {
        let physical = flipped ? Self.flipIndex(index) : index
        let x: CGFloat = trayOnLeft(physical) ? Self.frame + Self.padInset
                                              : Self.frame + Self.inner - Self.padInset - Self.padWidth
        let y = (Self.designSide - Self.padHeight) / 2
        return toScreen(CGRect(x: x, y: y, width: Self.padWidth, height: Self.padHeight))
    }

    /// Bear-off pad size in design units (see `bearOffPadRect`): it fits between the tips
    /// (`designSide - 2 · (frame + pointH)` = 164 tall) with 4 units to spare each way,
    /// and between the strip and the diamond (`halfW / 2 - diamond half-width 39` ≈ 143).
    private static let padWidth: CGFloat = 138
    private static let padHeight: CGFloat = 156
    private static let padInset: CGFloat = 2

    /// The forgiving bear-off hit zone of tray `index` (logical 0 or 25): the tray's half
    /// of its frame strip, widened to everything **outward** of the playing surface on that
    /// side — the strip, the frame corner above / below it, and past the board's edge
    /// (effectively unbounded, since a drag that started on the board keeps reporting
    /// locations beyond it). Inward it stops at the playing surface's edge (design x 860 on
    /// the right, 40 on the left); vertically at the board's centre line, where the other
    /// half of the strip begins. Follows `flipped` and `splitTrays` like the tray itself.
    public func bearOffZone(_ index: Int) -> CGRect {
        let physical = flipped ? Self.flipIndex(index) : index
        let tray = bearOff(physical).hitRect
        let far: CGFloat = 1_000_000
        let midY = boardRect.minY + Self.designSide / 2 * scale
        let minX = trayOnLeft(physical) ? -far : tray.minX
        let maxX = trayOnLeft(physical) ? tray.maxX : far
        let minY = physical == 25 ? -far : midY
        let maxY = physical == 25 ? midY : far
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // ── Canonical unit space (#280, real-time online play) ─────────────────

    /// A screen location as **canonical unit coordinates**: (0, 0) top-left … (1, 1)
    /// bottom-right of the board square as an unflipped board shows it, so two boards
    /// with different orientations (each player sees their own side at the bottom)
    /// agree on a spot. Clamped to the board.
    public func unitPoint(forScreen p: CGPoint) -> CGPoint {
        guard boardRect.width > 0, boardRect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        var u = CGPoint(x: (p.x - boardRect.minX) / boardRect.width,
                        y: (p.y - boardRect.minY) / boardRect.height)
        if flipped { u = CGPoint(x: 1 - u.x, y: 1 - u.y) }   // the flip is a 180° turn
        return CGPoint(x: min(1, max(0, u.x)), y: min(1, max(0, u.y)))
    }

    /// The screen location of canonical unit coordinates (`unitPoint(forScreen:)`'s inverse).
    public func screenPoint(forUnit u: CGPoint) -> CGPoint {
        let v = flipped ? CGPoint(x: 1 - u.x, y: 1 - u.y) : u
        return CGPoint(x: boardRect.minX + v.x * boardRect.width,
                       y: boardRect.minY + v.y * boardRect.height)
    }

    // ── Internals ──────────────────────────────────────────────────────────

    /// Whether the tray at *physical* slot 0 / 25 sits on the left frame strip.
    private func trayOnLeft(_ physical: Int) -> Bool {
        splitTrays ? physical == 0 : flipped
    }

    private func toScreen(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: boardRect.minX + x * scale, y: boardRect.minY + y * scale)
    }

    private func toScreen(_ rect: CGRect) -> CGRect {
        CGRect(x: boardRect.minX + rect.minX * scale,
               y: boardRect.minY + rect.minY * scale,
               width: rect.width * scale,
               height: rect.height * scale)
    }

    /// Design-space baseline center and orientation for a playable point 1…24.
    /// Bar slots (26/27) sit centred on the bar, baseline on the bottom / top frame.
    private static func rawPoint(_ n: Int) -> (cx: CGFloat, baseY: CGFloat, top: Bool) {
        switch n {
        case lowerBarSlot:
            return (frame + halfW + bar / 2, designSide - frame, false)
        case upperBarSlot:
            return (frame + halfW + bar / 2, frame, true)
        case 1...6:
            let i = CGFloat(n - 1)
            return (frame + inner - pointW * (i + 0.5), designSide - frame, false)
        case 7...12:
            let i = CGFloat(n - 7)
            return (frame + halfW - pointW * (i + 0.5), designSide - frame, false)
        case 13...18:
            let i = CGFloat(n - 13)
            return (frame + pointW * (i + 0.5), frame, true)
        default: // 19...24
            let i = CGFloat(n - 19)
            return (frame + halfW + bar + pointW * (i + 0.5), frame, true)
        }
    }

    /// Bear-off tray geometry: right frame strip normally, left frame strip when
    /// `flipped`. White (25) in the top half, Black (0) in the bottom half.
    private func bearOff(_ index: Int) -> PointGeometry {
        let top = index == 25
        let stripX = trayOnLeft(index) ? 0 : Self.frame + Self.inner   // 0 or 860
        let stripW = Self.frame                               // 40
        let yMin = top ? Self.frame : Self.designSide / 2
        let yMax = top ? Self.designSide / 2 : Self.designSide - Self.frame
        let trayDesign = CGRect(x: stripX, y: yMin, width: stripW, height: yMax - yMin)
        let center = toScreen(trayDesign.midX, trayDesign.midY)
        return PointGeometry(
            index: index,
            isTop: top,
            quadrant: nil,
            center: center,
            tip: center,
            baselineLeft: center,
            baselineRight: center,
            hitRect: toScreen(trayDesign)
        )
    }
}
