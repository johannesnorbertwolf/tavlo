// Elo ↔ the shared weighted-dice slider (#282): which slider level best cancels a rating gap.
// Pure functions; a port of the app's `EloHandicap` (ios/TavliEngine/.../EloHandicap.swift).
// **Keep in sync**: both are pinned to the Python reference cases in
// `test/data/elo-handicap-cases.json` (ios/scripts/make_slider_calibration.py).
//
// Elo: a player rated d above the opponent scores 1 / (1 + 10^(−d/400)) per rated unit (a
// match); in log-odds d·ln10/400. The slider was measured per game (gold self-play,
// scripts/slider_calibration.py): `slider-calibration.json` holds per variant the favoured
// side's log-odds shift per level, [0, s1, s2, s3, s4]. Levers add in log-odds, so the
// recommended level is the one whose shift is nearest the gap's per-game log-odds (ties → the
// lower level), always favouring the lower-rated player.

import calibration from "./slider-calibration.json";

export const SLIDER_LEVELS = 4;

/** Per variant id: the favoured side's measured log-odds shift per slider level, [0, s1..s4]. */
export const SLIDER_LOG_ODDS: Readonly<Record<string, readonly number[]>> = Object.fromEntries(
  Object.entries(calibration.variants).map(([id, v]) => [id, v.logOdds]),
);

/** Expected score of a player rated `eloDiff` above the opponent. */
export function eloWinChance(eloDiff: number): number {
  return 1 / (1 + 10 ** (-eloDiff / 400));
}

/** The same in log-odds: d · ln 10 / 400. */
export function eloLogOdds(eloDiff: number): number {
  return (eloDiff * Math.LN10) / 400;
}

/** Chance to win a first-to-`gamesToWin` match (no draws) with per-game win chance `p`. */
export function matchWinChance(p: number, gamesToWin: number): number {
  const k = Math.max(gamesToWin, 1);
  let total = 0;
  let binom = 1; // C(k−1+j, j)
  for (let j = 0; j < k; j++) {
    if (j > 0) binom *= (k - 1 + j) / j;
    total += binom * p ** k * (1 - p) ** j;
  }
  return total;
}

/** The per-game win chance whose first-to-`gamesToWin` match chance is `m` (bisection). */
export function gameWinChance(m: number, gamesToWin: number): number {
  if (gamesToWin <= 1) return m;
  let lo = 0;
  let hi = 1;
  for (let i = 0; i < 100; i++) {
    const mid = 0.5 * (lo + hi);
    if (matchWinChance(mid, gamesToWin) < m) lo = mid;
    else hi = mid;
  }
  return 0.5 * (lo + hi);
}

export interface SliderRecommendation {
  /** Signed slider level: +n favours player A (the first rating), −n player B, 0 = fair. */
  level: number;
  /** A's per-game win chance with fair dice (from the Elo gap). */
  gameWinChanceA: number;
  /** A's per-game win chance with the recommended slider (log-odds model). */
  adjustedGameWinChanceA: number;
}

/**
 * The slider level that best cancels `eloDiff` = rating(A) − rating(B), given the variant's
 * `levelLogOdds` ([0, s1..s4], increasing). `gamesToWin` > 1: ratings are per best-of-(2k−1).
 */
export function recommendSliderLevel(
  eloDiff: number,
  levelLogOdds: readonly number[],
  gamesToWin = 1,
): SliderRecommendation {
  const pA = gameWinChance(eloWinChance(eloDiff), gamesToWin);
  const q = Math.min(Math.max(pA, 1e-12), 1 - 1e-12);
  const logitA = Math.log(q / (1 - q));
  const gap = Math.abs(logitA);
  let best = 0;
  for (let l = 0; l < levelLogOdds.length; l++) {
    if (Math.abs(gap - levelLogOdds[l]!) < Math.abs(gap - levelLogOdds[best]!) - 1e-12) best = l;
  }
  const towardsA = logitA < 0; // A is the weaker player: the slider favours A
  const adjusted = logitA + (towardsA ? 1 : -1) * levelLogOdds[best]!;
  return {
    level: best === 0 ? 0 : towardsA ? best : -best,
    gameWinChanceA: pA,
    adjustedGameWinChanceA: 1 / (1 + Math.exp(-adjusted)),
  };
}

/** `recommendSliderLevel` with the measured table of `variant`; undefined when not measured. */
export function recommendForVariant(
  variant: string,
  eloDiff: number,
  gamesToWin = 1,
): SliderRecommendation | undefined {
  const table = SLIDER_LOG_ODDS[variant];
  return table ? recommendSliderLevel(eloDiff, table, gamesToWin) : undefined;
}
