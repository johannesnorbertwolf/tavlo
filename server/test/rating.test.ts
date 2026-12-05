// #281 Elo: the math, when a match counts, exactly-once updates, deletion, and where the
// rating shows (account, people, search, lobby, snapshot). #282: weighted-dice matches are
// rated too, with a dice-adjusted expectation.
import { env } from "cloudflare:workers";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  Account,
  DiceHandicap,
  MatchListResponse,
  MatchSnapshot,
  PeopleResponse,
  PlayerSearchResponse,
  RollRecord,
} from "../src/api";
import { SLIDER_LOG_ODDS } from "../src/elo-handicap";
import {
  applyMatchRating,
  computeMatchRating,
  diceAdjustedExpectation,
  eloExpected,
  kFactor,
  ratingDelta,
  ratingOf,
} from "../src/rating";
import { call, ok, payload, type Player, player } from "./lobby-helpers";

beforeEach(() => {
  vi.spyOn(console, "log").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
});
afterEach(() => vi.restoreAllMocks());

describe("rating math", () => {
  it("expected score, K and whole-number deltas", () => {
    expect(eloExpected(1500, 1500)).toBe(0.5);
    expect(eloExpected(1600, 1400)).toBeCloseTo(0.7597, 4);
    expect(eloExpected(1400, 1600) + eloExpected(1600, 1400)).toBeCloseTo(1, 10);
    expect([kFactor(0), kFactor(9), kFactor(10), kFactor(500)]).toEqual([40, 40, 20, 20]);
    expect(ratingDelta(0, 1, 0.5)).toBe(20);
    expect(ratingDelta(10, 1, 0.5)).toBe(10);
    expect(ratingDelta(10, 0, eloExpected(1400, 1600))).toBe(-5);
    expect(ratingDelta(10, 0.5, 0.5)).toBe(0);
  });

  it("provisional for the first 10 rated matches", () => {
    expect(ratingOf(null, null)).toEqual({ value: 1500, provisional: true, ratedMatches: 0 });
    expect(ratingOf(1612, 9).provisional).toBe(true);
    expect(ratingOf(1612, 10).provisional).toBe(false);
  });

  it("each side uses its own K; the expectation is replaceable (#282)", () => {
    const rows = [
      { rating: 1500, ratedMatches: 2 },
      { rating: 1500, ratedMatches: 30 },
    ];
    const sides: [{ accountID: string; score: number }, { accountID: string; score: number }] = [
      { accountID: "a", score: 1 },
      { accountID: "b", score: 0 },
    ];
    expect(computeMatchRating(rows, sides).map((r) => r.delta)).toEqual([20, -10]);
    // A handicap-adjusted expectation: A was expected to win 75 %.
    expect(computeMatchRating(rows, sides, () => 0.75).map((r) => r.delta)).toEqual([10, -5]);
  });

  it("the dice-adjusted expectation (#282)", () => {
    const logistic = (x: number) => 1 / (1 + Math.exp(-x));
    // No shift = plain Elo, the very same function, for every match length.
    for (const k of [1, 2, 3]) expect(diceAdjustedExpectation(0, k)).toBe(eloExpected);
    // One game, equal ratings: the dice's shift alone.
    expect(diceAdjustedExpectation(0.6, 1)(1500, 1500)).toBeCloseTo(logistic(0.6), 12);
    expect(diceAdjustedExpectation(-0.6, 1)(1500, 1500)).toBeCloseTo(logistic(-0.6), 12);
    // One game: the Elo log-odds and the shift add.
    const eloLogit = (200 * Math.LN10) / 400;
    expect(diceAdjustedExpectation(-0.5, 1)(1700, 1500)).toBeCloseTo(logistic(eloLogit - 0.5), 12);
    // A shift that matches the per-game gap cancels it: 50 % per game, so 50 % for the match.
    expect(diceAdjustedExpectation(-eloLogit, 1)(1700, 1500)).toBeCloseTo(0.5, 9);
    // First to 2: the per-game chance is shifted, then turned back into a match chance.
    const p = logistic(0.6);
    expect(diceAdjustedExpectation(0.6, 2)(1500, 1500)).toBeCloseTo(p * p * (1 + 2 * (1 - p)), 9);
    // Consistent from both sides: B's view of the same match is 1 − A's.
    expect(diceAdjustedExpectation(0.4, 2)(1450, 1600) + diceAdjustedExpectation(-0.4, 2)(1600, 1450)).toBeCloseTo(1, 9);
  });
});

// ── Through the server ──────────────────────────────────────────────────────────

/** 21 one-ply values in [0, 1]: the server needs them for a weighted roll (ignored when fair). */
const VALUES = Array.from({ length: 21 }, (_, i) => (i % 7) / 7);
const roll = async (p: Player, id: string, plyIndex: number) =>
  ok(await call("POST", `/v1/matches/${id}/roll`, { gameIndex: 0, plyIndex, rollValues: VALUES }, p.token), RollRecord);
const write = (p: Player, id: string, op: string, baseRevision: number, data: string, extra = {}) =>
  call("POST", `/v1/matches/${id}/${op}`, { baseRevision, data, ...extra }, p.token);
const account = async (p: Player) => ok(await call("GET", "/v1/account", undefined, p.token), Account);
const ratingRow = (id: string) =>
  env.DB.prepare("SELECT rating, rated_matches FROM accounts WHERE id = ?").bind(id).first<{ rating: number; rated_matches: number }>();
const ratingRows = (matchID: string) =>
  env.DB.prepare("SELECT account_id, delta FROM match_ratings WHERE match_id = ? ORDER BY account_id").bind(matchID).all();
/** Each player's stored `dice_shift` (#282), in the order given. */
const diceShifts = async (matchID: string, ...ps: Player[]) => {
  const { results } = await env.DB.prepare("SELECT account_id, dice_shift FROM match_ratings WHERE match_id = ?")
    .bind(matchID)
    .all<{ account_id: string; dice_shift: number | null }>();
  return ps.map((p) => results.find((r) => r.account_id === p.id)?.dice_shift);
};
/** Moves the shared slider (signed vs White = Alex); either player may. */
const slide = async (p: Player, id: string, whiteLevel: number) => {
  const now = await ok(await call("GET", `/v1/matches/${id}`, undefined, p.token), MatchSnapshot);
  return ok(await call("POST", `/v1/matches/${id}/dice`, { whiteLevel, baseRev: now.diceHandicap.rev }, p.token), DiceHandicap);
};

/** Alex (White) challenges Sam, who accepts. */
async function started(variant = "portes") {
  const a = await player("Alex");
  const b = await player("Sam");
  const snap = await ok(await call("POST", "/v1/matches", { variant, targetWins: 1, opponentID: b.id }, a.token), MatchSnapshot, 201);
  await ok(await call("POST", `/v1/matches/${snap.matchID}/accept`, undefined, b.token), MatchSnapshot);
  return { a, b, id: snap.matchID, snap };
}

/** Both sides move once (A, B); A holds the turn at revision 2 with these plies. */
async function bothMoved(a: Player, b: Player, id: string): Promise<[number, number][]> {
  const r0 = await roll(a, id, 0);
  await ok(await write(a, id, "end-turn", 0, payload([[[r0.die1, r0.die2]]])), MatchSnapshot);
  const r1 = await roll(b, id, 1);
  const plies: [number, number][] = [[r0.die1, r0.die2], [r1.die1, r1.die2]];
  await ok(await write(b, id, "end-turn", 1, payload([plies])), MatchSnapshot);
  return plies;
}

async function finish(a: Player, b: Player, id: string, outcome: "won" | "lost" | "tied" = "won") {
  const plies = await bothMoved(a, b, id);
  const r2 = await roll(a, id, 2);
  plies.push([r2.die1, r2.die2]);
  const body = { baseRevision: 2, data: payload([plies]), outcome };
  const res = await call("POST", `/v1/matches/${id}/end-match`, body, a.token);
  return { snap: await ok(res, MatchSnapshot), body };
}

describe("rated matches", () => {
  it("a finished match moves both ratings once and shows the change", async () => {
    const { a, b, id, snap } = await started();
    // The seats carry the rating each player joined with.
    expect(snap.participants.map((p) => p.rating)).toEqual([
      { value: 1500, provisional: true, ratedMatches: 0 },
      { value: 1500, provisional: true, ratedMatches: 0 },
    ]);
    const { snap: done, body } = await finish(a, b, id);
    expect(done.rated).toBe(true);
    expect(done.participants.map((p) => p.ratingChange)).toEqual([
      { before: 1500, after: 1520, delta: 20 },
      { before: 1500, after: 1480, delta: -20 },
    ]);
    expect((await account(a)).rating).toEqual({ value: 1520, provisional: true, ratedMatches: 1 });
    expect((await account(b)).rating).toEqual({ value: 1480, provisional: true, ratedMatches: 1 });
    const stats = await env.DB.prepare("SELECT variant, rated_matches FROM account_variant_stats WHERE account_id = ?")
      .bind(a.id)
      .all();
    expect(stats.results).toEqual([{ variant: "portes", rated_matches: 1 }]);

    // The lost-reply retry answers the same snapshot and changes nothing.
    const again = await ok(await call("POST", `/v1/matches/${id}/end-match`, body, a.token), MatchSnapshot);
    expect(again.participants[0]!.ratingChange).toEqual({ before: 1500, after: 1520, delta: 20 });
    // Replaying the D1 update (twice at once, too) returns the stored result.
    const input = {
      matchID: id,
      variant: "portes" as const,
      sides: [
        { accountID: a.id, score: 1 },
        { accountID: b.id, score: 0 },
      ] as [{ accountID: string; score: number }, { accountID: string; score: number }],
      now: Date.now(),
    };
    const replays = await Promise.all([applyMatchRating(env.DB, input), applyMatchRating(env.DB, input)]);
    for (const r of replays) expect(r!.map((x) => x.after)).toEqual([1520, 1480]);
    expect(await ratingRow(a.id)).toEqual({ rating: 1520, rated_matches: 1 });
    expect((await ratingRows(id)).results).toHaveLength(2);
  });

  it("concurrent first applies of one match count once", async () => {
    const a = await player("Alex");
    const b = await player("Sam");
    const input = {
      matchID: `m_race${Date.now()}`,
      variant: "fevga" as const,
      sides: [
        { accountID: a.id, score: 0 },
        { accountID: b.id, score: 1 },
      ] as [{ accountID: string; score: number }, { accountID: string; score: number }],
      now: Date.now(),
    };
    await Promise.all([1, 2, 3].map(() => applyMatchRating(env.DB, input)));
    expect(await ratingRow(a.id)).toEqual({ rating: 1480, rated_matches: 1 });
    expect(await ratingRow(b.id)).toEqual({ rating: 1520, rated_matches: 1 });
  });

  it("a draw is half a point each", async () => {
    const { a, b, id } = await started();
    const { snap } = await finish(a, b, id, "tied");
    expect(snap.participants.map((p) => p.ratingChange?.delta)).toEqual([0, 0]);
    expect((await account(a)).rating?.ratedMatches).toBe(1);
  });

  it("a quit after both moved is a loss for the quitter", async () => {
    const { a, b, id } = await started();
    await bothMoved(a, b, id);
    const q = await ok(await call("POST", `/v1/matches/${id}/quit`, { inTurn: false }, b.token), MatchSnapshot);
    expect(q.rated).toBe(true);
    expect(q.participants.map((p) => p.ratingChange?.delta)).toEqual([20, -20]);
  });

  it("ratings show in the people list, search and lobby", async () => {
    const { a, b, id } = await started();
    await finish(a, b, id);
    const people = await ok(await call("GET", "/v1/people", undefined, a.token), PeopleResponse);
    expect(people.people.find((p) => p.playerID === b.id)?.rating?.value).toBe(1480);
    const key = `sam${Date.now() % 1e9}`;
    await env.DB.prepare("UPDATE accounts SET name_key = ? WHERE id = ?").bind(key, b.id).run();
    const found = await ok(await call("GET", `/v1/players?q=${key}`, undefined, a.token), PlayerSearchResponse);
    expect(found.players.find((p) => p.playerID === b.id)?.rating).toEqual({ value: 1480, provisional: true, ratedMatches: 1 });
    const lobby = await ok(await call("GET", "/v1/matches?state=ended", undefined, a.token), MatchListResponse);
    expect(lobby.matches.find((m) => m.matchID === id)?.opponent.rating?.value).toBe(1480);
  });
});

describe("weighted-dice matches (#282)", () => {
  /** Deltas of 1500 vs 1500 (both provisional, K 40) with A's dice shift, one game. */
  const deltas = (shiftA: number, scoreA: number) =>
    computeMatchRating(
      [
        { rating: 1500, ratedMatches: 0 },
        { rating: 1500, ratedMatches: 0 },
      ],
      [
        { accountID: "a", score: scoreA },
        { accountID: "b", score: 1 - scoreA },
      ],
      diceAdjustedExpectation(shiftA, 1),
    ).map((r) => r.delta);
  const portes = SLIDER_LOG_ODDS.portes!;

  it("are rated: the favoured winner gains less, the unfavoured loser loses less", async () => {
    const { a, b, id } = await started();
    await slide(b, id, 3); // Sam gives Alex (White) level 3 for the whole match
    const { snap } = await finish(a, b, id);
    expect(snap.rated).toBe(true);
    const expected = deltas(portes[3]!, 1);
    expect(snap.participants.map((p) => p.ratingChange?.delta)).toEqual(expected);
    expect(expected[0]).toBeGreaterThan(0);
    expect(expected[0]).toBeLessThan(20); // fair dice: +20
    expect(expected[1]).toBeGreaterThan(-20); // fair dice: −20
    expect((await account(a)).rating).toEqual({ value: 1500 + expected[0]!, provisional: true, ratedMatches: 1 });
    // dice_shift is stored per player, from that player's side.
    const [sa, sb] = await diceShifts(id, a, b);
    expect(sa).toBeCloseTo(portes[3]!, 9);
    expect(sb).toBeCloseTo(-portes[3]!, 9);
  });

  it("the unfavoured winner gains more, the favoured loser loses more", async () => {
    const { a, b, id } = await started();
    await slide(a, id, -2); // Alex gives Sam (Black) level 2… and still wins
    const { snap } = await finish(a, b, id);
    const expected = deltas(-portes[2]!, 1);
    expect(snap.participants.map((p) => p.ratingChange?.delta)).toEqual(expected);
    expect(expected[0]).toBeGreaterThan(20);
    expect(expected[1]).toBeLessThan(-20);
    const [sa, sb] = await diceShifts(id, a, b);
    expect(sa).toBeCloseTo(-portes[2]!, 9);
    expect(sb).toBeCloseTo(portes[2]!, 9);
  });

  it("a slider moved mid-match counts per played roll", async () => {
    const { a, b, id } = await started();
    await slide(b, id, 4); // Alex's first roll: level 4 for White
    const r0 = await roll(a, id, 0);
    expect(r0.weighted).toBe(4);
    await ok(await write(a, id, "end-turn", 0, payload([[[r0.die1, r0.die2]]])), MatchSnapshot);
    await slide(b, id, 0); // Sam's roll: fair
    const r1 = await roll(b, id, 1);
    expect(r1.weighted ?? 0).toBe(0);
    const plies: [number, number][] = [[r0.die1, r0.die2], [r1.die1, r1.die2]];
    await ok(await write(b, id, "end-turn", 1, payload([plies])), MatchSnapshot);
    await slide(a, id, -1); // Alex's last roll: level 1 for Black
    const r2 = await roll(a, id, 2);
    expect(r2.weighted).toBe(-1);
    plies.push([r2.die1, r2.die2]);
    const body = { baseRevision: 2, data: payload([plies]), outcome: "won" };
    const snap = await ok(await call("POST", `/v1/matches/${id}/end-match`, body, a.token), MatchSnapshot);
    const shift = (portes[4]! + 0 - portes[1]!) / 3;
    expect(snap.rated).toBe(true);
    expect(snap.participants.map((p) => p.ratingChange?.delta)).toEqual(deltas(shift, 1));
    const [sa, sb] = await diceShifts(id, a, b);
    expect(sa).toBeCloseTo(shift, 9);
    expect(sb).toBeCloseTo(-shift, 9);
  });

  it("a weighted roll that was never played doesn't count", async () => {
    const { a, b, id } = await started();
    await bothMoved(a, b, id); // two fair rolls, played
    await slide(b, id, 4);
    expect((await roll(a, id, 2)).weighted).toBe(4); // drawn, never in the payload
    const q = await ok(await call("POST", `/v1/matches/${id}/quit`, { inTurn: false }, b.token), MatchSnapshot);
    expect(q.rated).toBe(true);
    expect(q.participants.map((p) => p.ratingChange?.delta)).toEqual([20, -20]);
    expect(await diceShifts(id, a, b)).toEqual([null, null]);
  });

  it("moved but back at fair before any roll: exactly the fair numbers", async () => {
    const { a, b, id } = await started();
    await slide(b, id, 1);
    await slide(b, id, 0);
    const { snap } = await finish(a, b, id);
    expect(snap.rated).toBe(true);
    expect(snap.participants.map((p) => p.ratingChange)).toEqual([
      { before: 1500, after: 1520, delta: 20 },
      { before: 1500, after: 1480, delta: -20 },
    ]);
    expect(await diceShifts(id, a, b)).toEqual([null, null]);
  });
});

describe("unrated matches", () => {
  const unchanged = async (...ps: Player[]) => {
    for (const p of ps) expect(await ratingRow(p.id)).toEqual({ rating: 1500, rated_matches: 0 });
  };

  it("a quit before both sides moved", async () => {
    const first = await started();
    // Nobody moved: Sam quits at once.
    const q1 = await ok(await call("POST", `/v1/matches/${first.id}/quit`, { inTurn: false }, first.b.token), MatchSnapshot);
    expect(q1.rated).toBe(false);
    // Only Alex moved: Sam quits on their first turn.
    const { a, b, id } = await started();
    const r0 = await roll(a, id, 0);
    await ok(await write(a, id, "end-turn", 0, payload([[[r0.die1, r0.die2]]])), MatchSnapshot);
    const q2 = await ok(
      await call("POST", `/v1/matches/${id}/quit`, { inTurn: true, baseRevision: 1, data: payload([[[r0.die1, r0.die2]]]) }, b.token),
      MatchSnapshot,
    );
    expect(q2.rated).toBe(false);
    await unchanged(first.a, first.b, a, b);
  });

  it("a declined challenge", async () => {
    const a = await player("Alex");
    const b = await player("Sam");
    const snap = await ok(await call("POST", "/v1/matches", { variant: "fevga", targetWins: 1, opponentID: b.id }, a.token), MatchSnapshot, 201);
    expect((await call("POST", `/v1/matches/${snap.matchID}/decline`, undefined, b.token)).status).toBeLessThan(300);
    const after = await ok(await call("GET", `/v1/matches/${snap.matchID}`, undefined, a.token), MatchSnapshot);
    expect(after).toMatchObject({ isEnded: true, rated: false });
    await unchanged(a, b);
  });

  it("a match ended by an account deletion; the deleted player's rows go too", async () => {
    const { a, b, id } = await started();
    await bothMoved(a, b, id);
    expect((await call("DELETE", "/v1/account", undefined, b.token)).status).toBe(204);
    const after = await ok(await call("GET", `/v1/matches/${id}`, undefined, a.token), MatchSnapshot);
    expect(after).toMatchObject({ isEnded: true, rated: false });
    await unchanged(a);

    // A rated match, then a deletion: the survivor keeps their rating, the other's rows go.
    const second = await started();
    await finish(second.a, second.b, second.id);
    expect((await call("DELETE", "/v1/account", undefined, second.b.token)).status).toBe(204);
    expect(await ratingRow(second.a.id)).toEqual({ rating: 1520, rated_matches: 1 });
    const rows = await ratingRows(second.id);
    expect(rows.results).toEqual([{ account_id: second.a.id, delta: 20 }]);
  });
});
