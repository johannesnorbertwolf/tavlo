// MatchRoom: one Durable Object (SQLite storage backend) per online match, addressed by
// its match id (`MATCH_ROOM.getByName(matchID)`). The single writer for the match (#286,
// REFERENCE.md "Match operations", "Server dice", "WebSocket"): seats, turn holder, the
// opaque payload + its revision, the shared dice slider, the roll log, out-of-turn
// requests and the hibernatable sockets. Every state change is made synchronously
// (one SQLite transaction, so no other event interleaves), then the lobby index in D1
// is updated and the sockets are told.
//
// RPC methods return a `RoomResult` instead of throwing: exceptions lose their fields
// crossing the RPC boundary, so the Worker turns `{ok: false, error}` into the error
// response (`unwrapRoom` in matches.ts).

import { DurableObject } from "cloudflare:workers";
import {
  ClientMessage,
  FEATURE_TAKEBACK,
  FEATURES_HEADER,
  type Takeback,
  type TakebackRequest,
  type Color,
  type DiceHandicap,
  type ErrorCode,
  type MatchSnapshot,
  type OutOfTurnRequest,
  type QuitRequest,
  type RollRecord,
  type RollRequest,
  VARIANT_MAX_POINTS,
  type VariantID,
  WS_PING,
  WS_PONG,
} from "./api";
import { cryptoRandom, type DiceRandom, drawRoll } from "./dice";
import { applyMatchRating, diceAdjustedExpectation, type RatedSide, ratingOf, type SideResult } from "./rating";
import { SLIDER_LOG_ODDS } from "./elo-handicap";
import { starterRuleFor } from "./client-version";
import { Logger } from "./log";
import { checkPayloadSize, PayloadError, type PlyDice, readPlyDice, rewindLastPly } from "./payload";
import { SERVICE_NAME } from "./version";

/**
 * Storage migrations, applied in order inside `blockConcurrencyWhile` on first use.
 * Append only: never edit a shipped step (objects in production already ran it).
 */
export const ROOM_MIGRATIONS: readonly string[][] = [
  // 1 (#284): bookkeeping only.
  ["CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)"],
  // 2 (#286): the match. One `match` row; `revision` versions `data` (the payload) only.
  [
    `CREATE TABLE match (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      match_id TEXT NOT NULL,
      variant TEXT NOT NULL,
      target_wins INTEGER NOT NULL,
      starting_player TEXT NOT NULL,
      data TEXT,
      revision INTEGER NOT NULL DEFAULT 0,
      current_seat INTEGER,
      is_ended INTEGER NOT NULL DEFAULT 0,
      dice_level INTEGER NOT NULL DEFAULT 0,
      dice_rev INTEGER NOT NULL DEFAULT 0,
      dice_by TEXT,
      last_write_seat INTEGER,
      last_write_op TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    )`,
    `CREATE TABLE seats (
      seat INTEGER PRIMARY KEY,
      player_id TEXT,
      display_name TEXT,
      color TEXT NOT NULL,
      status TEXT NOT NULL,
      outcome TEXT NOT NULL DEFAULT 'none',
      deleted INTEGER NOT NULL DEFAULT 0
    )`,
    `CREATE TABLE rolls (
      game_index INTEGER NOT NULL,
      ply_index INTEGER NOT NULL,
      player TEXT NOT NULL,
      die1 INTEGER NOT NULL,
      die2 INTEGER NOT NULL,
      weighted INTEGER,
      beta REAL,
      roll_values TEXT,
      rolled_at INTEGER NOT NULL,
      seq INTEGER NOT NULL,
      PRIMARY KEY (game_index, ply_index)
    )`,
    `CREATE TABLE requests (
      id TEXT PRIMARY KEY,
      from_seat INTEGER NOT NULL,
      data TEXT NOT NULL,
      sent_at INTEGER NOT NULL,
      seq INTEGER NOT NULL
    )`,
  ],
  // 3 (#281): Elo. `rating_state` null = not settled, 'rated' / 'unrated' once decided
  // (`rating_note` = why unrated). Seats keep the rating they joined with and, once rated,
  // before/after. Matches that ended before ratings existed are never rated.
  [
    "ALTER TABLE match ADD COLUMN rating_state TEXT",
    "ALTER TABLE match ADD COLUMN rating_note TEXT",
    "ALTER TABLE seats ADD COLUMN rating INTEGER",
    "ALTER TABLE seats ADD COLUMN rated_matches INTEGER",
    "ALTER TABLE seats ADD COLUMN rating_before INTEGER",
    "ALTER TABLE seats ADD COLUMN rating_after INTEGER",
    "UPDATE match SET rating_state = 'unrated', rating_note = 'before_ratings' WHERE is_ended = 1",
  ],
  // 4: who starts games 2+ ('loser' or NULL = alternate), fixed at creation.
  ["ALTER TABLE match ADD COLUMN starter_rule TEXT"],
  // 5 (#317): take back. `takeback_state` null | 'asked' | 'declined' (by `takeback_by`, a
  // seat) for the last ply; `takeback_count` = accepted take-backs. `seats.features` = the
  // comma-separated `X-Tavtav-Features` the seat's app last sent.
  [
    "ALTER TABLE match ADD COLUMN takeback_state TEXT",
    "ALTER TABLE match ADD COLUMN takeback_by INTEGER",
    "ALTER TABLE match ADD COLUMN takeback_count INTEGER NOT NULL DEFAULT 0",
    "ALTER TABLE seats ADD COLUMN features TEXT",
  ],
];

export interface RoomInfo {
  storage: "sqlite";
  schemaVersion: number;
}

export type RoomResult<T> =
  | { ok: true; value: T }
  | { ok: false; error: { code: ErrorCode; message: string; path?: string } };

class RoomError extends Error {
  constructor(
    readonly code: ErrorCode,
    message: string,
    readonly path?: string,
  ) {
    super(message);
  }
}

export interface PlayerRef {
  id: string;
  displayName: string;
}

export interface CreateInput {
  matchID: string;
  variant: VariantID;
  targetWins: number;
  creator: PlayerRef;
  /** Direct challenge: seat 1 is this player, `invited`. Absent: seat 1 is open. */
  opponent?: PlayerRef;
  /**
   * The open seat's status without `opponent` (#287): `matching` (auto-match, the default)
   * or `invited` (an invite code; whoever accepts it joins).
   */
  openSeat?: "matching" | "invited";
}

export type WriteOp = "endTurn" | "saveTurn" | "endMatch";

export interface WriteInput {
  baseRevision: number;
  data: string;
  /** endMatch: the caller's outcome. */
  outcome?: "won" | "lost" | "tied";
}

/** #281: a rating whose D1 write failed is retried this much later (alarm). */
export const RATING_RETRY_MS = 60_000;

/** Max pending out-of-turn requests per match. */
export const MAX_REQUESTS = 50;

interface MatchRow extends Record<string, SqlStorageValue> {
  match_id: string;
  variant: string;
  target_wins: number;
  starting_player: string;
  data: string | null;
  revision: number;
  current_seat: number | null;
  is_ended: number;
  dice_level: number;
  dice_rev: number;
  dice_by: string | null;
  last_write_seat: number | null;
  last_write_op: string | null;
  created_at: number;
  updated_at: number;
  rating_state: string | null;
  rating_note: string | null;
  starter_rule: string | null;
  takeback_state: string | null;
  takeback_by: number | null;
  takeback_count: number;
}

interface SeatRow extends Record<string, SqlStorageValue> {
  seat: number;
  player_id: string | null;
  display_name: string | null;
  color: string;
  status: string;
  outcome: string;
  deleted: number;
  rating: number | null;
  rated_matches: number | null;
  rating_before: number | null;
  rating_after: number | null;
  features: string | null;
}

interface RollRow extends Record<string, SqlStorageValue> {
  game_index: number;
  ply_index: number;
  player: string;
  die1: number;
  die2: number;
  weighted: number | null;
  beta: number | null;
  rolled_at: number;
}

interface SocketTag {
  accountID: string;
  /** Access-token expiry (ms); a socket past it is closed with 4401 on the next send. */
  exp: number;
}

/** Match event → WebSocket `match.event` (REFERENCE.md "WebSocket"). */
export type MatchEventName =
  | "created"
  | "joined"
  | "accepted"
  | "declined"
  | "turnEnded"
  | "turnSaved"
  | "matchEnded"
  | "quit"
  | "diceChanged"
  | "takebackAsked"
  | "takebackDeclined"
  | "takebackDone";

const OPPOSITE: Record<string, string> = { won: "lost", lost: "won", tied: "tied" };

/** Random id `<prefix><n base64url chars>`. */
function randomID(prefix: string, bytes: number): string {
  const b = crypto.getRandomValues(new Uint8Array(bytes));
  return prefix + btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** #280: at most one relayed hand per socket per this many ms (≈ 25/s); the app sends ~12/s. */
export const HAND_MIN_INTERVAL_MS = 40;
/** #280: longest client message the room reads (a hand is ~120 bytes). */
const MAX_CLIENT_MESSAGE = 1024;

export class MatchRoom extends DurableObject<Env> {
  /** Test seams (set inside `runInDurableObject`). */
  random: DiceRandom = cryptoRandom;
  now: () => number = () => Date.now();
  /** New matches' starter rule: "loser" while a minimum app version is set (client-version.ts). */
  starterRule: () => "loser" | null = () => starterRuleFor(this.env.MIN_CLIENT_VERSION);

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    // Answered by the runtime while the object hibernates: keepalives cost no wake-up.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair(WS_PING, WS_PONG));
    ctx.blockConcurrencyWhile(async () => this.migrate());
  }

  private get sql() {
    return this.ctx.storage.sql;
  }

  private schemaVersion(): number {
    const hasMeta = this.sql
      .exec<{ n: number }>("SELECT count(*) AS n FROM sqlite_master WHERE type = 'table' AND name = 'meta'")
      .one().n;
    if (!hasMeta) return 0;
    const row = this.sql.exec<{ value: string }>("SELECT value FROM meta WHERE key = 'schema_version'").toArray()[0];
    return row ? Number(row.value) : 0;
  }

  private migrate(): void {
    for (let v = this.schemaVersion(); v < ROOM_MIGRATIONS.length; v++) {
      this.ctx.storage.transactionSync(() => {
        for (const stmt of ROOM_MIGRATIONS[v]!) this.sql.exec(stmt);
        this.sql.exec(
          "INSERT INTO meta (key, value) VALUES ('schema_version', ?) " +
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
          String(v + 1),
        );
      });
    }
  }

  /** RPC: storage health (the deep /health check). */
  async info(): Promise<RoomInfo> {
    return { storage: "sqlite", schemaVersion: this.schemaVersion() };
  }

  private log(fields: Record<string, unknown> = {}): Logger {
    return new Logger({ service: SERVICE_NAME, env: this.env.ENVIRONMENT, room: true, ...fields });
  }

  // ── State access ──────────────────────────────────────────────────────────────

  private matchRow(): MatchRow | undefined {
    return this.sql.exec<MatchRow>("SELECT * FROM match WHERE id = 1").toArray()[0];
  }

  private requireMatch(): MatchRow {
    const m = this.matchRow();
    if (!m) throw new RoomError("not_found", "No such match.");
    return m;
  }

  private seats(): SeatRow[] {
    return this.sql.exec<SeatRow>("SELECT * FROM seats ORDER BY seat").toArray();
  }

  /** The caller's seat; refused when not a participant or the account was deleted. */
  private seatOf(accountID: string): SeatRow {
    const seat = this.seats().find((s) => s.player_id === accountID);
    if (!seat) throw new RoomError("forbidden", "Not a participant of this match.");
    if (seat.deleted) throw new RoomError("unauthorized", "Account no longer exists.");
    return seat;
  }

  private dice(m: MatchRow): DiceHandicap {
    const d: DiceHandicap = { whiteLevel: m.dice_level, rev: m.dice_rev };
    if (m.dice_by === "W" || m.dice_by === "B") d.by = m.dice_by;
    return d;
  }

  private rollRecord(r: RollRow): RollRecord {
    const out: RollRecord = {
      gameIndex: r.game_index,
      plyIndex: r.ply_index,
      player: r.player as Color,
      die1: r.die1,
      die2: r.die2,
      rolledAt: r.rolled_at,
    };
    if (r.weighted !== null) out.weighted = r.weighted;
    if (r.beta !== null) out.beta = r.beta;
    return out;
  }

  /** The snapshot as `viewer` sees it (requests addressed to the viewer only). */
  private snapshot(viewer: string | null): MatchSnapshot {
    const m = this.requireMatch();
    const seats = this.seats();
    const viewerSeat = seats.find((s) => s.player_id === viewer)?.seat;
    const last = this.sql
      .exec<RollRow>("SELECT * FROM rolls ORDER BY seq DESC LIMIT 1")
      .toArray()[0];
    const requests =
      viewerSeat === undefined
        ? []
        : this.sql
            .exec<{ id: string; from_seat: number; data: string; sent_at: number }>(
              "SELECT id, from_seat, data, sent_at FROM requests WHERE from_seat != ? ORDER BY seq",
              viewerSeat,
            )
            .toArray()
            .map(
              (r): OutOfTurnRequest => ({
                id: r.id,
                from: seats.find((s) => s.seat === r.from_seat)?.player_id ?? "unknown",
                data: r.data,
                sentAt: r.sent_at,
              }),
            );
    const current = m.current_seat === null ? null : (seats.find((s) => s.seat === m.current_seat)?.player_id ?? null);
    return {
      matchID: m.match_id,
      revision: m.revision,
      variant: m.variant as VariantID,
      targetWins: m.target_wins,
      startingPlayer: m.starting_player as Color,
      data: m.data,
      participants: seats.map((s) => {
        const p: MatchSnapshot["participants"][number] = {
          playerID: s.player_id,
          displayName: s.display_name,
          color: s.color as Color,
          status: s.status as MatchSnapshot["participants"][number]["status"],
          outcome: s.outcome as MatchSnapshot["participants"][number]["outcome"],
        };
        if (s.player_id !== null && s.rating !== null) p.rating = ratingOf(s.rating, s.rated_matches);
        if (m.rating_state === "rated" && s.rating_before !== null && s.rating_after !== null) {
          p.ratingChange = { before: s.rating_before, after: s.rating_after, delta: s.rating_after - s.rating_before };
        }
        return p;
      }),
      currentPlayerID: m.is_ended ? null : current,
      isEnded: m.is_ended === 1,
      diceHandicap: this.dice(m),
      lastRoll: last ? this.rollRecord(last) : null,
      requests,
      createdAt: m.created_at,
      updatedAt: m.updated_at,
      ...(m.is_ended && m.rating_state !== null ? { rated: m.rating_state === "rated" } : {}),
      ...(m.starter_rule === "loser" ? { starterRule: "loser" as const } : {}),
      takeback: this.takebackView(m, seats, viewerSeat),
    };
  }

  // ── Take back (#317, REFERENCE.md "Take back") ───────────────────────────────

  /**
   * Whether the seat `asker` may have its last ply taken back now: it ended its turn with
   * the last write, the match runs, the opponent's app can answer (feature flag) and has not
   * rolled yet, the ply's roll is the asker's, and the ply is not a game's last. Returns
   * the rewound payload (null = no).
   */
  private takebackPlan(m: MatchRow, seats: SeatRow[], asker: number): { data: string; gameIndex: number; plyIndex: number } | null {
    if (m.is_ended || m.data === null) return null;
    if (m.last_write_op !== "endTurn" || m.last_write_seat !== asker || m.current_seat !== 1 - asker) return null;
    const mine = seats.find((s) => s.seat === asker);
    const other = seats.find((s) => s.seat === 1 - asker);
    if (!mine || !other || mine.deleted || other.deleted || !other.player_id || other.status !== "active") return null;
    if (!(other.features ?? "").split(",").includes(FEATURE_TAKEBACK)) return null;
    const rewound = rewindLastPly(m.data);
    if (!rewound) return null;
    const rolls = this.sql
      .exec<RollRow>(
        "SELECT * FROM rolls WHERE game_index = ? AND ply_index IN (?, ?)",
        rewound.gameIndex,
        rewound.plyIndex,
        rewound.plyIndex + 1,
      )
      .toArray();
    const own = rolls.find((r) => r.ply_index === rewound.plyIndex);
    if (!own || own.player !== mine.color) return null;
    if (rolls.some((r) => r.ply_index === rewound.plyIndex + 1)) return null; // the opponent rolled
    return rewound;
  }

  private takebackView(m: MatchRow, seats: SeatRow[], viewerSeat: number | undefined): Takeback {
    const done = m.takeback_count;
    if (viewerSeat === undefined) return { state: "none", done };
    const asked = m.takeback_state !== null && m.takeback_by !== null;
    const asker = asked ? (m.takeback_by as number) : viewerSeat;
    if (!this.takebackPlan(m, seats, asker)) return { state: "none", done };
    if (viewerSeat === asker) {
      return { state: m.takeback_state === "asked" ? "asked" : m.takeback_state === "declined" ? "declined" : "available", done };
    }
    return { state: m.takeback_state === "asked" ? "incoming" : "none", done };
  }

  /** Remember what the seat's app can do (only a change writes). */
  private noteFeatures(seat: SeatRow, features: string | undefined): void {
    if (features === undefined) return;
    const clean = features.slice(0, 200);
    if ((seat.features ?? "") === clean) return;
    this.sql.exec("UPDATE seats SET features = ? WHERE seat = ?", clean, seat.seat);
  }

  /**
   * ask / accept / decline. One request per ply: asked once (a repeat answers the same),
   * a declined ask is final for that ply. Accept removes the last ply and hands the turn
   * back in one transaction; the roll row stays, so the requester's re-roll of that ply
   * is the same dice. Anything no longer true (the opponent rolled meanwhile) is 409
   * `takeback_unavailable`.
   */
  async takeback(accountID: string, action: TakebackRequest["action"], features?: string): Promise<RoomResult<MatchSnapshot>> {
    const fx: { event?: MatchEventName } = {};
    const result = await this.run("takeback", () => {
      const m = this.requireMatch();
      const me = this.seatOf(accountID);
      this.noteFeatures(me, features);
      const seats = this.seats();
      const gone = () => new RoomError("takeback_unavailable", "That move can no longer be taken back.");
      if (action === "ask") {
        if (m.takeback_state === "asked" && m.takeback_by === me.seat && this.takebackPlan(m, seats, me.seat)) {
          return this.snapshot(accountID);
        }
        if (m.takeback_state !== null || !this.takebackPlan(m, seats, me.seat)) throw gone();
        this.sql.exec("UPDATE match SET takeback_state = 'asked', takeback_by = ?, updated_at = ? WHERE id = 1", me.seat, this.now());
        fx.event = "takebackAsked";
        return this.snapshot(accountID);
      }
      // accept / decline: the other seat's ask, still standing.
      if (m.takeback_state !== "asked" || m.takeback_by === null || m.takeback_by === me.seat) throw gone();
      const asker = m.takeback_by;
      const plan = this.takebackPlan(m, seats, asker);
      if (!plan) throw gone();
      if (action === "decline") {
        this.sql.exec("UPDATE match SET takeback_state = 'declined', updated_at = ? WHERE id = 1", this.now());
        fx.event = "takebackDeclined";
        return this.snapshot(accountID);
      }
      this.sql.exec(
        "UPDATE match SET data = ?, revision = revision + 1, current_seat = ?, last_write_seat = ?, " +
          "last_write_op = 'takeback', takeback_state = NULL, takeback_by = NULL, " +
          "takeback_count = takeback_count + 1, updated_at = ? WHERE id = 1",
        plan.data,
        asker,
        asker,
        this.now(),
      );
      fx.event = "takebackDone";
      return this.snapshot(accountID);
    });
    if (fx.event) await this.changed(fx.event);
    return result;
  }

  private async run<T>(op: string, fn: () => T): Promise<RoomResult<T>> {
    try {
      return { ok: true, value: fn() };
    } catch (e) {
      if (e instanceof RoomError) {
        return { ok: false, error: { code: e.code, message: e.message, ...(e.path ? { path: e.path } : {}) } };
      }
      this.log().error("room.unhandled", { op, error: e });
      return { ok: false, error: { code: "internal", message: "Something went wrong." } };
    }
  }

  /** After a committed change: rating (#281, once ended), sockets, lobby index. Never fails the operation. */
  private async changed(event: MatchEventName): Promise<void> {
    await this.settleRating();
    this.broadcast(event);
    await this.writeIndex();
  }

  // ── Operations (RPC) ──────────────────────────────────────────────────────────

  /** A new match: caller in seat 0 (White) holding the turn, `data` null, revision 0. */
  async create(input: CreateInput): Promise<RoomResult<MatchSnapshot>> {
    const ratings = await this.ratingsOf([input.creator.id, ...(input.opponent ? [input.opponent.id] : [])]);
    const result = await this.run("create", () => {
      if (this.matchRow()) throw new RoomError("bad_request", "Match exists.");
      const now = this.now();
      // House Plakoto: White always starts; the other variants draw (GameVariant.randomStartingPlayer).
      const starter: Color = input.variant === "plakoto" ? "W" : this.random.die() <= 3 ? "W" : "B";
      this.ctx.storage.transactionSync(() => {
        this.sql.exec(
          "INSERT INTO match (id, match_id, variant, target_wins, starting_player, current_seat, created_at, updated_at, starter_rule) " +
            "VALUES (1, ?, ?, ?, ?, 0, ?, ?, ?)",
          input.matchID,
          input.variant,
          input.targetWins,
          starter,
          now,
          now,
          this.starterRule(),
        );
        const mine = ratings.get(input.creator.id);
        const theirs = input.opponent ? ratings.get(input.opponent.id) : undefined;
        this.sql.exec(
          "INSERT INTO seats (seat, player_id, display_name, color, status, rating, rated_matches) VALUES (0, ?, ?, 'W', 'active', ?, ?)",
          input.creator.id,
          input.creator.displayName,
          mine?.rating ?? null,
          mine?.rated_matches ?? null,
        );
        this.sql.exec(
          "INSERT INTO seats (seat, player_id, display_name, color, status, rating, rated_matches) VALUES (1, ?, ?, 'B', ?, ?, ?)",
          input.opponent?.id ?? null,
          input.opponent?.displayName ?? null,
          input.opponent ? "invited" : (input.openSeat ?? "matching"),
          theirs?.rating ?? null,
          theirs?.rated_matches ?? null,
        );
      });
      return this.snapshot(input.creator.id);
    });
    if (result.ok) {
      this.log({ match: input.matchID }).info("match.created", { variant: input.variant, targetWins: input.targetWins });
      await this.changed("created");
    }
    return result;
  }

  /** load. */
  async load(accountID: string, features?: string): Promise<RoomResult<MatchSnapshot>> {
    return this.run("load", () => {
      this.requireMatch();
      this.noteFeatures(this.seatOf(accountID), features);
      return this.snapshot(accountID);
    });
  }

  /** The invited seat joins (idempotent for an already active seat). */
  async accept(accountID: string): Promise<RoomResult<MatchSnapshot>> {
    const fx = { changed: false };
    const result = await this.run("accept", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      if (seat.status === "active") return this.snapshot(accountID);
      if (m.is_ended || seat.status !== "invited") throw new RoomError("match_ended", "The invitation is closed.");
      this.ctx.storage.transactionSync(() => {
        this.sql.exec("UPDATE seats SET status = 'active' WHERE seat = ?", seat.seat);
        this.touch();
      });
      fx.changed = true;
      return this.snapshot(accountID);
    });
    if (fx.changed) await this.changed("accepted");
    return result;
  }

  /**
   * #287: `player` takes the open seat 1 (auto-match or an accepted invite code) and is
   * `active` at once. Refused when the match is over, the seat is taken or `player`
   * created the match. If the creator already ended its turn, the joiner now holds it.
   */
  async join(player: PlayerRef): Promise<RoomResult<MatchSnapshot>> {
    const fx = { changed: false };
    const rating = (await this.ratingsOf([player.id])).get(player.id);
    const result = await this.run("join", () => {
      const m = this.requireMatch();
      const seats = this.seats();
      if (seats[0]?.player_id === player.id) throw new RoomError("forbidden", "You created this match.");
      const open = seats.find((s) => s.seat === 1);
      if (open?.player_id === player.id && open.status === "active") return this.snapshot(player.id);
      if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
      if (!open || open.player_id !== null || (open.status !== "matching" && open.status !== "invited")) {
        throw new RoomError("forbidden", "The seat is taken.");
      }
      this.ctx.storage.transactionSync(() => {
        this.sql.exec(
          "UPDATE seats SET player_id = ?, display_name = ?, status = 'active', rating = ?, rated_matches = ? WHERE seat = 1",
          player.id,
          player.displayName,
          rating?.rating ?? null,
          rating?.rated_matches ?? null,
        );
        this.touch();
      });
      fx.changed = true;
      return this.snapshot(player.id);
    });
    if (fx.changed) await this.changed("joined");
    return result;
  }

  /**
   * #287: the open seat's invite was declined, cancelled or expired: a match still waiting
   * for that seat ends (seat 1 `declined`, outcomes stay `none`, event `declined`).
   * A filled seat or an ended match: nothing to do (`false`).
   */
  async closeOpenSeat(): Promise<RoomResult<boolean>> {
    const fx = { changed: false };
    const result = await this.run("closeOpenSeat", () => {
      const m = this.matchRow();
      if (!m || m.is_ended) return false;
      const open = this.seats().find((s) => s.seat === 1);
      if (!open || open.player_id !== null) return false;
      this.ctx.storage.transactionSync(() => {
        this.sql.exec("UPDATE seats SET status = 'declined' WHERE seat = 1");
        this.sql.exec("UPDATE seats SET status = 'done' WHERE seat = 0");
        this.endMatchRow();
      });
      fx.changed = true;
      return true;
    });
    if (fx.changed) await this.changed("declined");
    return result;
  }

  /**
   * #301: a direct challenge closed without an answer (expired, or the challenger took it
   * back): a match whose seat 1 is still `invited` ends like a decline (seat 1 `declined`,
   * outcomes `none`, event `declined`). Anything else: nothing to do (`false`).
   */
  async closeInvitedSeat(): Promise<RoomResult<boolean>> {
    const fx = { changed: false };
    const result = await this.run("closeInvitedSeat", () => {
      const m = this.matchRow();
      if (!m || m.is_ended) return false;
      const seat = this.seats().find((s) => s.seat === 1);
      if (!seat || seat.status !== "invited") return false;
      this.ctx.storage.transactionSync(() => {
        this.sql.exec("UPDATE seats SET status = 'declined' WHERE seat = 1");
        this.sql.exec("UPDATE seats SET status = 'done' WHERE seat = 0");
        this.endMatchRow();
      });
      fx.changed = true;
      return true;
    });
    if (fx.changed) await this.changed("declined");
    return result;
  }

  /** The invited seat declines: the match ends. */
  async decline(accountID: string): Promise<RoomResult<null>> {
    const fx = { changed: false };
    const result = await this.run("decline", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      if (seat.status === "declined") return null;
      if (m.is_ended || seat.status !== "invited") throw new RoomError("match_ended", "The invitation is closed.");
      this.ctx.storage.transactionSync(() => {
        this.sql.exec("UPDATE seats SET status = 'declined' WHERE seat = ?", seat.seat);
        this.sql.exec("UPDATE seats SET status = 'done' WHERE seat != ?", seat.seat);
        this.endMatchRow();
      });
      fx.changed = true;
      return null;
    });
    if (fx.changed) await this.changed("declined");
    return result;
  }

  /** end-turn / save-turn / end-match (REFERENCE.md "Match operations"). */
  async write(accountID: string, op: WriteOp, input: WriteInput, features?: string): Promise<RoomResult<MatchSnapshot>> {
    const fx: { event?: MatchEventName } = {};
    const result = await this.run(op, () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      this.noteFeatures(seat, features);
      if (this.isRepeat(m, seat, op, input)) return this.snapshot(accountID);
      this.checkInTurnWrite(m, seat, input);
      const other = 1 - seat.seat;
      this.ctx.storage.transactionSync(() => {
        this.storeData(m, seat, op, input.data);
        this.sql.exec("UPDATE match SET takeback_state = NULL, takeback_by = NULL WHERE id = 1");
        if (op === "endTurn") {
          this.sql.exec("UPDATE match SET current_seat = ? WHERE id = 1", other);
          // Requests addressed to the caller are dropped once its turn ends.
          this.sql.exec("DELETE FROM requests WHERE from_seat = ?", other);
        } else if (op === "endMatch") {
          const outcome = input.outcome ?? "won";
          this.sql.exec("UPDATE seats SET outcome = ?, status = 'done' WHERE seat = ?", outcome, seat.seat);
          this.sql.exec(
            "UPDATE seats SET outcome = CASE WHEN outcome = 'quit' THEN 'quit' ELSE ? END, " +
              "status = CASE WHEN player_id IS NULL THEN status ELSE 'done' END WHERE seat = ?",
            OPPOSITE[outcome]!,
            other,
          );
          this.endMatchRow();
        }
      });
      fx.event = op === "endTurn" ? "turnEnded" : op === "saveTurn" ? "turnSaved" : "matchEnded";
      return this.snapshot(accountID);
    });
    if (fx.event) {
      await this.changed(fx.event);
      // #281: the answer to the ending write carries the rating change.
      if (result.ok && fx.event === "matchEnded") result.value = this.snapshot(accountID);
    }
    return result;
  }

  /** quit in turn (final data) or out of turn; the opponent wins and the match ends. */
  async quit(accountID: string, input: QuitRequest): Promise<RoomResult<MatchSnapshot>> {
    const fx = { changed: false };
    const result = await this.run("quit", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      if (input.inTurn) {
        if (input.baseRevision === undefined) throw new RoomError("bad_request", "baseRevision is required in turn.", "baseRevision");
        if (input.data === undefined) throw new RoomError("bad_request", "data is required in turn.", "data");
        const write = { baseRevision: input.baseRevision, data: input.data };
        if (this.isRepeat(m, seat, "quit", write)) return this.snapshot(accountID);
        this.checkInTurnWrite(m, seat, write);
        this.ctx.storage.transactionSync(() => {
          this.storeData(m, seat, "quit", write.data);
          this.quitSeat(seat.seat);
        });
      } else {
        if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
        // #287: while the other seat is still open (auto-match, invite) the creator may
        // cancel without the final data even when holding the turn: nobody plays on.
        const otherOpen = this.seats().some((s) => s.seat !== seat.seat && s.player_id === null);
        if (m.current_seat === seat.seat && !otherOpen) {
          throw new RoomError("bad_request", "You hold the turn: quit in turn.", "inTurn");
        }
        this.ctx.storage.transactionSync(() => this.quitSeat(seat.seat));
      }
      fx.changed = true;
      return this.snapshot(accountID);
    });
    if (fx.changed) {
      await this.changed("quit");
      if (result.ok) result.value = this.snapshot(accountID);
    }
    return result;
  }

  /** An opaque message to the other participant, kept until the recipient's turn ends. */
  async sendRequest(accountID: string, data: string): Promise<RoomResult<{ id: string }>> {
    const fx: { sent?: OutOfTurnRequest; recipient?: string | null } = {};
    const result = await this.run("sendRequest", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
      try {
        checkPayloadSize(data);
      } catch (e) {
        throw new RoomError("payload_too_large", (e as Error).message, "data");
      }
      const pending = this.sql.exec<{ n: number }>("SELECT count(*) AS n FROM requests").one().n;
      if (pending >= MAX_REQUESTS) throw new RoomError("rate_limited", "Too many pending requests.");
      const id = randomID("rq_", 9);
      const now = this.now();
      this.sql.exec(
        "INSERT INTO requests (id, from_seat, data, sent_at, seq) VALUES (?, ?, ?, ?, " +
          "(SELECT coalesce(max(seq), 0) + 1 FROM requests))",
        id,
        seat.seat,
        data,
        now,
      );
      fx.sent = { id, from: accountID, data, sentAt: now };
      fx.recipient = this.seats().find((s) => s.seat !== seat.seat)?.player_id ?? null;
      return { id };
    });
    if (fx.sent && fx.recipient) this.sendTo(fx.recipient, { type: "request", matchID: this.matchRow()!.match_id, request: fx.sent });
    return result;
  }

  /** The shared slider (#272): either player, any time; `OnlineDiceRequest.isAccepted`. */
  async changeDice(accountID: string, whiteLevel: number, baseRev: number): Promise<RoomResult<DiceHandicap>> {
    const fx = { changed: false };
    const result = await this.run("changeDice", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
      const current = this.dice(m);
      if (current.whiteLevel === whiteLevel && (baseRev >= current.rev || current.by === seat.color)) return current;
      if (!(baseRev >= current.rev || current.by === seat.color)) {
        throw new RoomError("stale_revision", "The dice were changed meanwhile: reload.");
      }
      this.sql.exec(
        "UPDATE match SET dice_level = ?, dice_rev = dice_rev + 1, dice_by = ?, updated_at = ? WHERE id = 1",
        whiteLevel,
        seat.color,
        this.now(),
      );
      fx.changed = true;
      return this.dice(this.requireMatch());
    });
    if (fx.changed) await this.changed("diceChanged");
    return result;
  }

  /**
   * The turn holder's dice for (gameIndex, plyIndex): drawn once, then the same answer.
   * A game's **first** roll may also be asked for by the waiting player (either player
   * starts the game, both see it): it is still drawn for — and recorded as — the turn
   * holder's roll, so the bend and the ratings' "who moved" are the holder's.
   */
  async roll(accountID: string, input: RollRequest, features?: string): Promise<RoomResult<RollRecord>> {
    const fx: { fresh?: RollRecord } = {};
    const result = await this.run("roll", () => {
      const m = this.requireMatch();
      const seat = this.seatOf(accountID);
      this.noteFeatures(seat, features);
      const existing = this.sql
        .exec<RollRow>("SELECT * FROM rolls WHERE game_index = ? AND ply_index = ?", input.gameIndex, input.plyIndex)
        .toArray()[0];
      if (existing) {
        if (existing.player !== seat.color && input.plyIndex !== 0) {
          throw new RoomError("bad_request", "That ply is not yours.", "plyIndex");
        }
        return this.rollRecord(existing);
      }
      if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
      if (seat.status !== "active") throw new RoomError("forbidden", "Accept the match first.");
      // Only the ply the game waits for: the next ply of the stored current game, or the
      // first ply of a game the caller is starting (its write may still be on the way).
      const stored = readPlyDice(m.data);
      const g = stored.length;
      const isNext =
        (input.gameIndex === g - 1 && input.plyIndex === stored[g - 1]!.length) ||
        (input.gameIndex === g && input.plyIndex === 0);
      // The waiting player: only a game's first roll, and only once the server knows that
      // game (the match's first, or a next game already in the payload), so the turn
      // holder is surely its starter.
      const opensKnownGame =
        input.plyIndex === 0 &&
        ((g === 0 && input.gameIndex === 0) || (input.gameIndex === g - 1 && stored[g - 1]!.length === 0));
      if (m.current_seat !== seat.seat && !opensKnownGame) throw new RoomError("not_your_turn", "Not your turn.");
      if (!isNext) throw new RoomError("bad_request", "Not the ply the game is waiting for.", "plyIndex");
      const mover = this.seats().find((s) => s.seat === m.current_seat);
      if (!mover || mover.status !== "active") throw new RoomError("not_your_turn", "Not your turn.");
      const dice = this.dice(m);
      if (dice.whiteLevel !== 0 && !input.rollValues) {
        throw new RoomError("bad_request", "Weighted dice need the 21 roll values.", "rollValues");
      }
      const drawn = drawRoll(
        dice.whiteLevel,
        mover.color as Color,
        dice.whiteLevel === 0 ? undefined : input.rollValues,
        VARIANT_MAX_POINTS[m.variant as VariantID] ?? 1,
        this.random,
      );
      const now = this.now();
      this.sql.exec(
        "INSERT INTO rolls (game_index, ply_index, player, die1, die2, weighted, beta, roll_values, rolled_at, seq) " +
          "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, (SELECT coalesce(max(seq), 0) + 1 FROM rolls))",
        input.gameIndex,
        input.plyIndex,
        mover.color,
        drawn.die1,
        drawn.die2,
        drawn.weighted ?? null,
        drawn.beta ?? null,
        dice.whiteLevel === 0 ? null : JSON.stringify(input.rollValues),
        now,
      );
      fx.fresh = this.rollRecord(
        this.sql
          .exec<RollRow>("SELECT * FROM rolls WHERE game_index = ? AND ply_index = ?", input.gameIndex, input.plyIndex)
          .one(),
      );
      return fx.fresh;
    });
    if (fx.fresh) {
      const roll = fx.fresh;
      this.log({ match: this.matchRow()!.match_id }).info("match.roll", {
        gameIndex: roll.gameIndex,
        plyIndex: roll.plyIndex,
        weighted: roll.weighted ?? 0,
        beta: roll.beta ?? 0,
        rollValues: roll.weighted ? input.rollValues : undefined,
      });
      this.broadcastRaw({ type: "roll", matchID: this.matchRow()!.match_id, roll });
    }
    return result;
  }

  /**
   * #303: the player changed their name — the seat shows the new one from the next load on
   * (no revision bump, no broadcast: the payload didn't change).
   */
  async renamed(accountID: string, name: string): Promise<void> {
    this.sql.exec("UPDATE seats SET display_name = ? WHERE player_id = ? AND deleted = 0", name, accountID);
  }

  /**
   * Account deletion hook (#285 → #286): a running match ends as the deleted player's
   * quit (the opponent wins); in every match the player is anonymised (display name
   * null) and refused from now on, and their sockets are closed. Returns the opponent's
   * account id when a running match with an accepted opponent ended (#287: "opponent left"
   * push), else null.
   */
  async accountDeleted(accountID: string): Promise<string | null> {
    const m = this.matchRow();
    if (!m) return null;
    const seats = this.seats();
    const seat = seats.find((s) => s.player_id === accountID);
    if (!seat || seat.deleted) return null;
    const wasRunning = !m.is_ended;
    const other = seats.find((s) => s.seat !== seat.seat);
    const notify = wasRunning && other?.player_id && other.status === "active" && !other.deleted ? other.player_id : null;
    this.ctx.storage.transactionSync(() => {
      if (wasRunning) this.quitSeat(seat.seat);
      this.sql.exec("UPDATE seats SET display_name = NULL, deleted = 1 WHERE seat = ?", seat.seat);
      // #281: a match ended by (or still unsettled at) a deletion never counts.
      this.sql.exec("UPDATE match SET rating_state = 'unrated', rating_note = 'deleted' WHERE id = 1 AND rating_state IS NULL");
      this.touch();
    });
    for (const ws of this.ctx.getWebSockets(accountID)) {
      this.closeWith(ws, 4403, "forbidden", "Account deleted.");
    }
    await this.changed("quit");
    return notify;
  }

  // ── Write helpers ─────────────────────────────────────────────────────────────

  /**
   * Idempotent retry: the caller resends the identical write that produced the current
   * revision (same op, same bytes, built on the revision before) → answer, no change.
   */
  private isRepeat(m: MatchRow, seat: SeatRow, op: string, input: WriteInput): boolean {
    return (
      input.baseRevision === m.revision - 1 &&
      m.last_write_seat === seat.seat &&
      m.last_write_op === op &&
      m.data === input.data
    );
  }

  private checkInTurnWrite(m: MatchRow, seat: SeatRow, input: WriteInput): void {
    if (m.is_ended) throw new RoomError("match_ended", "The match is over.");
    if (m.current_seat !== seat.seat) throw new RoomError("not_your_turn", "Not your turn.");
    if (seat.status !== "active") throw new RoomError("forbidden", "Accept the match first.");
    if (input.baseRevision !== m.revision) {
      throw new RoomError("stale_revision", `baseRevision ${input.baseRevision} is not the current ${m.revision}.`);
    }
    let next: PlyDice;
    try {
      checkPayloadSize(input.data);
      next = readPlyDice(input.data);
    } catch (e) {
      if (e instanceof PayloadError && e.tooLarge) throw new RoomError("payload_too_large", e.message, "data");
      throw new RoomError("bad_request", (e as Error).message, "data");
    }
    this.verifyDice(readPlyDice(m.data), next, seat.color);
  }

  /**
   * Every ply must carry the server's roll for its (game, ply); a ply new since the last
   * write must also be the caller's own roll. Forced passes are plies too.
   */
  private verifyDice(previous: PlyDice, next: PlyDice, color: string): void {
    const rolls = new Map<string, RollRow>();
    for (const r of this.sql.exec<RollRow>("SELECT * FROM rolls").toArray()) rolls.set(`${r.game_index}/${r.ply_index}`, r);
    next.forEach((plies, g) => {
      const known = previous[g]?.length ?? 0;
      plies.forEach(([d1, d2], p) => {
        const roll = rolls.get(`${g}/${p}`);
        const where = `games[${g}].plies[${p}]`;
        if (!roll) throw new RoomError("bad_request", `${where} has no server roll.`, "data");
        const same = (roll.die1 === d1 && roll.die2 === d2) || (roll.die1 === d2 && roll.die2 === d1);
        if (!same) throw new RoomError("bad_request", `${where} dice differ from the server roll.`, "data");
        if (p >= known && roll.player !== color) {
          throw new RoomError("bad_request", `${where} was not rolled by you.`, "data");
        }
      });
    });
  }

  private storeData(m: MatchRow, seat: SeatRow, op: string, data: string): void {
    this.sql.exec(
      "UPDATE match SET data = ?, revision = ?, last_write_seat = ?, last_write_op = ?, updated_at = ? WHERE id = 1",
      data,
      m.revision + 1,
      seat.seat,
      op,
      this.now(),
    );
  }

  private touch(): void {
    this.sql.exec("UPDATE match SET updated_at = ? WHERE id = 1", this.now());
  }

  private endMatchRow(): void {
    this.sql.exec("UPDATE match SET is_ended = 1, current_seat = NULL, updated_at = ? WHERE id = 1", this.now());
    this.sql.exec("DELETE FROM requests");
  }

  /** `seat` quits: outcome quit; a filled opponent seat wins; the match ends. */
  private quitSeat(seat: number): void {
    this.sql.exec("UPDATE seats SET outcome = 'quit', status = 'done' WHERE seat = ?", seat);
    this.sql.exec(
      "UPDATE seats SET outcome = CASE WHEN player_id IS NULL OR status IN ('invited', 'declined') THEN outcome " +
        "WHEN outcome = 'quit' THEN 'quit' ELSE 'won' END, " +
        "status = CASE WHEN player_id IS NULL THEN status ELSE 'done' END WHERE seat != ?",
      seat,
    );
    this.endMatchRow();
  }

  // ── Ratings (#281, REFERENCE.md "Ratings") ───────────────────────────────────

  /**
   * Current ratings from D1 (a nicety for the seats: a failed read leaves them out). Holds
   * the room's input gate meanwhile, so nothing (a load racing the create) slips in between.
   */
  private async ratingsOf(ids: string[]): Promise<Map<string, { rating: number; rated_matches: number }>> {
    return this.ctx.blockConcurrencyWhile(() => this.readRatings(ids));
  }

  private async readRatings(ids: string[]): Promise<Map<string, { rating: number; rated_matches: number }>> {
    const out = new Map<string, { rating: number; rated_matches: number }>();
    if (!ids.length) return out;
    try {
      const { results } = await this.env.DB.prepare(
        `SELECT id, rating, rated_matches FROM accounts WHERE id IN (${ids.map(() => "?").join(", ")})`,
      )
        .bind(...ids)
        .all<{ id: string; rating: number; rated_matches: number }>();
      for (const r of results) out.set(r.id, r);
    } catch (error) {
      this.log().warn("match.ratings_read_failed", { error });
    }
    return out;
  }

  /**
   * Whether the ended match counts (REFERENCE.md "Ratings"): two real, not deleted accounts;
   * a result (won / lost / tied, a quit loses); both sides made at least one move. Else the
   * reason it doesn't. #282: weighted dice count too — `diceShift` = the average, over every
   * played roll (a ply in the payload), of the per-game log-odds shift of the level it was
   * drawn with, in seat 0's favour (0 = fair the whole time).
   */
  ratingDecision(): { sides: [RatedSide, RatedSide]; diceShift: number } | { unrated: string } {
    const m = this.requireMatch();
    const seats = this.seats();
    if (seats.length !== 2 || seats.some((s) => s.player_id === null || s.deleted)) return { unrated: "seat" };
    const score = (o: string) => (o === "won" ? 1 : o === "lost" || o === "quit" ? 0 : o === "tied" ? 0.5 : null);
    const scores = seats.map((s) => score(s.outcome));
    if (scores.some((x) => x === null) || scores[0]! + scores[1]! !== 1) return { unrated: "no_result" };
    let plies: PlyDice;
    try {
      plies = readPlyDice(m.data);
    } catch {
      return { unrated: "no_moves" };
    }
    const byPly = new Map<string, RollRow>();
    for (const r of this.sql.exec<RollRow>("SELECT * FROM rolls").toArray()) byPly.set(`${r.game_index}/${r.ply_index}`, r);
    const moved = new Set<string>();
    // #282: the weighted-dice slider is rated too — each played roll at the level it was drawn
    // with (signed vs White), averaged into one per-game log-odds shift for White.
    const table = SLIDER_LOG_ODDS[m.variant];
    let whiteShift = 0;
    let rolls = 0;
    let unknownLevel = false;
    plies.forEach((game, g) => game.forEach((_, p) => {
      const roll = byPly.get(`${g}/${p}`);
      if (!roll) return;
      moved.add(roll.player);
      rolls += 1;
      const level = roll.weighted ?? 0;
      if (level === 0) return;
      const step = table?.[Math.abs(level)];
      if (step === undefined) unknownLevel = true;
      else whiteShift += Math.sign(level) * step;
    }));
    if (moved.size < 2) return { unrated: "no_moves" };
    if (unknownLevel) return { unrated: "handicap" };
    const shiftWhite = rolls ? whiteShift / rolls : 0;
    return {
      sides: [
        { accountID: seats[0]!.player_id!, score: scores[0]! },
        { accountID: seats[1]!.player_id!, score: scores[1]! },
      ],
      diceShift: seats[0]!.color === "W" ? shiftWhite : -shiftWhite,
    };
  }

  /**
   * Once per ended match: decide, and for a rated one apply it in D1 (idempotent there too)
   * and keep before/after on the seats. A D1 failure retries from an alarm.
   */
  private async settleRating(): Promise<void> {
    const m = this.matchRow();
    if (!m || !m.is_ended || m.rating_state !== null) return;
    const decision = this.ratingDecision();
    const log = this.log({ match: m.match_id });
    const unrated = (why: string) => {
      this.sql.exec("UPDATE match SET rating_state = 'unrated', rating_note = ? WHERE id = 1 AND rating_state IS NULL", why);
      log.info("match.unrated", { why });
    };
    if ("unrated" in decision) return unrated(decision.unrated);
    let results: SideResult[] | null;
    try {
      results = await applyMatchRating(this.env.DB, {
        matchID: m.match_id,
        variant: m.variant as VariantID,
        sides: decision.sides,
        expected: diceAdjustedExpectation(decision.diceShift, m.target_wins),
        diceShift: decision.diceShift,
        now: this.now(),
      });
    } catch (error) {
      log.warn("match.rating_failed", { error });
      await this.ctx.storage.setAlarm(this.now() + RATING_RETRY_MS);
      return;
    }
    if (!results) return unrated("account_gone");
    this.ctx.storage.transactionSync(() => {
      for (const r of results) {
        this.sql.exec("UPDATE seats SET rating_before = ?, rating_after = ? WHERE player_id = ?", r.before, r.after, r.accountID);
      }
      this.sql.exec("UPDATE match SET rating_state = 'rated', rating_note = NULL WHERE id = 1");
    });
    log.info("match.rated", { deltas: results.map((r) => r.delta) });
  }

  /** Retry of a rating whose D1 write failed. */
  override async alarm(): Promise<void> {
    await this.settleRating();
  }

  // ── Lobby index (D1 match_index) ──────────────────────────────────────────────

  /** One row per filled, not deleted seat, from that player's point of view. */
  private async writeIndex(): Promise<void> {
    const m = this.matchRow();
    if (!m) return;
    const seats = this.seats();
    // #301: both seats played (accepted / joined): the two are "people" for each other.
    // A seat still invited / matching, a decline, or a challenge closed before anyone
    // accepted (the invited seat's outcome stays none) never counts.
    const played =
      seats.length === 2 &&
      seats.every((s) => s.player_id !== null && (s.status === "active" || (s.status === "done" && s.outcome !== "none")))
        ? 1
        : 0;
    const statements = seats
      .filter((s) => s.player_id !== null && !s.deleted)
      .map((s) => {
        const other = seats.find((o) => o.seat !== s.seat)!;
        let state: string;
        if (m.is_ended || s.status === "declined" || s.status === "done") state = "ended";
        else if (s.status === "invited") state = "invited";
        else if (m.current_seat === s.seat) state = "yourTurn";
        else if (other.player_id === null || other.status === "invited" || other.status === "matching")
          state = "waitingForOpponent";
        else state = "theirTurn";
        return this.env.DB.prepare(
          "INSERT INTO match_index (match_id, account_id, opponent_id, variant, target_wins, state, outcome, created_at, updated_at, played) " +
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) " +
            "ON CONFLICT (match_id, account_id) DO UPDATE SET opponent_id = excluded.opponent_id, " +
            "state = excluded.state, outcome = excluded.outcome, updated_at = excluded.updated_at, " +
            "played = max(match_index.played, excluded.played) " +
            "WHERE excluded.updated_at >= match_index.updated_at",
        ).bind(m.match_id, s.player_id, other.player_id, m.variant, m.target_wins, state, s.outcome, m.created_at, m.updated_at, played);
      });
    if (!statements.length) return;
    try {
      await this.env.DB.batch(statements);
    } catch (error) {
      // The room stays the source of truth; the lobby catches up with the next change.
      this.log({ match: m.match_id }).warn("match.index_failed", { error });
    }
  }

  // ── WebSocket (hibernatable) ──────────────────────────────────────────────────

  /**
   * Upgrade from the Worker, which already verified the bearer token and passes the
   * account id + token expiry in `x-tavtav-account` / `x-tavtav-token-exp`.
   */
  override async fetch(request: Request): Promise<Response> {
    const accountID = request.headers.get("x-tavtav-account") ?? "";
    const exp = Number(request.headers.get("x-tavtav-token-exp") ?? 0);
    const m = this.matchRow();
    if (!m) {
      return Response.json({ error: { code: "not_found", message: "No such match." } }, { status: 404 });
    }
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    const seat = this.seats().find((s) => s.player_id === accountID);
    if (!seat || seat.deleted) {
      this.ctx.acceptWebSocket(server, ["refused"]);
      this.closeWith(server, 4403, "forbidden", "Not a participant.");
      return new Response(null, { status: 101, webSocket: client });
    }
    this.noteFeatures(seat, request.headers.get(FEATURES_HEADER) ?? undefined);
    this.ctx.acceptWebSocket(server, [accountID]);
    server.serializeAttachment({ accountID, exp } satisfies SocketTag);
    server.send(JSON.stringify({ type: "hello", matchID: m.match_id, revision: m.revision, serverTime: this.now() }));
    return new Response(null, { status: 101, webSocket: client });
  }

  /**
   * Pings are answered by the runtime. The one message that wakes the room is the turn
   * holder's `hand` (#280): relayed at once to the other participant's sockets, never
   * stored. Dropped quietly: anything malformed, from anyone but the turn holder, while
   * the match is not running, or closer than `HAND_MIN_INTERVAL_MS` to the sender's last
   * one — except a hand that empties or drops (a state change is never lost).
   */
  override async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== "string" || message.length > MAX_CLIENT_MESSAGE) return;
    let parsed: ClientMessage;
    try {
      parsed = ClientMessage.parse(JSON.parse(message));
    } catch {
      return;
    }
    if (parsed.type !== "hand") return;
    const tag = ws.deserializeAttachment() as SocketTag | null;
    if (!tag) return;
    const now = this.now();
    if (tag.exp && tag.exp <= now) {
      this.closeWith(ws, 4401, "token_expired", "Access token expired; reconnect.");
      return;
    }
    const m = this.matchRow();
    if (!m || m.is_ended || m.current_seat === null) return;
    const seats = this.seats();
    const holder = seats.find((s) => s.seat === m.current_seat);
    if (!holder || holder.player_id !== tag.accountID || holder.status !== "active" || holder.deleted) return;
    const hand = parsed.hand;
    const isChange = hand.slot === null || hand.dropped === true;
    const last = this.lastHandAt.get(ws);
    if (!isChange && last !== undefined && now - last < HAND_MIN_INTERVAL_MS) return;
    this.lastHandAt.set(ws, now);
    const message_ = { type: "hand", matchID: m.match_id, playerID: tag.accountID, hand };
    for (const seat of seats) {
      if (seat.player_id && seat.player_id !== tag.accountID && !seat.deleted) this.sendTo(seat.player_id, message_);
    }
  }

  /** When each socket last had a hand relayed (in memory: a cap, not a record). */
  private readonly lastHandAt = new WeakMap<WebSocket, number>();

  override async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    try {
      ws.close(code === 1005 || code === 1006 ? 1000 : code, reason);
    } catch {
      // already closed
    }
  }

  override async webSocketError(): Promise<void> {}

  private closeWith(ws: WebSocket, code: number, errorCode: string, message: string): void {
    try {
      ws.send(JSON.stringify({ type: "error", error: { code: errorCode, message } }));
      ws.close(code, message);
    } catch {
      // the socket is gone already
    }
  }

  /** Live sockets of `accountID` (closing any whose token expired: 4401). */
  private liveSockets(tag?: string): { ws: WebSocket; accountID: string }[] {
    const now = this.now();
    const out: { ws: WebSocket; accountID: string }[] = [];
    for (const ws of this.ctx.getWebSockets(tag)) {
      const t = ws.deserializeAttachment() as SocketTag | null;
      if (!t) continue;
      if (t.exp && t.exp <= now) {
        this.closeWith(ws, 4401, "token_expired", "Access token expired; reconnect.");
        continue;
      }
      out.push({ ws, accountID: t.accountID });
    }
    return out;
  }

  /** `match` message to every socket, each with its own viewer's snapshot. */
  private broadcast(event: MatchEventName): void {
    if (!this.matchRow()) return;
    const byAccount = new Map<string, string>();
    for (const { ws, accountID } of this.liveSockets()) {
      let text = byAccount.get(accountID);
      if (text === undefined) {
        text = JSON.stringify({ type: "match", event, match: this.snapshot(accountID) });
        byAccount.set(accountID, text);
      }
      try {
        ws.send(text);
      } catch {
        // closed meanwhile
      }
    }
  }

  private broadcastRaw(message: unknown): void {
    const text = JSON.stringify(message);
    for (const { ws } of this.liveSockets()) {
      try {
        ws.send(text);
      } catch {
        // closed meanwhile
      }
    }
  }

  private sendTo(accountID: string, message: unknown): void {
    const text = JSON.stringify(message);
    for (const { ws } of this.liveSockets(accountID)) {
      try {
        ws.send(text);
      } catch {
        // closed meanwhile
      }
    }
  }
}
