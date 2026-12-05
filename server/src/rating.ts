// #281 Elo: one overall rating per account (all variants together), REFERENCE.md "Ratings".
// The math is pure (tested in test/rating.test.ts); `applyMatchRating` writes one match's
// result to D1 exactly once (one batch = one transaction, guarded so a replay or a race
// never applies it twice). The MatchRoom decides whether a match is rated and calls it.

import type { Rating, VariantID } from "./api";
import { eloWinChance, gameWinChance, matchWinChance } from "./elo-handicap";

export const RATING_START = 1500;
/** Rated matches before a rating stops being provisional ("1500?"). */
export const PROVISIONAL_MATCHES = 10;
export const K_PROVISIONAL = 40;
export const K_ESTABLISHED = 20;

/** Elo expectation of a player rated `ra` against `rb` (0…1). */
export function eloExpected(ra: number, rb: number): number {
  return 1 / (1 + 10 ** ((rb - ra) / 400));
}

export function kFactor(ratedMatches: number): number {
  return ratedMatches < PROVISIONAL_MATCHES ? K_PROVISIONAL : K_ESTABLISHED;
}

/** Whole-number change for one player: round(K · (score − expected)). */
export function ratingDelta(ratedMatches: number, score: number, expected: number): number {
  return Math.round(kFactor(ratedMatches) * (score - expected));
}

/** The wire form from the two account columns. */
export function ratingOf(rating: number | null | undefined, ratedMatches: number | null | undefined): Rating {
  const n = ratedMatches ?? 0;
  return { value: rating ?? RATING_START, provisional: n < PROVISIONAL_MATCHES, ratedMatches: n };
}

export interface RatedSide {
  accountID: string;
  /** 1 win, 0 loss, 0.5 draw; the two scores add up to 1. */
  score: number;
}

export interface SideResult {
  accountID: string;
  before: number;
  after: number;
  delta: number;
  ratedMatchesBefore: number;
}

/**
 * The expectation used for a match: `(ra, rb) → E_a` (E_b = 1 − E_a). Plain Elo for fair
 * dice; #282 passes `diceAdjustedExpectation` for a match played with the weighted-dice slider.
 */
export type Expectation = (ra: number, rb: number) => number;

/**
 * #282: the expectation of a match played with the weighted-dice slider. `shiftA` = the dice's
 * average per-game log-odds shift in side A's favour (measured per level and variant,
 * `slider-calibration.json`); `gamesToWin` = the match length (Elo rates once per match). The
 * Elo gap gives A's match chance → per-game chance; the dice move that in log-odds; back to a
 * match chance. No shift = plain Elo, exactly.
 */
export function diceAdjustedExpectation(shiftA: number, gamesToWin: number): Expectation {
  if (!shiftA) return eloExpected;
  return (ra, rb) => {
    const p = gameWinChance(eloWinChance(ra - rb), gamesToWin);
    const q = Math.min(Math.max(p, 1e-9), 1 - 1e-9);
    const adjusted = 1 / (1 + Math.exp(-(Math.log(q / (1 - q)) + shiftA)));
    return matchWinChance(adjusted, gamesToWin);
  };
}

export interface MatchRatingInput {
  matchID: string;
  variant: VariantID;
  sides: [RatedSide, RatedSide];
  now: number;
  expected?: Expectation;
  /** #282: the dice's per-game log-odds shift in side A's favour (stored per player). */
  diceShift?: number;
}

/** Both sides' results from the two rows read before the update. */
export function computeMatchRating(
  rows: { rating: number; ratedMatches: number }[],
  sides: [RatedSide, RatedSide],
  expected: Expectation = eloExpected,
): SideResult[] {
  const ea = expected(rows[0]!.rating, rows[1]!.rating);
  return sides.map((s, i) => {
    const row = rows[i]!;
    const delta = ratingDelta(row.ratedMatches, s.score, i === 0 ? ea : 1 - ea);
    return {
      accountID: s.accountID,
      before: row.rating,
      after: row.rating + delta,
      delta,
      ratedMatchesBefore: row.ratedMatches,
    };
  });
}

interface StoredRow {
  account_id: string;
  rating_before: number;
  rating_after: number;
  delta: number;
  rated_matches_before: number;
}

const ATTEMPTS = 4;

/**
 * Applies the match's result once. Returns both sides' results (the stored ones if the
 * match was rated before), or null when an account is gone (the match stays unrated).
 *
 * One D1 batch (a transaction): insert side A's `match_ratings` row only if the match has
 * none yet and both accounts still hold the values read; every later statement runs only
 * if that row (with this attempt's nonce) exists. A lost race re-reads and tries again.
 */
export async function applyMatchRating(db: D1Database, input: MatchRatingInput): Promise<SideResult[] | null> {
  const [a, b] = input.sides;
  for (let attempt = 0; attempt < ATTEMPTS; attempt++) {
    const stored = await storedResult(db, input.matchID, [a.accountID, b.accountID]);
    if (stored) return stored;
    const { results } = await db
      .prepare("SELECT id, rating, rated_matches FROM accounts WHERE id IN (?, ?)")
      .bind(a.accountID, b.accountID)
      .all<{ id: string; rating: number; rated_matches: number }>();
    const rowA = results.find((r) => r.id === a.accountID);
    const rowB = results.find((r) => r.id === b.accountID);
    if (!rowA || !rowB) return null;
    const rows = [rowA, rowB].map((r) => ({ rating: r.rating, ratedMatches: r.rated_matches }));
    const out = computeMatchRating(rows, input.sides, input.expected);
    const nonce = crypto.randomUUID();
    const applied = "EXISTS (SELECT 1 FROM match_ratings WHERE match_id = ? AND nonce = ?)";
    const insert =
      "INSERT INTO match_ratings (match_id, account_id, opponent_id, variant, score, rating_before, rating_after, " +
      "delta, rated_matches_before, nonce, created_at, dice_shift) SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? ";
    const shift = input.diceShift ?? 0;
    const row = (i: number) => {
      const r = out[i]!;
      const other = out[1 - i]!;
      return [input.matchID, r.accountID, other.accountID, input.variant, input.sides[i]!.score, r.before, r.after,
        r.delta, r.ratedMatchesBefore, nonce, input.now, shift ? (i === 0 ? shift : -shift) : null];
    };
    const unchanged = "(SELECT rating = ? AND rated_matches = ? FROM accounts WHERE id = ?)";
    const statements = [
      db
        .prepare(`${insert}WHERE NOT EXISTS (SELECT 1 FROM match_ratings WHERE match_id = ?) AND ${unchanged} AND ${unchanged}`)
        .bind(...row(0), input.matchID, rowA.rating, rowA.rated_matches, a.accountID, rowB.rating, rowB.rated_matches, b.accountID),
      db.prepare(`${insert}WHERE ${applied}`).bind(...row(1), input.matchID, nonce),
      ...out.map((r) =>
        db
          .prepare(`UPDATE accounts SET rating = ?, rated_matches = rated_matches + 1 WHERE id = ? AND ${applied}`)
          .bind(r.after, r.accountID, input.matchID, nonce),
      ),
      ...out.map((r) =>
        db
          .prepare(
            "INSERT INTO account_variant_stats (account_id, variant, rated_matches) " +
              `SELECT ?, ?, 1 WHERE ${applied} ` +
              "ON CONFLICT (account_id, variant) DO UPDATE SET rated_matches = rated_matches + 1",
          )
          .bind(r.accountID, input.variant, input.matchID, nonce),
      ),
    ];
    const batch = await db.batch(statements);
    if ((batch[0]?.meta.changes ?? 0) === 1) return out;
  }
  throw new Error("rating: too many concurrent updates");
}

async function storedResult(db: D1Database, matchID: string, order: string[]): Promise<SideResult[] | null> {
  const { results } = await db
    .prepare("SELECT account_id, rating_before, rating_after, delta, rated_matches_before FROM match_ratings WHERE match_id = ?")
    .bind(matchID)
    .all<StoredRow>();
  if (results.length !== 2) return null;
  return order.map((id) => {
    const r = results.find((x) => x.account_id === id)!;
    return {
      accountID: id,
      before: r.rating_before,
      after: r.rating_after,
      delta: r.delta,
      ratedMatchesBefore: r.rated_matches_before,
    };
  });
}
