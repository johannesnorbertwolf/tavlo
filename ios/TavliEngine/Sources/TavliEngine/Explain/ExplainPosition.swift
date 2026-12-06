import Foundation

/// A side-relative snapshot of a house-Plakoto position for the explainer (mirrors
/// `Pos` in `explain/core.py`). "You" = the side that just moved; arrays are indexed by
/// YOUR path point − 1: your checkers run 24 → 1 (home 1–6, start 24), the opponent
/// starts on your 1 and runs 1 → 24.
public struct ExplainPosition: Equatable, Sendable {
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
    @inline(__always) public static func toYou(_ i: Int, you: Color) -> Int { you.isWhite ? 25 - i : i }
    /// YOUR path point → board index.
    @inline(__always) public static func fromYou(_ p: Int, you: Color) -> Int { you.isWhite ? 25 - p : p }

    public init(board: GameBoard, you: Color) {
        meN = Array(repeating: 0, count: 24); opN = meN; meTrap = meN; opTrap = meN
        for i in 1...24 {
            let pt = board.points[i]
            guard let top = pt.topColor else { continue }
            let p = Self.toYou(i, you: you) - 1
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
        for k in 0..<24 {
            me += (meN[k] + meTrap[k]) * (k + 1)
            op += (opN[k] + opTrap[k]) * (24 - k)
        }
        return (me, op)
    }
}
