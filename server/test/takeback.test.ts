// Take back (#317): the last mover asks, the opponent accepts or declines; the server
// rewinds the last ply + the turn atomically and keeps the roll row (same dice).
import { exports } from "cloudflare:workers";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError, AuthSession, MatchSnapshot, RollRecord } from "../src/api";
import { rewindLastPly } from "../src/payload";
import { markNameChosen } from "./lobby-helpers";

const BASE = "https://server.test";
const octet = () => Math.floor(Math.random() * 250);
let seq = 0;

beforeEach(() => {
  vi.spyOn(console, "log").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
});
afterEach(() => vi.restoreAllMocks());

const CAPABLE = { "x-tavtav-features": "takeback" };

function call(method: string, path: string, body?: unknown, token?: string, headers: Record<string, string> = {}) {
  const h: Record<string, string> = { "cf-connecting-ip": `10.${octet()}.${octet()}.${octet()}`, ...headers };
  if (body !== undefined) h["content-type"] = "application/json";
  if (token) h.authorization = `Bearer ${token}`;
  return exports.default.fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function ok<T>(res: Response, schema: { parse: (v: unknown) => T }, status = 200): Promise<T> {
  const body = await res.json();
  expect(res.status, JSON.stringify(body)).toBe(status);
  return schema.parse(body);
}

async function fails(res: Response, status: number, code: string) {
  const body = ApiError.parse(await res.json()).error;
  expect({ status: res.status, code: body.code }).toEqual({ status, code });
}

interface Player {
  id: string;
  token: string;
}

async function player(name: string): Promise<Player> {
  const s = await ok(await call("POST", "/v1/auth/dev", { subject: `t${Date.now()}-${seq++}`, displayName: name }), AuthSession);
  await markNameChosen(s.account.id);
  return { id: s.account.id, token: s.accessToken };
}

const b64 = (value: unknown) => btoa(String.fromCharCode(...new TextEncoder().encode(JSON.stringify(value))));
const decode = (data: string) => JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(data), (c) => c.charCodeAt(0))));

function payload(games: [number, number][][], extra: Record<string, unknown> = {}, gameExtra: Record<string, unknown>[] = []): string {
  return b64({
    schemaVersion: 2,
    targetWins: 2,
    startingPlayer: "W",
    colorByPlayerID: {},
    variant: "plakoto",
    games: games.map((plies, i) => ({
      plies: plies.map(([die1, die2]) => ({ die1, die2, halfMoves: [[1, 2]] })),
      ...(gameExtra[i] ?? {}),
    })),
    ...extra,
  });
}

const roll = async (p: Player, id: string, gameIndex: number, plyIndex: number) =>
  ok(await call("POST", `/v1/matches/${id}/roll`, { gameIndex, plyIndex }, p.token), RollRecord);
const load = async (p: Player, id: string, headers: Record<string, string> = CAPABLE) =>
  ok(await call("GET", `/v1/matches/${id}`, undefined, p.token, headers), MatchSnapshot);
const takeback = (p: Player, id: string, action: string, headers: Record<string, string> = CAPABLE) =>
  call("POST", `/v1/matches/${id}/takeback`, { action }, p.token, headers);

/** A (White) rolled and ended its first turn; B's app has said it can answer take-backs. */
async function afterFirstMove(opts: { bCapable?: boolean } = {}) {
  const a = await player("Alex");
  const b = await player("Sam");
  const snap = await ok(
    await call("POST", "/v1/matches", { variant: "plakoto", targetWins: 2, opponentID: b.id }, a.token),
    MatchSnapshot,
    201,
  );
  const id = snap.matchID;
  await ok(await call("POST", `/v1/matches/${id}/accept`, undefined, b.token), MatchSnapshot);
  const first = await roll(a, id, 0, 0);
  const data = payload([[[first.die1, first.die2]]]);
  const s = await ok(await call("POST", `/v1/matches/${id}/end-turn`, { baseRevision: 0, data }, a.token, CAPABLE), MatchSnapshot);
  await load(b, id, opts.bCapable === false ? {} : CAPABLE);
  return { a, b, id, first, data, revision: s.revision };
}

describe("take back (#317)", () => {
  it("ask, accept: the ply, the turn and the revision go back, the dice stay", async () => {
    const { a, b, id, first, revision } = await afterFirstMove();
    expect((await load(a, id)).takeback).toEqual({ state: "available", done: 0 });
    expect((await load(b, id)).takeback).toEqual({ state: "none", done: 0 });

    expect((await ok(await takeback(a, id, "ask"), MatchSnapshot)).takeback).toEqual({ state: "asked", done: 0 });
    expect((await load(b, id)).takeback).toEqual({ state: "incoming", done: 0 });

    const after = await ok(await takeback(b, id, "accept"), MatchSnapshot);
    expect(after.currentPlayerID).toBe(a.id);
    expect(after.revision).toBe(revision + 1);
    expect(after.takeback).toEqual({ state: "none", done: 1 });
    expect(decode(after.data!).games[0].plies).toEqual([]);
    expect(decode(after.data!).schemaVersion).toBe(2);
    expect(await load(a, id)).toMatchObject({ currentPlayerID: a.id, revision: revision + 1 });

    // The same dice come back for the ply, and the replayed turn goes through.
    const again = await roll(a, id, 0, 0);
    expect([again.die1, again.die2]).toEqual([first.die1, first.die2]);
    await ok(
      await call("POST", `/v1/matches/${id}/end-turn`, { baseRevision: after.revision, data: payload([[[first.die1, first.die2]]]) }, a.token),
      MatchSnapshot,
    );
  });

  it("decline leaves the game as it was, and the ply cannot be asked again", async () => {
    const { a, b, id, revision } = await afterFirstMove();
    await ok(await takeback(a, id, "ask"), MatchSnapshot);
    const declined = await ok(await takeback(b, id, "decline"), MatchSnapshot);
    expect(declined).toMatchObject({ currentPlayerID: b.id, revision, takeback: { state: "none", done: 0 } });
    expect((await load(a, id)).takeback).toEqual({ state: "declined", done: 0 });
    await fails(await takeback(a, id, "ask"), 409, "takeback_unavailable");
    await fails(await takeback(b, id, "accept"), 409, "takeback_unavailable");
    // The opponent plays on: the declined state is gone for the next ply.
    await roll(b, id, 0, 1);
    expect((await load(a, id)).takeback?.state).toBe("none");
  });

  it("lapses once the opponent has rolled", async () => {
    const { a, b, id } = await afterFirstMove();
    await ok(await takeback(a, id, "ask"), MatchSnapshot);
    await roll(b, id, 0, 1);
    expect((await load(a, id)).takeback?.state).toBe("none");
    expect((await load(b, id)).takeback?.state).toBe("none");
    await fails(await takeback(b, id, "accept"), 409, "takeback_unavailable");
    await fails(await takeback(a, id, "ask"), 409, "takeback_unavailable");
  });

  it("allows one pending request; only the last mover can ask", async () => {
    const { a, b, id } = await afterFirstMove();
    await fails(await takeback(b, id, "ask"), 409, "takeback_unavailable");
    await ok(await takeback(a, id, "ask"), MatchSnapshot);
    // The same ask again is the same pending request, not a second one.
    expect((await ok(await takeback(a, id, "ask"), MatchSnapshot)).takeback?.state).toBe("asked");
    // The asker cannot answer its own request.
    await fails(await takeback(a, id, "accept"), 409, "takeback_unavailable");
    await fails(await takeback(b, id, "ask"), 409, "takeback_unavailable");
    const stranger = await player("Eve");
    await fails(await takeback(stranger, id, "ask"), 403, "forbidden");
  });

  it("is not offered when the opponent's app cannot answer (older build)", async () => {
    const { a, id } = await afterFirstMove({ bCapable: false });
    expect((await load(a, id)).takeback).toEqual({ state: "none", done: 0 });
    await fails(await takeback(a, id, "ask"), 409, "takeback_unavailable");
  });

  it("never rewinds a finished game or a game without plies", async () => {
    expect(rewindLastPly(null)).toBeNull();
    expect(rewindLastPly(payload([[]]))).toBeNull();
    expect(rewindLastPly(payload([[[3, 1]]], {}, [{ winnerRaw: "W" }]))).toBeNull();
    expect(rewindLastPly(payload([[[3, 1]]], {}, [{ drawn: true }]))).toBeNull();
    const r = rewindLastPly(payload([[[3, 1], [4, 2]]], { liveTurn: { seq: 1 } }))!;
    expect(r).toMatchObject({ gameIndex: 0, plyIndex: 1 });
    expect(decode(r.data).liveTurn).toBeUndefined();
    expect(decode(r.data).games[0].plies).toHaveLength(1);
  });
});
