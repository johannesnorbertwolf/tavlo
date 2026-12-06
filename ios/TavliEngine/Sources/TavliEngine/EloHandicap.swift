import Foundation

/// Elo ↔ the online shared weighted-dice slider (#282). Pure functions, no state.
///
/// **Elo side.** A player rated `d` points above the opponent has the expected score
/// `winChance(eloDiff: d) = 1 / (1 + 10^(−d/400))` per rated unit (a match). In log-odds
/// that is `d · ln 10 / 400`, so Elo gaps add in the same unit as the handicap table.
/// A best-of-(2k−1) match (`gamesToWin` = k) is converted to the per-game win chance first
/// (`gameWinChance(matchWinChance:gamesToWin:)`), because the slider was measured per game.
///
/// **Slider side.** `HandicapTable` holds, per variant, the measured log-odds shift of each
/// slider level for the favoured side (`weighted_gain:<g>` cells — fixed gain, the only weighted-dice mode — gold self-play, #282,
/// `scripts/slider_calibration.py`); `sliderLogOdds(table:variantID:)` reads them as
/// `[0, s1, s2, s3, s4]`. Levers combine by adding log-odds (concept §5), so with the slider
/// at level L favouring the weaker player the stronger one's per-game log-odds become
/// `logit(p) − s_L`.
///
/// **Recommendation.** `recommend(eloDiff:levelLogOdds:)` picks the level (0…4, always
/// favouring the lower-rated player) whose shift is closest to the gap's log-odds, i.e. the
/// one that brings the game nearest to 50/50; ties go to the lower level.
///
/// **Keep in sync** with `server/src/elo-handicap.ts`; both are pinned to the Python reference
/// cases in `server/test/data/elo-handicap-cases.json` (`ios/scripts/make_slider_calibration.py`).
public enum EloHandicap {
    /// The slider's levels (Slight … Very strong), as `WeightedDice.levels`.
    public static let levels = WeightedDice.levels

    /// Expected score of a player rated `eloDiff` above the opponent: 1 / (1 + 10^(−d/400)).
    public static func winChance(eloDiff d: Double) -> Double {
        1 / (1 + pow(10, -d / 400))
    }

    /// The same in log-odds: d · ln 10 / 400.
    public static func logOdds(eloDiff d: Double) -> Double {
        d * log(10) / 400
    }

    /// The Elo difference whose expected score is `p` (0 < p < 1): 400 · log10(p / (1 − p)).
    public static func eloDiff(winChance p: Double) -> Double {
        400 * log10(p / (1 - p))
    }

    /// Chance to win a first-to-`k` match (no draws) with per-game win chance `p`:
    /// Σ_{j<k} C(k−1+j, j) p^k (1−p)^j. k = 1 is `p` itself.
    public static func matchWinChance(gameWinChance p: Double, gamesToWin k: Int) -> Double {
        let k = max(k, 1)
        var total = 0.0
        var binom = 1.0  // C(k−1+j, j)
        for j in 0..<k {
            if j > 0 { binom *= Double(k - 1 + j) / Double(j) }
            total += binom * pow(p, Double(k)) * pow(1 - p, Double(j))
        }
        return total
    }

    /// The per-game win chance whose first-to-`k` match chance is `m` (bisection, monotone).
    public static func gameWinChance(matchWinChance m: Double, gamesToWin k: Int) -> Double {
        if k <= 1 { return m }
        var lo = 0.0, hi = 1.0
        for _ in 0..<100 {
            let mid = 0.5 * (lo + hi)
            if matchWinChance(gameWinChance: mid, gamesToWin: k) < m { lo = mid } else { hi = mid }
        }
        return 0.5 * (lo + hi)
    }

    /// The measured log-odds shift per slider level for `variantID`, `[0, s1, …, s4]`, from the
    /// table's `weighted_gain:<g>` (fixed gain) cells; `nil` when any level is not measured there.
    public static func sliderLogOdds(table: HandicapTable, variantID: String) -> [Double]? {
        let t = table.forVariant(variantID)
        var out = [0.0]
        for g in WeightedDiceMode.fixedGain.strengths {
            guard let s = t.cells[HandicapTable.label(WeightedDiceMode.fixedGain.harnessKind, g)]?.logOddsShift
            else { return nil }
            out.append(s)
        }
        return out
    }

    public struct Recommendation: Equatable, Sendable {
        /// Signed slider level: +n favours player A (the first rating), −n player B, 0 = fair.
        public var level: Int
        /// A's per-game win chance with fair dice (from the Elo gap).
        public var gameWinChanceA: Double
        /// A's per-game win chance with the recommended slider (log-odds model).
        public var adjustedGameWinChanceA: Double
    }

    /// The slider level that best cancels the gap `eloDiff` = rating(A) − rating(B), given the
    /// variant's measured `levelLogOdds` (`[0, s1, …, s4]`, increasing). `gamesToWin` > 1:
    /// the ratings are per best-of-(2k−1) match.
    public static func recommend(eloDiff: Double, levelLogOdds: [Double],
                                 gamesToWin: Int = 1) -> Recommendation {
        let pA = gameWinChance(matchWinChance: winChance(eloDiff: eloDiff), gamesToWin: gamesToWin)
        let q = min(max(pA, 1e-12), 1 - 1e-12)
        let logitA = log(q / (1 - q))
        let gap = abs(logitA)
        var best = 0
        for l in levelLogOdds.indices where abs(gap - levelLogOdds[l]) < abs(gap - levelLogOdds[best]) - 1e-12 {
            best = l
        }
        let towardsA = logitA < 0  // A is the weaker player: the slider favours A
        let adjusted = logitA + (towardsA ? 1 : -1) * levelLogOdds[best]
        return Recommendation(level: best == 0 ? 0 : (towardsA ? best : -best),
                              gameWinChanceA: pA,
                              adjustedGameWinChanceA: 1 / (1 + exp(-adjusted)))
    }

    /// The online game's "Fair game" note (#282): the shared slider level, seen from the local
    /// player's side (+ favours me, − the opponent), that best evens out the two ratings for
    /// this match (`recommend` with `eloDiff` = mine − theirs and the match's `gamesToWin`).
    /// `nil` = no note: a rating is missing or provisional (not reliable yet), the variant's
    /// slider is not measured, the ratings are close enough that the best level is 0, or the
    /// slider already shows that level. When to ask (before the match's first roll, the dice
    /// changeable) is `OnlineMatchController.fairDiceSuggestion`'s part.
    public static func fairDiceSuggestion(mine: ServerAPI.Rating?, opponent: ServerAPI.Rating?,
                                          levelLogOdds: [Double]?, gamesToWin: Int,
                                          currentLevelTowardsMe: Int) -> Int? {
        guard let mine, let opponent, !mine.provisional, !opponent.provisional,
              let levelLogOdds else { return nil }
        let level = recommend(eloDiff: Double(mine.value - opponent.value), levelLogOdds: levelLogOdds,
                              gamesToWin: gamesToWin).level
        guard level != 0, level != currentLevelTowardsMe else { return nil }
        return level
    }
}
