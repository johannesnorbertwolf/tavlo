// Names (#303, REFERENCE.md "Names and search"): every player has one self-chosen name —
// what others see and search for (no separate handle). The rule (mirrored by Swift
// `NameRule`): NFC, whitespace runs → one space, trimmed; 3–20 code points of letters (any
// script, marks after a letter), decimal digits, space, `_ - .`, and ZWNJ between letters
// (Persian); at least one letter or digit. Unique ignoring case and accents: `name_key`
// (NFKD, marks and ZWNJ dropped, lower case, final sigma → σ, Arabic yeh / kaf → Persian)
// carries a UNIQUE index, so of two players taking one name at once exactly one UPDATE
// succeeds and the other gets 409 `name_taken`. Reserved words are refused. `name_key` is
// NULL until the player chose: such an account can't play online (403 `name_required`),
// can't be found and isn't in anyone's people list.

import { NAME_MAX, NAME_MIN, type NameAvailability, RESERVED_NAMES } from "./api";
import { HttpError, json } from "./http";
import type { RouteContext } from "./routes";

const RESERVED = new Set<string>(RESERVED_NAMES);

const LETTER = /^\p{L}$/u;
const MARK = /^\p{M}$/u;
const DIGIT = /^\p{Nd}$/u;
const ZWNJ = "‌";

export type NameProblem = "invalid" | "reserved";

/** NFC, whitespace runs → one space, trimmed (what the server stores, if valid). */
export function normalizeName(raw: string): string {
  return raw.normalize("NFC").replace(/\s+/gu, " ").trim();
}

/** The uniqueness + search key: ignores case and accents (and ZWNJ). */
export function nameKey(name: string): string {
  return normalizeName(name)
    .normalize("NFKD")
    .replace(/[\p{M}‌]/gu, "")
    .toLowerCase()
    .replace(/ς/g, "σ")
    .replace(/ي/g, "ی")
    .replace(/ك/g, "ک")
    .normalize("NFC");
}

/** Why the normalized `name` can't be anyone's (null = fine as far as the rule goes). */
export function nameProblem(name: string): NameProblem | null {
  const chars = [...name];
  if (chars.length < NAME_MIN || chars.length > NAME_MAX) return "invalid";
  let letterOrDigit = false;
  for (let i = 0; i < chars.length; i++) {
    const c = chars[i]!;
    if (LETTER.test(c) || DIGIT.test(c)) {
      letterOrDigit = true;
    } else if (MARK.test(c)) {
      if (i === 0) return "invalid";
    } else if (c === ZWNJ) {
      // Only inside a word: a letter (or its mark) on both sides.
      const before = chars[i - 1];
      const after = chars[i + 1];
      if (!before || !after || !(LETTER.test(before) || MARK.test(before)) || !LETTER.test(after)) return "invalid";
    } else if (c !== " " && c !== "_" && c !== "-" && c !== ".") {
      return "invalid";
    }
  }
  if (!letterOrDigit) return "invalid";
  const compact = nameKey(name).replace(/[ _.\-]/g, "");
  if (RESERVED.has(compact) || compact.startsWith("tavtav")) return "reserved";
  return null;
}

function refuse(problem: NameProblem): never {
  throw new HttpError(
    "bad_request",
    problem === "reserved" ? "That name is reserved." : "Names are 3–20 letters, digits, spaces or _ - .",
    { path: "displayName" },
  );
}

/**
 * The account takes `raw` as its name (first choice or a change, any time). 400 for the
 * rule, 409 `name_taken` when someone else has it (also when two race for it). Returns the
 * stored name. Keeping one's own name in another spelling ("alex" → "Alex") is allowed.
 */
export async function setName(env: Env, accountID: string, raw: string): Promise<string> {
  const name = normalizeName(raw);
  const problem = nameProblem(name);
  if (problem) refuse(problem);
  try {
    const res = await env.DB.prepare("UPDATE accounts SET display_name = ?, name_key = ? WHERE id = ?")
      .bind(name, nameKey(name), accountID)
      .run();
    if (res.meta.changes !== 1) throw new HttpError("unauthorized", "Account no longer exists.");
  } catch (e) {
    if (e instanceof HttpError) throw e;
    if (String(e).includes("UNIQUE")) throw new HttpError("name_taken", "Someone else has that name.", { path: "displayName" });
    throw e;
  }
  return name;
}

/**
 * The names of these accounts, for playing online. Every one must have chosen its name:
 * `requireChosen` (the caller) → 403 `name_required`; the others are simply left out.
 * A missing caller account → 401.
 */
export async function playingNames(env: Env, requireChosen: string, others: string[] = []): Promise<Map<string, string>> {
  const ids = [requireChosen, ...others];
  const { results } = await env.DB.prepare(
    `SELECT id, display_name, name_key FROM accounts WHERE id IN (${ids.map(() => "?").join(", ")})`,
  )
    .bind(...ids)
    .all<{ id: string; display_name: string; name_key: string | null }>();
  const me = results.find((r) => r.id === requireChosen);
  if (!me) throw new HttpError("unauthorized", "Account no longer exists.");
  if (me.name_key === null) throw new HttpError("name_required", "Choose your name before playing online.");
  const out = new Map<string, string>();
  for (const r of results) if (r.name_key !== null) out.set(r.id, r.display_name);
  return out;
}

/** GET /v1/names/{name} — whether the caller could take it (the name prompt's live check). */
export async function checkName(rc: RouteContext): Promise<Response> {
  if (!rc.auth) throw new HttpError("unauthorized", "Sign in first.");
  const name = normalizeName(rc.params.name ?? "").slice(0, 64);
  const body: NameAvailability = { name, available: false };
  const problem = nameProblem(name);
  if (problem) {
    body.reason = problem;
    return json(body);
  }
  const owner = await rc.env.DB.prepare("SELECT id FROM accounts WHERE name_key = ?")
    .bind(nameKey(name))
    .first<{ id: string }>();
  if (owner && owner.id === rc.auth.accountID) {
    body.available = true; // already yours (another spelling of it may still be chosen)
    body.reason = "yours";
  } else if (owner) body.reason = "taken";
  else body.available = true;
  return json(body);
}
