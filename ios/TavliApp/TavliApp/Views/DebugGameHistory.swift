#if DEBUG
import Foundation
import TavliEngine

/// DEBUG-only sample history, for checking "My games" and the history review without
/// playing games first. Launch with `-debugGameHistory`: four finished games are added
/// to the history (once — fixed ids, so relaunching doesn't add more): vs the computer
/// (Level 6, won, best of 3 game 2), two players (Fevga), online vs "Alex" (Portes,
/// lost, a double game) and a Full Tavli leg with a handicap — none analysed yet, so the
/// launch catch-up analyses them in the background — and "My games" opens. Seeded
/// random legal moves (plenty of mistakes to drill). Compiled out of release builds.
enum DebugGameHistory {
    static let launchArgument = "-debugGameHistory"

    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

    static func seedIfRequested() {
        guard isRequested else { return }
        let store = GameLogStore.default()
        let now = Date()
        let samples: [(UUID, GameSave)] = [
            sample(id: "0E000000-0000-4000-8000-000000000001", variant: GameVariants.plakotoStandard.id,
                   seed: 11, ai: .black, winner: .white, ago: 3600,
                   info: GameHistoryInfo(kind: .computer, localColor: .white, series: .bestOfThree, gameNumber: 2),
                   level: 6, now: now),
            sample(id: "0E000000-0000-4000-8000-000000000002", variant: GameVariants.fevga.id,
                   seed: 12, ai: nil, winner: .black, ago: 86_400,
                   info: GameHistoryInfo(kind: .twoPlayer, localColor: .white), now: now),
            sample(id: "0E000000-0000-4000-8000-000000000003", variant: GameVariants.portes.id,
                   seed: 13, ai: nil, winner: .white, points: 2, ago: 2 * 86_400,
                   info: .online(localColor: .black, opponentName: "Alex", matchID: "debug-match",
                                 gameIndex: 0, isSeries: false), now: now),
            sample(id: "0E000000-0000-4000-8000-000000000004", variant: GameVariants.plakoto.id,
                   seed: 14, ai: .white, winner: .black, ago: 5 * 86_400,
                   info: GameHistoryInfo(kind: .computer, localColor: .black, series: .fullTavli, gameNumber: 3),
                   level: 8, handicap: HandicapSetup(black: HandicapItems(rerolls: 2)), now: now),
        ]
        for (_, save) in samples { _ = try? store.appendIfAbsent(save) }
    }

    private static func sample(id: String, variant: String, seed: UInt64, ai: TavliEngine.Color?,
                               winner: TavliEngine.Color, points: Int? = nil, ago: TimeInterval,
                               info: GameHistoryInfo, level: Int? = nil,
                               handicap: HandicapSetup? = nil, now: Date) -> (UUID, GameSave) {
        let gameId = UUID(uuidString: id)!
        let config = GameConfig(variantID: variant)
        let v = config.variant
        let board = GameBoard(config: config)
        v.setUpInitialPosition(on: board)
        let dice = Dice(numberOfSides: config.dieSides)
        var record = GameRecord(startingPlayer: .white, aiColor: ai, gameId: gameId, variantID: v.id,
                                points: v.maxPoints > 1 ? (points ?? 1) : nil, handicap: handicap, aiLevel: level)
        var rng = seed &* 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return rng
        }
        var mover = TavliEngine.Color.white
        for _ in 0..<30 {
            let d1 = Int(next() % 6) + 1, d2 = Int(next() % 6) + 1
            dice.set(d1, d2)
            let legal = v.legalMoves(on: board, color: mover, dice: dice)
            var pairs: [[Int]] = []
            if !legal.isEmpty {
                let move = legal[Int(next() % UInt64(legal.count))]
                pairs = move.halfMoves.map { [$0.from.position, $0.to.position] }
                v.apply(move, on: board)
            }
            record.plies.append(PlyRecord(die1: d1, die2: d2, halfMoves: pairs))
            if v.isOver(on: board) { break }
            mover = mover.opponent
        }
        record.outcome = winner
        var save = GameSave(record: record, name: "Debug sample", savedAt: now.addingTimeInterval(-ago))
        save.logInfo = info
        return (gameId, save)
    }
}
#endif
