// The app's version from `X-Tavtav-Client: ios/1.0.3 (412)` and the server's minimum
// (`MIN_CLIENT_VERSION`, REFERENCE.md "Minimum app version"). Below it, /v1 answers 426
// `upgrade_required` (the app shows "Please update the app to play online.").

/** [major, minor, patch] of a dotted version ("1.0.3", "1.1" = 1.1.0); null if unreadable. */
export function parseVersion(text: string | null | undefined): number[] | null {
  const m = /^(\d+)(?:\.(\d+))?(?:\.(\d+))?$/.exec((text ?? "").trim());
  if (!m) return null;
  return [Number(m[1]), Number(m[2] ?? 0), Number(m[3] ?? 0)];
}

/** The version in a client header ("ios/1.0.3 (412)" → [1, 0, 3]); null if unreadable. */
export function clientVersion(header: string | null | undefined): number[] | null {
  const m = /^[a-z]+\/([0-9.]+)/i.exec((header ?? "").trim());
  return m ? parseVersion(m[1]) : null;
}

/**
 * True when the client header names a version below `minimum`. No minimum (empty), or a
 * request without a readable header (scripts, the web pages), is never refused.
 */
export function isBelowMinimum(header: string | null | undefined, minimum: string | undefined): boolean {
  const min = parseVersion(minimum);
  const have = clientVersion(header);
  if (!min || !have) return false;
  for (let i = 0; i < 3; i++) {
    if (have[i]! !== min[i]!) return have[i]! < min[i]!;
  }
  return false;
}

/** The new-match starter rule while a minimum is set: every device then knows "loser". */
export function starterRuleFor(minimum: string | undefined): "loser" | null {
  return parseVersion(minimum) ? "loser" : null;
}
