import CoreGraphics
import XCTest
@testable import BoardGeometry

final class BoardGeometryTests: XCTestCase {
    /// Reference geometry: scale 1, origin 0 — values match the design `pointGeom`.
    private let geom = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900))
    private let eps: CGFloat = 1e-6

    // 1 ── Quadrant mapping ────────────────────────────────────────────────
    func testQuadrantMapping() {
        for n in 1...6 { XCTAssertEqual(geom.point(n).quadrant, .bottomRight, "point \(n)") }
        for n in 7...12 { XCTAssertEqual(geom.point(n).quadrant, .bottomLeft, "point \(n)") }
        for n in 13...18 { XCTAssertEqual(geom.point(n).quadrant, .topLeft, "point \(n)") }
        for n in 19...24 { XCTAssertEqual(geom.point(n).quadrant, .topRight, "point \(n)") }
        XCTAssertNil(geom.point(0).quadrant)
        XCTAssertNil(geom.point(25).quadrant)
    }

    // 2 ── Row mapping ─────────────────────────────────────────────────────
    func testRowMapping() {
        for n in 1...12 { XCTAssertFalse(geom.point(n).isTop, "point \(n) should be bottom") }
        for n in 13...24 { XCTAssertTrue(geom.point(n).isTop, "point \(n) should be top") }
    }

    // 3 ── Position within row (exact + ordering) ──────────────────────────
    func testExactBaselineCenters() {
        let pointW: CGFloat = 365.0 / 6.0
        // Bottom-right, point 1 is rightmost; baseline on bottom frame.
        XCTAssertEqual(geom.point(1).center.x, 40 + 820 - pointW * 0.5, accuracy: eps)
        XCTAssertEqual(geom.point(1).center.y, 860, accuracy: eps)
        // Top-left, point 13 is leftmost; baseline on top frame.
        XCTAssertEqual(geom.point(13).center.x, 40 + pointW * 0.5, accuracy: eps)
        XCTAssertEqual(geom.point(13).center.y, 40, accuracy: eps)
        // Top-right, point 19 starts just past the bar.
        XCTAssertEqual(geom.point(19).center.x, 40 + 365 + 90 + pointW * 0.5, accuracy: eps)
        XCTAssertEqual(geom.point(19).center.y, 40, accuracy: eps)
    }

    func testWithinRowOrdering() {
        // BR and BL run right→left as the index increases.
        for (lo, hi) in [(1, 6), (7, 12)] {
            for n in lo..<hi {
                XCTAssertGreaterThan(geom.point(n).center.x, geom.point(n + 1).center.x,
                                     "point \(n) should be right of \(n + 1)")
            }
        }
        // TL and TR run left→right.
        for (lo, hi) in [(13, 18), (19, 24)] {
            for n in lo..<hi {
                XCTAssertLessThan(geom.point(n).center.x, geom.point(n + 1).center.x,
                                  "point \(n) should be left of \(n + 1)")
            }
        }
    }

    // 4 ── Tip direction + baseline width ──────────────────────────────────
    func testTipDirection() {
        for n in 1...12 { // bottom points tip upward
            XCTAssertLessThan(geom.point(n).tip.y, geom.point(n).center.y, "point \(n)")
        }
        for n in 13...24 { // top points tip downward
            XCTAssertGreaterThan(geom.point(n).tip.y, geom.point(n).center.y, "point \(n)")
        }
    }

    func testBaselineWidth() {
        let pointW: CGFloat = 365.0 / 6.0
        let p = geom.point(1)
        XCTAssertEqual(p.baselineRight.x - p.baselineLeft.x, pointW - 3.0, accuracy: eps)
    }

    // 5 ── Bear-off slots ──────────────────────────────────────────────────
    func testBearOffSlots() {
        let white = geom.point(25)
        let black = geom.point(0)
        XCTAssertNil(white.quadrant)
        XCTAssertNil(black.quadrant)
        // Both on the right of board center.
        XCTAssertGreaterThan(white.center.x, 450)
        XCTAssertGreaterThan(black.center.x, 450)
        // White (25) in the top half, Black (0) in the bottom half.
        XCTAssertLessThan(white.center.y, 450)
        XCTAssertGreaterThan(black.center.y, 450)
        // Defined, non-empty hit rects.
        XCTAssertGreaterThan(white.hitRect.width, 0)
        XCTAssertGreaterThan(white.hitRect.height, 0)
        XCTAssertGreaterThan(black.hitRect.width, 0)
        XCTAssertGreaterThan(black.hitRect.height, 0)
    }

    // 5b ── Bear-off checker stacking ──────────────────────────────────────
    func testBearOffCheckerStacking() {
        let r = geom.checkerRadius
        // White (25) stacks downward from the top; Black (0) upward from the
        // bottom. Both keep a constant strip x across slots.
        let w0 = geom.checkerCenter(point: 25, slot: 0)
        let w1 = geom.checkerCenter(point: 25, slot: 1)
        XCTAssertEqual(w0.x, w1.x, accuracy: eps)
        XCTAssertGreaterThan(w1.y, w0.y, "white tray stacks downward")
        let b0 = geom.checkerCenter(point: 0, slot: 0)
        let b1 = geom.checkerCenter(point: 0, slot: 1)
        XCTAssertEqual(b0.x, b1.x, accuracy: eps)
        XCTAssertLessThan(b1.y, b0.y, "black tray stacks upward")
        // A full-size checker is wider than the strip but must not clip the
        // board's right edge (it floats over the strip + play-surface edge).
        for slot in 0..<5 {
            XCTAssertLessThanOrEqual(
                geom.checkerCenter(point: 25, slot: slot).x + r, geom.boardRect.maxX,
                "white tray checker slot \(slot) clips the board edge"
            )
            XCTAssertLessThanOrEqual(
                geom.checkerCenter(point: 0, slot: slot).x + r, geom.boardRect.maxX,
                "black tray checker slot \(slot) clips the board edge"
            )
        }
    }

    // 5c ── Dice layout (center bar) ───────────────────────────────────────
    func testDiceLayout() {
        // Board center coincides with the bar center; die size is the design 56.
        XCTAssertEqual(geom.boardCenter.x, 450, accuracy: eps)
        XCTAssertEqual(geom.boardCenter.y, 450, accuracy: eps)
        XCTAssertEqual(geom.diceSize, 56, accuracy: eps)
        // Two dice sit horizontally next to each other, centered on the bar,
        // one die + gap (56+12=68) apart → design (416,450)/(484,450).
        let two = geom.diceCenters(count: 2)
        XCTAssertEqual(two.count, 2)
        XCTAssertEqual(two[0], CGPoint(x: 416, y: 450))
        XCTAssertEqual(two[1], CGPoint(x: 484, y: 450))
        // A pasch is all four dice in a single horizontal row (same y, left→right).
        let four = geom.diceCenters(count: 4)
        XCTAssertEqual(four, [
            CGPoint(x: 348, y: 450), CGPoint(x: 416, y: 450),
            CGPoint(x: 484, y: 450), CGPoint(x: 552, y: 450),
        ])
        // Layout scales with the board.
        let half = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 450, height: 450))
        XCTAssertEqual(half.diceSize, 28, accuracy: eps)
        XCTAssertEqual(half.diceCenters(count: 2)[0], CGPoint(x: 208, y: 225))
    }

    // 6 ── Scaling / fit ───────────────────────────────────────────────────
    func testHalfScale() {
        let half = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 450, height: 450))
        XCTAssertEqual(half.scale, 0.5, accuracy: eps)
        for n in [1, 7, 13, 19, 0, 25] {
            XCTAssertEqual(half.point(n).center.x, geom.point(n).center.x * 0.5, accuracy: eps)
            XCTAssertEqual(half.point(n).center.y, geom.point(n).center.y * 0.5, accuracy: eps)
        }
    }

    func testNonSquareFitsCenteredSquare() {
        let g = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 1000, height: 600))
        XCTAssertEqual(g.boardRect, CGRect(x: 200, y: 0, width: 600, height: 600))
        XCTAssertEqual(g.scale, 600.0 / 900.0, accuracy: eps)
        // A tall rect centers vertically instead.
        let tall = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 600, height: 1000))
        XCTAssertEqual(tall.boardRect, CGRect(x: 0, y: 200, width: 600, height: 600))
    }

    // ── Flip ──────────────────────────────────────────────────────────────

    func testFlipIndex() {
        // Bear-off trays swap.
        XCTAssertEqual(BoardGeometry.flipIndex(0), 25)
        XCTAssertEqual(BoardGeometry.flipIndex(25), 0)
        // Points 1–12 shift +12, points 13–24 shift −12.
        XCTAssertEqual(BoardGeometry.flipIndex(1), 13)
        XCTAssertEqual(BoardGeometry.flipIndex(12), 24)
        XCTAssertEqual(BoardGeometry.flipIndex(13), 1)
        XCTAssertEqual(BoardGeometry.flipIndex(24), 12)
        // Verify it is its own inverse.
        for n in 0...25 {
            XCTAssertEqual(BoardGeometry.flipIndex(BoardGeometry.flipIndex(n)), n, "n=\(n)")
        }
    }

    func testFlippedPointMatchesRotatedUnflipped() {
        let flipped = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900),
                                    flipped: true)
        // Logical point 1 (normally BR) should appear at the visual position
        // of point 13 (TL) in the unflipped geometry.
        XCTAssertEqual(flipped.point(1).center.x, geom.point(13).center.x, accuracy: eps)
        XCTAssertEqual(flipped.point(1).center.y, geom.point(13).center.y, accuracy: eps)
        // Logical point 24 (normally TR) should appear at point 12 (BL).
        XCTAssertEqual(flipped.point(24).center.x, geom.point(12).center.x, accuracy: eps)
        XCTAssertEqual(flipped.point(24).center.y, geom.point(12).center.y, accuracy: eps)
        // Bear-off trays move to the LEFT strip when flipped.
        // y coordinates still match the swapped unflipped positions (top↔bottom swap);
        // x is now the left-strip midpoint (frame/2 = 20), not the right (880).
        XCTAssertEqual(flipped.point(0).center.y, geom.point(25).center.y, accuracy: eps)
        XCTAssertLessThan(flipped.point(0).center.x, 450, "flipped Black tray must be on left")
        XCTAssertEqual(flipped.point(25).center.y, geom.point(0).center.y, accuracy: eps)
        XCTAssertLessThan(flipped.point(25).center.x, 450, "flipped White tray must be on left")
    }

    func testFlippedCheckerCenterSwapsBearOff() {
        let flipped = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900),
                                    flipped: true)
        // Flipped bear-off moves to the LEFT strip. Black's tray (logical 0) stacks
        // from the top (same vertical direction as unflipped White/25), but at the
        // left-strip x rather than the right-strip x.
        let fBlack0 = flipped.checkerCenter(point: 0, slot: 0)
        let fBlack1 = flipped.checkerCenter(point: 0, slot: 1)
        // y grows downward from the top, same as unflipped slot 25.
        XCTAssertEqual(fBlack0.y, geom.checkerCenter(point: 25, slot: 0).y, accuracy: eps)
        XCTAssertGreaterThan(fBlack1.y, fBlack0.y, "flipped Black tray stacks downward")
        // x is on the left side of the board.
        XCTAssertLessThan(fBlack0.x, 450, "flipped Black tray checker must be on left")
        // x is constant across slots.
        XCTAssertEqual(fBlack0.x, fBlack1.x, accuracy: eps)
    }

    func testFlippedHitTestReturnsLogicalIndex() {
        let flipped = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900),
                                    flipped: true)
        // Tapping at the visual center of unflipped-point 13 (= flipped logical 1)
        // should return logical index 1.
        let r13 = geom.point(13).hitRect
        let loc = CGPoint(x: r13.midX, y: r13.midY)
        XCTAssertEqual(flipped.hitTest(loc, candidates: Array(1...24)), 1)
    }

    // 7 ── hitTest ─────────────────────────────────────────────────────────
    func testHitTestPlayablePoint() {
        let inside = geom.point(1).hitRect
        let loc = CGPoint(x: inside.midX, y: inside.midY)
        XCTAssertEqual(geom.hitTest(loc, candidates: [1, 2, 3]), 1)
        XCTAssertNil(geom.hitTest(loc, candidates: [2, 3]), "not a candidate → nil")
    }

    func testHitTestBarGapMisses() {
        let all = Array(0...25)
        // Center of the board sits in the bar gap, no point lane.
        XCTAssertNil(geom.hitTest(CGPoint(x: 450, y: 450), candidates: all))
    }

    func testHitTestBearOff() {
        let all = Array(0...25)
        XCTAssertEqual(geom.hitTest(geom.point(25).center, candidates: all), 25)
        XCTAssertEqual(geom.hitTest(geom.point(0).center, candidates: all), 0)
    }

    // ── Forgiving bear-off targets ───────────────────────────────────────────

    func testTargetHitTestBearOffZoneRightStrip() {
        // White (25) bears off into the top half of the right strip.
        XCTAssertEqual(geom.targetHitTest(geom.point(25).center, targets: [25]), 25)
        // The frame corner above the tray, and past the board's right / top edge.
        for p in [CGPoint(x: 880, y: 10), CGPoint(x: 950, y: 200), CGPoint(x: 1200, y: -80),
                  CGPoint(x: 905, y: 449)] {
            XCTAssertEqual(geom.targetHitTest(p, targets: [25, 20]), 25, "\(p)")
        }
        // Not the other half of the strip, nor the playing surface beside the tray.
        for p in [CGPoint(x: 880, y: 451), CGPoint(x: 950, y: 700), CGPoint(x: 859, y: 200),
                  CGPoint(x: 830, y: 400), CGPoint(x: 830, y: 20)] {
            XCTAssertNil(geom.targetHitTest(p, targets: [25]), "\(p)")
        }
        // Black (0): the bottom half, outward and below.
        XCTAssertEqual(geom.targetHitTest(CGPoint(x: 990, y: 1000), targets: [0]), 0)
        XCTAssertNil(geom.targetHitTest(CGPoint(x: 990, y: 300), targets: [0]))
    }

    func testTargetHitTestNeverStealsAPoint() {
        // A home point that is also a target wins on its own lane, right up to the strip.
        let lane = geom.point(1).hitRect
        let edge = CGPoint(x: lane.maxX - 0.5, y: lane.midY)
        XCTAssertEqual(geom.targetHitTest(edge, targets: [0, 1]), 1)
        XCTAssertEqual(geom.targetHitTest(CGPoint(x: lane.maxX, y: lane.midY), targets: [0, 1]), 0)
        // The zone lies wholly outside every point and bar lane.
        for tray in [0, 25] {
            for g in [geom,
                      BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900), flipped: true),
                      BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900), splitTrays: true),
                      BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900),
                                    flipped: true, splitTrays: true)] {
                let zone = g.bearOffZone(tray)
                for n in Array(1...24) + [BoardGeometry.lowerBarSlot, BoardGeometry.upperBarSlot] {
                    // Shared edges only (a float hair of overlap is fine: lanes win first).
                    let overlap = zone.intersection(g.point(n).hitRect)
                    XCTAssertTrue(overlap.isNull || overlap.width < eps || overlap.height < eps,
                                   "tray \(tray) zone overlaps \(n) (flipped \(g.flipped), split \(g.splitTrays))")
                }
                XCTAssertTrue(zone.contains(g.point(tray).center), "tray \(tray) zone holds its tray")
            }
        }
        // Not a target → no zone.
        XCTAssertNil(geom.targetHitTest(CGPoint(x: 950, y: 200), targets: [20, 21]))
    }

    func testBearOffZoneFollowsFlipAndSplit() {
        let r = CGRect(x: 0, y: 0, width: 900, height: 900)
        // Flipped (shared trays on the left strip): White's tray bottom-left.
        let flipped = BoardGeometry(rect: r, flipped: true)
        XCTAssertEqual(flipped.targetHitTest(CGPoint(x: -60, y: 950), targets: [25]), 25)
        XCTAssertEqual(flipped.targetHitTest(CGPoint(x: 20, y: 880), targets: [25]), 25)
        XCTAssertNil(flipped.targetHitTest(CGPoint(x: 950, y: 200), targets: [25]))
        XCTAssertEqual(flipped.targetHitTest(CGPoint(x: -60, y: 100), targets: [0]), 0)
        // Fevga split: Black (0) bottom-left, White (25) top-right.
        let split = BoardGeometry(rect: r, splitTrays: true)
        XCTAssertEqual(split.targetHitTest(CGPoint(x: -40, y: 900), targets: [0]), 0)
        XCTAssertNil(split.targetHitTest(CGPoint(x: 950, y: 700), targets: [0]))
        XCTAssertEqual(split.targetHitTest(CGPoint(x: 950, y: 100), targets: [25]), 25)
        // Split + flipped: rotated 180°, Black top-right, White bottom-left.
        let both = BoardGeometry(rect: r, flipped: true, splitTrays: true)
        XCTAssertEqual(both.targetHitTest(CGPoint(x: 950, y: 100), targets: [0]), 0)
        XCTAssertEqual(both.targetHitTest(CGPoint(x: -40, y: 900), targets: [25]), 25)
        XCTAssertNil(both.targetHitTest(CGPoint(x: -40, y: 900), targets: [0]))
    }

    func testBearOffZoneScalesWithAnOffsetBoard() {
        // A 375-pt board centred in a taller rect (iPhone portrait-like).
        let g = BoardGeometry(rect: CGRect(x: 0, y: 100, width: 375, height: 600))
        let tray = g.point(25).hitRect
        XCTAssertEqual(g.bearOffZone(25).minX, tray.minX, accuracy: eps)
        XCTAssertEqual(g.bearOffZone(25).maxY, g.boardRect.midY, accuracy: eps)
        XCTAssertEqual(g.targetHitTest(CGPoint(x: 390, y: g.boardRect.minY - 10), targets: [25]), 25)
        XCTAssertNil(g.targetHitTest(CGPoint(x: 390, y: g.boardRect.midY + 1), targets: [25]))
    }

    // ── Bear-off pad ──────────────────────────────────────────────────────────

    func testBearOffPadSitsBetweenTheTipsBesideItsTray() {
        let r = CGRect(x: 0, y: 0, width: 900, height: 900)
        let boards = [geom,
                      BoardGeometry(rect: r, flipped: true),
                      BoardGeometry(rect: r, splitTrays: true),
                      BoardGeometry(rect: r, flipped: true, splitTrays: true)]
        for g in boards {
            for tray in [0, 25] {
                let pad = g.bearOffPadRect(tray)
                let where_ = "tray \(tray) flipped \(g.flipped) split \(g.splitTrays)"
                // Never on a point or bar lane (lanes run from the frame to the tips).
                for n in Array(1...24) + [BoardGeometry.lowerBarSlot, BoardGeometry.upperBarSlot] {
                    XCTAssertFalse(pad.intersects(g.point(n).hitRect), "\(where_) covers lane \(n)")
                }
                // Never on a checker: the fifth (last drawn) checker of every point is clear.
                for n in 1...24 {
                    let c = g.checkerCenter(point: n, slot: 4)
                    let disc = CGRect(x: c.x - g.checkerRadius, y: c.y - g.checkerRadius,
                                      width: 2 * g.checkerRadius, height: 2 * g.checkerRadius)
                    XCTAssertFalse(pad.intersects(disc), "\(where_) covers point \(n)'s checker")
                }
                // Never on a diamond or a die (four dice is the widest row).
                for d in [g.leftDiamondCenter, g.rightDiamondCenter] {
                    let diamond = CGRect(x: d.x - g.diamondSize.width / 2, y: d.y - g.diamondSize.height / 2,
                                         width: g.diamondSize.width, height: g.diamondSize.height)
                    XCTAssertFalse(pad.intersects(diamond), "\(where_) covers a diamond")
                }
                for c in g.diceCenters(count: 4) {
                    let die = CGRect(x: c.x - g.diceSize / 2, y: c.y - g.diceSize / 2,
                                     width: g.diceSize, height: g.diceSize)
                    XCTAssertFalse(pad.intersects(die), "\(where_) covers a die")
                }
                // Inside the playing surface, straddling the centre line, on the tray's side.
                XCTAssertTrue(CGRect(x: 40, y: 40, width: 820, height: 820).contains(pad), where_)
                XCTAssertLessThan(pad.minY, 450); XCTAssertGreaterThan(pad.maxY, 450)
                let trayX = g.point(tray).center.x
                XCTAssertEqual(trayX < 450, pad.midX < 450, "\(where_) on the wrong side")
                XCTAssertLessThan(abs(pad.midX - trayX), 200, "\(where_) not beside its tray")
            }
        }
    }

    func testBearOffPadIsAtLeast44PointsOnTheSmallestIPhone() {
        // iPhone 13 mini portrait: the board is the full 375 pt safe width.
        let g = BoardGeometry(rect: CGRect(x: 0, y: 200, width: 375, height: 375))
        let pad = g.bearOffPadRect(25)
        XCTAssertGreaterThanOrEqual(pad.width, 44)
        XCTAssertGreaterThanOrEqual(pad.height, 44)
        XCTAssertEqual(pad.width, 57.5, accuracy: 0.1)
        XCTAssertEqual(pad.height, 65, accuracy: 0.1)
    }

    func testTargetHitTestCountsThePadOnlyWhenShown() {
        let pad = geom.bearOffPadRect(25)
        let mid = CGPoint(x: pad.midX, y: pad.midY)
        XCTAssertNil(geom.targetHitTest(mid, targets: [25, 20]))
        XCTAssertEqual(geom.targetHitTest(mid, targets: [25, 20], bearOffPad: true), 25)
        // Not a bear-off target → the pad means nothing.
        XCTAssertNil(geom.targetHitTest(mid, targets: [20, 21], bearOffPad: true))
        // Flipped: White's tray and pad are on the left.
        let flipped = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900), flipped: true)
        XCTAssertEqual(flipped.targetHitTest(CGPoint(x: 110, y: 450), targets: [25], bearOffPad: true), 25)
        XCTAssertNil(flipped.targetHitTest(CGPoint(x: 790, y: 450), targets: [25], bearOffPad: true))
    }

    // ── Bar slots (#143) ──────────────────────────────────────────────────────
    func testBarSlotsStackAlongTheBarFromEachFrame() {
        let lower = BoardGeometry.lowerBarSlot, upper = BoardGeometry.upperBarSlot
        let r = geom.checkerRadius
        XCTAssertNil(geom.point(lower).quadrant)
        XCTAssertFalse(geom.point(lower).isTop)
        XCTAssertTrue(geom.point(upper).isTop)
        // Centred on the bar, stacking inward from the bottom / top frame.
        XCTAssertEqual(geom.checkerCenter(point: lower, slot: 0).x, 450, accuracy: eps)
        XCTAssertEqual(geom.checkerCenter(point: lower, slot: 0).y, 860 - r - 1, accuracy: eps)
        XCTAssertEqual(geom.checkerCenter(point: upper, slot: 0).y, 40 + r + 1, accuracy: eps)
        XCTAssertLessThan(geom.checkerCenter(point: lower, slot: 1).y,
                          geom.checkerCenter(point: lower, slot: 0).y)
        // Five checkers stay clear of the dice row at the board centre.
        XCTAssertGreaterThan(geom.checkerCenter(point: lower, slot: 4).y - r, 450 + geom.diceSize / 2)
        XCTAssertLessThan(geom.checkerCenter(point: upper, slot: 4).y + r, 450 - geom.diceSize / 2)
        // The lane spans the bar's width.
        XCTAssertEqual(geom.point(lower).hitRect.width, 90, accuracy: eps)
    }

    func testBarSlotsHitTestAndFlip() {
        let lower = BoardGeometry.lowerBarSlot, upper = BoardGeometry.upperBarSlot
        let all = Array(0...27)
        XCTAssertEqual(geom.hitTest(geom.checkerCenter(point: lower, slot: 0), candidates: all), lower)
        XCTAssertEqual(geom.hitTest(geom.checkerCenter(point: upper, slot: 0), candidates: all), upper)
        // The board centre (dice) is not a bar hit.
        XCTAssertNil(geom.hitTest(geom.boardCenter, candidates: [lower, upper]))
        // Flipped (Black's view): the two bar halves swap.
        XCTAssertEqual(BoardGeometry.flipIndex(lower), upper)
        XCTAssertEqual(BoardGeometry.flipIndex(upper), lower)
        let flipped = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900), flipped: true)
        XCTAssertEqual(flipped.checkerCenter(point: lower, slot: 0), geom.checkerCenter(point: upper, slot: 0))
    }

    // Fevga (#270): split trays sit beside each side's own home.
    func testSplitTraysUnflipped() {
        let g = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900), splitTrays: true)
        // White (25): top-right strip; Black (0): bottom-left strip.
        XCTAssertEqual(g.point(25).hitRect.minX, 860, accuracy: eps)
        XCTAssertLessThan(g.point(25).hitRect.maxY, 450 + eps)
        XCTAssertEqual(g.point(0).hitRect.minX, 0, accuracy: eps)
        XCTAssertGreaterThan(g.point(0).hitRect.minY, 450 - eps)
        XCTAssertLessThan(g.checkerCenter(point: 0, slot: 0).x, 40 + eps + 40)
        XCTAssertGreaterThan(g.checkerCenter(point: 25, slot: 0).x, 860)
        XCTAssertEqual(g.hitTest(g.point(0).center, candidates: [0, 25]), 0)
    }

    func testSplitTraysFlippedRotates180() {
        let g = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900),
                              flipped: true, splitTrays: true)
        // Black's view: White's tray is bottom-left, Black's top-right.
        XCTAssertEqual(g.point(25).hitRect.minX, 0, accuracy: eps)
        XCTAssertGreaterThan(g.point(25).hitRect.minY, 450 - eps)
        XCTAssertEqual(g.point(0).hitRect.minX, 860, accuracy: eps)
        XCTAssertLessThan(g.point(0).hitRect.maxY, 450 + eps)
    }

    func testSharedTraysUnchangedWithoutSplit() {
        let g = BoardGeometry(rect: CGRect(x: 0, y: 0, width: 900, height: 900))
        XCTAssertEqual(g.point(0).hitRect.minX, 860, accuracy: eps)
        XCTAssertEqual(g.point(25).hitRect.minX, 860, accuracy: eps)
    }

    // MARK: - Canonical unit space (#280)

    func testUnitPointsAgreeAcrossOrientations() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 520)   // board square centred inside
        let plain = BoardGeometry(rect: rect)
        let turned = BoardGeometry(rect: rect, flipped: true)
        // A checker's centre on point 5 means the same spot on both boards.
        for point in [1, 5, 12, 13, 20, 24] {
            let a = plain.unitPoint(forScreen: plain.checkerCenter(point: point, slot: 2))
            let b = turned.unitPoint(forScreen: turned.checkerCenter(point: point, slot: 2))
            XCTAssertEqual(a.x, b.x, accuracy: 1e-9, "point \(point)")
            XCTAssertEqual(a.y, b.y, accuracy: 1e-9, "point \(point)")
        }
        // Round trip, and off-board spots clamp.
        let spot = CGPoint(x: 123, y: 321)
        for g in [plain, turned] {
            let back = g.screenPoint(forUnit: g.unitPoint(forScreen: spot))
            XCTAssertEqual(back.x, spot.x, accuracy: 1e-9)
            XCTAssertEqual(back.y, spot.y, accuracy: 1e-9)
        }
        XCTAssertEqual(plain.unitPoint(forScreen: CGPoint(x: -50, y: 9999)), CGPoint(x: 0, y: 1))
    }
}
