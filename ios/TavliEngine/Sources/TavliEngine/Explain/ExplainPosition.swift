import Foundation

/// A side-relative snapshot of a Plakoto (house or standard), Fevga or Portes position for the explainer
/// (mirrors `Pos` in `explain/core.py`, coordinates from `explain/variant.py`). "You" =
/// the side that just moved; arrays are indexed by YOUR path point − 1: your checkers run
/// 24 → 1 (home 1–6, start 24). Plakoto: the opponent starts on your 1 and runs 1 → 24.
/// Fevga: the opponent starts on your 12 and runs 12 → 1, then 24 → 13 (home 13–18).
public struct ExplainPosition: Equatable, Sendable {
    /// Fevga rules (one checker holds a point, no pins; the opponent's path wraps).
    public var fevga: Bool = false
    /// Standard Plakoto rules (#335): bear off with a larger die from the highest point;
    /// set from the board's variant.
    public var std: Bool = false
    /// Portes rules (#334): hits to the bar, entering, no pins; set from the board's variant.
    public var portes: Bool = false
    /// Portes: your / the opponent's checkers on the bar.
    public var meBar: Int = 0
    public var opBar: Int = 0
    /// Your free (owning) checkers on each point.
    public var meN: [Int]
    /// The opponent's free checkers on each point.
    public var opN: [Int]
    /// 1 where one of YOUR checkers is trapped under the opponent.
    public var meTrap: [Int]
    /// 1 where an OPPONENT checker is trapped under you.
    public var opTrap: [Int]
    public var meOff: Int
    public var opOff: Int

    /// Board index (1…24) → YOUR path point.
    @inline(__always) public static func toYou(_ i: Int, you: Color, fevga: Bool = false) -> Int {
        if fevga { return 25 - (you.isWhite ? i : FevgaGeometry.path(ofSlot: i)) }
        return you.isWhite ? 25 - i : i
    }
    /// YOUR path point → board index.
    @inline(__always) public static func fromYou(_ p: Int, you: Color, fevga: Bool = false) -> Int {
        if fevga { return you.isWhite ? 25 - p : FevgaGeometry.slot(ofPath: 25 - p) }
        return you.isWhite ? 25 - p : p
    }

    /// The opponent's path as YOUR points, from its start to its last home point.
    public static func oppPathPoints(fevga: Bool) -> [Int] {
        fevga ? Array((1...12).reversed()) + Array((13...24).reversed()) : Array(1...24)
    }

    public init(board: GameBoard, you: Color, fevga: Bool = false) {
        self.fevga = fevga
        self.std = board.variant.id == GameVariants.plakotoStandard.id
        meN = Array(repeating: 0, count: 24); opN = meN; meTrap = meN; opTrap = meN
        if board.variant.id == GameVariants.portes.id {   // bars + off trays share slots 0 / 25
            portes = true
            for i in 1...24 {
                let pt = board.points[i]
                guard let top = pt.topColor, pt.count > 0 else { continue }
                let p = Self.toYou(i, you: you) - 1
                if top == you { meN[p] = pt.count } else { opN[p] = pt.count }
            }
            meOff = PortesVariant.borneOffCount(you, on: board)
            opOff = PortesVariant.borneOffCount(you.opponent, on: board)
            meBar = PortesVariant.barCount(you, on: board)
            opBar = PortesVariant.barCount(you.opponent, on: board)
            return
        }
        for i in 1...24 {
            let pt = board.points[i]
            guard let top = pt.topColor else { continue }
            let p = Self.toYou(i, you: you, fevga: fevga) - 1
            let pinned = pt.isCaptured
            let n = pt.activeCount
            if top == you {
                meN[p] = n
                if pinned { opTrap[p] = 1 }
            } else {
                opN[p] = n
                if pinned { meTrap[p] = 1 }
            }
        }
        let whiteOff = board.points[25].count, blackOff = board.points[0].count
        meOff = you.isWhite ? whiteOff : blackOff
        opOff = you.isWhite ? blackOff : whiteOff
    }

    /// (your pips, opponent's pips), trapped checkers included.
    public var pips: (Int, Int) {
        var me = 0, op = 0
        for k in 0..<24 { me += (meN[k] + meTrap[k]) * (k + 1) }
        for (j, p) in Self.oppPathPoints(fevga: fevga).enumerated() { op += (opN[p - 1] + opTrap[p - 1]) * (24 - j) }
        return (me + 25 * meBar, op + 25 * opBar)
    }
}
