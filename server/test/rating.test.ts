// #281 Elo: the math, when a match counts, exactly-once updates, deletion, and where the
// rating shows (account, people, search, lobby, snapshot).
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
import {
  applyMatchRating,
  computeMatchRating,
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
    // A handicap-adjusted expectation (later): A was expected to win 75 %.
    expect(computeMatchRating(rows, sides, () => 0.75).map((r) => r.delta)).toEqual([10, -5]);
  });
});

// ── Through the server ──────────────────────────────────────────────────────────

const roll = async (p: Player, id: string, plyIndex: number) =>
  ok(await call("POST", `/v1/matches/${id}/roll`, { gameIndex: 0, plyIndex }, p.token), RollRecord);
const write = (p: Player, id: string, op: string, baseRevision: number, data: string, extra = {}) =>
  call("POST", `/v1/matches/${id}/${op}`, { baseRevision, data, ...extra }, p.token);
const account = async (p: Player) => ok(await call("GET", "/v1/account", undefined, p.token), Account);
const ratingRow = (id: string) =>
  env.DB.prepare("SELECT rating, rated_matches FROM accounts WHERE id = ?").bind(id).first<{ rating: number; rated_matches: number }>();
const ratingRows = (matchID: string) =>
  env.DB.prepare("SELECT account_id, delta FROM match_ratings WHERE match_id = ? ORDER BY account_id").bind(matchID).all();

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

describe("unrated matches", () => {
  const unchanged = async (...ps: Player[]) => {
    for (const p of ps) expect(await ratingRow(p.id)).toEqual({ rating: 1500, rated_matches: 0 });
  };

  it("weighted dice at any point (even if set back to fair)", async () => {
    const { a, b, id } = await started();
    await ok(await call("POST", `/v1/matches/${id}/dice`, { whiteLevel: 1, baseRev: 0 }, b.token), DiceHandicap);
    await ok(await call("POST", `/v1/matches/${id}/dice`, { whiteLevel: 0, baseRev: 1 }, b.token), DiceHandicap);
    const { snap } = await finish(a, b, id);
    expect(snap.rated).toBe(false);
    expect(snap.participants.every((p) => p.ratingChange === undefined)).toBe(true);
    await unchanged(a, b);
  });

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
