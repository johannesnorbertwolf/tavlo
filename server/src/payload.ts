// The one thing the server reads from the opaque match payload (#286, REFERENCE.md
// "Server dice"): each ply's dice, `games[g].plies[p].die1 / die2`, to check them against
// the roll log. Nothing else in the `OnlineMatchPayload` is interpreted.

import { MAX_PAYLOAD_BYTES } from "./api";

/** Per game, each ply's `[die1, die2]`. */
export type PlyDice = [number, number][][];

export class PayloadError extends Error {
  constructor(
    message: string,
    readonly tooLarge = false,
  ) {
    super(message);
    this.name = "PayloadError";
  }
}

function decodeBase64(b64: string): Uint8Array {
  let bin: string;
  try {
    bin = atob(b64);
  } catch {
    throw new PayloadError("data is not base64.");
  }
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

/** Decoded size check (the schema bounds only the base64 length). */
export function checkPayloadSize(b64: string): void {
  if (decodeBase64(b64).length > MAX_PAYLOAD_BYTES) throw new PayloadError("data is over 64 KiB.", true);
}

const isDie = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v >= 1 && v <= 6;

/** The plies' dice of a base64 `OnlineMatchPayload` (null data = no games). */
export function readPlyDice(b64: string | null): PlyDice {
  if (b64 === null) return [];
  let payload: unknown;
  try {
    payload = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(decodeBase64(b64)));
  } catch (e) {
    if (e instanceof PayloadError) throw e;
    throw new PayloadError("data is not a JSON match payload.");
  }
  const games = (payload as { games?: unknown } | null)?.games;
  if (games === undefined) {
    // A v1 payload (flat `plies`) is one game; the server never sees one, but read it.
    const plies = (payload as { plies?: unknown } | null)?.plies;
    return plies === undefined ? [] : [readPlies(plies, 0)];
  }
  if (!Array.isArray(games)) throw new PayloadError("data.games is not a list.");
  return games.map((g, i) => readPlies((g as { plies?: unknown } | null)?.plies ?? [], i));
}

function readPlies(plies: unknown, game: number): [number, number][] {
  if (!Array.isArray(plies)) throw new PayloadError(`data.games[${game}].plies is not a list.`);
  return plies.map((ply, p) => {
    const d1 = (ply as { die1?: unknown } | null)?.die1;
    const d2 = (ply as { die2?: unknown } | null)?.die2;
    if (!isDie(d1) || !isDie(d2)) throw new PayloadError(`data.games[${game}].plies[${p}] has no valid dice.`);
    return [d1, d2];
  });
}

/** What `rewindLastPly` removed: the ply's game and index (its roll row stays). */
export interface Rewound {
  data: string;
  gameIndex: number;
  plyIndex: number;
}

function encodeBase64(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

/**
 * #317 take back: the payload without the last ply of its last game, everything else
 * (colours, dice slider, finished games, unknown keys) untouched and any `liveTurn`
 * dropped. `null` when there is nothing safe to take back: no game, the last game has no
 * ply yet, or it is over (a winner / draw / resignation: finishing a game also starts the
 * next one, which is never rewound).
 */
export function rewindLastPly(b64: string | null): Rewound | null {
  if (b64 === null) return null;
  let payload: Record<string, unknown>;
  try {
    payload = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(decodeBase64(b64))) as Record<string, unknown>;
  } catch {
    return null;
  }
  const games = payload?.games;
  if (!Array.isArray(games) || games.length === 0) return null;
  const gameIndex = games.length - 1;
  const game = games[gameIndex] as { plies?: unknown; winnerRaw?: unknown; drawn?: unknown; resigned?: unknown } | null;
  if (!game || !Array.isArray(game.plies) || game.plies.length === 0) return null;
  if (game.winnerRaw || game.drawn === true || game.resigned === true) return null;
  const plies = game.plies.slice(0, -1);
  game.plies = plies;
  delete payload.liveTurn;
  return { data: encodeBase64(JSON.stringify(payload)), gameIndex, plyIndex: plies.length };
}
