"""Shared weighted-dice slider calibration (#282) -> app table, server data, Elo test cases.

    python ios/scripts/make_slider_calibration.py [docs/handicap-slider-282.json]

Reads the summary written by `scripts/slider_calibration.py summarize` (per variant and slider
level 1-4: the favoured side's measured win rate in gold self-play) and writes:

1. `ios/TavliApp/TavliApp/Resources/HandicapTable.json` (merged in place): house Plakoto's
   `weighted_gain:<g>` cells (fixed gain, the only weighted-dice mode since 2026-12-06) beside its other cells, the other variants' under
   `variants.<id>.cells` (Swift `HandicapTable.forVariant`), `sliderSource`.
   `ios/scripts/make_handicap_table.py --slider <json>` keeps them when the table is rebuilt.
2. `server/src/slider-calibration.json`: per variant the level log-odds `[0, s1..s4]` (what
   `server/src/elo-handicap.ts` recommends from), win rates and points per game.
3. `server/test/data/elo-handicap-cases.json`: the shared fixture both `swift test`
   (`EloHandicapTests`) and vitest (`elo-handicap.test.ts`) check: the calibration plus
   reference results of this file's Python implementation (Elo win chance, match <-> game
   conversion, recommended level).

Log-odds shifts are logit(favoured win rate), rounded to 4 decimals once, here, so all three
copies carry the identical numbers. A level whose measured shift is not above the previous
level's (noise) is pooled with it (pool-adjacent-violators, weighted by games), so the shifts
used for the recommendation increase with the level.
"""
import json
import math
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP_TABLE = ROOT / "ios/TavliApp/TavliApp/Resources/HandicapTable.json"
SERVER_DATA = ROOT / "server/src/slider-calibration.json"
CASES = ROOT / "server/test/data/elo-handicap-cases.json"
HOUSE = "plakoto"
LEVELS = 4


MODE = "weighted_gain"           # fixed gain: the one weighted-dice mode (online slider + app)
STRENGTHS = [0.1, 0.2, 0.4, 0.7]  # WeightedDiceMode.fixedGain.strengths / server GAIN_STEPS_PP


def label(g: float) -> str:
    return f"{MODE}:{int(g) if float(g).is_integer() else g}"


def _logit(p: float) -> float:
    p = min(max(p, 1e-6), 1 - 1e-6)
    return math.log(p / (1 - p))


def _monotone(values, weights):
    """Pool-adjacent-violators: the weighted least-squares non-decreasing fit."""
    blocks = [[v, w, 1] for v, w in zip(values, weights)]
    i = 0
    while i < len(blocks) - 1:
        if blocks[i][0] > blocks[i + 1][0]:
            v0, w0, n0 = blocks[i]
            v1, w1, n1 = blocks[i + 1]
            blocks[i] = [(v0 * w0 + v1 * w1) / (w0 + w1), w0 + w1, n0 + n1]
            del blocks[i + 1]
            i = max(i - 1, 0)
        else:
            i += 1
    return [b[0] for b in blocks for _ in range(b[2])]


def calibration(summary: dict) -> dict:
    """{variant: {"logOdds": [0, s1..s4], "favouredWinRate": [...], "pointsPerGame": [...],
    "games": [...], "measuredLogOdds": [...]}} from the summarize output."""
    out = {}
    for v, d in summary["variants"].items():
        rows = sorted((r for r in d["levels"] if r["level"] > 0), key=lambda r: r["level"])
        if [r["level"] for r in rows] != list(range(1, LEVELS + 1)):
            raise ValueError(f"{v}: levels 1..{LEVELS} not all measured")
        measured = [round(_logit(r["favoured_win_rate"]), 4) for r in rows]
        mono = [round(x, 4) for x in _monotone(measured, [r["games"] for r in rows])]
        out[v] = {
            "model": d["model"],
            "logOdds": [0.0] + mono,
            "measuredLogOdds": [0.0] + measured,
            "favouredWinRate": [0.5] + [round(r["favoured_win_rate"], 4) for r in rows],
            "winRateCi95": [[0.5, 0.5]] + [[round(x, 4) for x in r["ci95"]] for r in rows],
            "pointsPerGame": [0.0] + [round(r["points_per_game"], 4) for r in rows],
            "games": [0] + [r["games"] for r in rows],
        }
    return out


# --- reference implementation (Swift EloHandicap / server/src/elo-handicap.ts) ---------------

def win_chance(d: float) -> float:
    return 1 / (1 + 10 ** (-d / 400))


def match_win_chance(p: float, k: int) -> float:
    k = max(k, 1)
    return sum(math.comb(k - 1 + j, j) * p ** k * (1 - p) ** j for j in range(k))


def game_win_chance(m: float, k: int) -> float:
    if k <= 1:
        return m
    lo, hi = 0.0, 1.0
    for _ in range(100):
        mid = 0.5 * (lo + hi)
        if match_win_chance(mid, k) < m:
            lo = mid
        else:
            hi = mid
    return 0.5 * (lo + hi)


def recommend(elo_diff: float, level_log_odds, games_to_win: int = 1) -> dict:
    p_a = game_win_chance(win_chance(elo_diff), games_to_win)
    q = min(max(p_a, 1e-12), 1 - 1e-12)
    logit_a = math.log(q / (1 - q))
    gap = abs(logit_a)
    best = 0
    for lvl in range(len(level_log_odds)):
        if abs(gap - level_log_odds[lvl]) < abs(gap - level_log_odds[best]) - 1e-12:
            best = lvl
    towards_a = logit_a < 0
    adjusted = logit_a + (1 if towards_a else -1) * level_log_odds[best]
    return {"level": 0 if best == 0 else (best if towards_a else -best),
            "gameWinChanceA": p_a, "adjustedGameWinChanceA": 1 / (1 + math.exp(-adjusted))}


ELO_DIFFS = [0, 10, 25, 50, 75, 100, 125, 150, 200, 250, 300, 400, 600, 1000,
             -15, -60, -110, -175, -350]


def cases(cal: dict) -> dict:
    out = {"calibration": {v: c["logOdds"] for v, c in cal.items()},
           "elo": [{"eloDiff": d, "winChance": win_chance(d),
                    "logOdds": d * math.log(10) / 400} for d in ELO_DIFFS],
           "match": [{"gameWinChance": p, "gamesToWin": k, "matchWinChance": match_win_chance(p, k)}
                     for p in (0.3, 0.5, 0.55, 0.62, 0.8) for k in (1, 2, 3)],
           "recommend": []}
    for v, c in cal.items():
        for k in (1, 2):
            for d in ELO_DIFFS:
                out["recommend"].append({"variant": v, "eloDiff": d, "gamesToWin": k,
                                         **recommend(d, c["logOdds"], k)})
    return out


def merge_app_table(table: dict, cal: dict, src: str) -> dict:
    strengths = STRENGTHS
    variants = dict(table.get("variants") or {})
    for v, c in cal.items():
        cells = {label(g): {"logOddsShift": c["logOdds"][i + 1],
                            "favouredWinRate": c["favouredWinRate"][i + 1],
                            "pointsPerGame": c["pointsPerGame"][i + 1],
                            "games": c["games"][i + 1]}
                 for i, g in enumerate(strengths)}
        if v == HOUSE:
            table["cells"].update(cells)
        else:
            variants.setdefault(v, {"cells": {}})["cells"].update(cells)
    table["variants"] = {k: variants[k] for k in sorted(variants)}
    table["sliderSource"] = src
    return table


def main() -> None:
    src = sys.argv[1] if len(sys.argv) > 1 else "docs/handicap-slider-282.json"
    summary = json.loads((ROOT / src).read_text())
    if summary.get("mode") != MODE or summary.get("strengths_pp") != STRENGTHS:
        raise ValueError(f"summary is not {MODE} {STRENGTHS} (the app's / server's fixed-gain steps)")
    cal = calibration(summary)
    table = merge_app_table(json.loads(APP_TABLE.read_text()), cal, src)
    APP_TABLE.write_text(json.dumps(table, indent=2) + "\n")
    SERVER_DATA.write_text(json.dumps(
        {"source": src, "mode": MODE, "mirrored": True,
         "strengthsPP": summary["strengths_pp"], "variants": cal}, indent=1) + "\n")
    CASES.write_text(json.dumps(cases(cal), indent=1) + "\n")
    for v, c in cal.items():
        print(f"{v:17s} log-odds {c['logOdds'][1:]}  (measured {c['measuredLogOdds'][1:]})")
    print(f"Wrote {APP_TABLE.relative_to(ROOT)}, {SERVER_DATA.relative_to(ROOT)}, "
          f"{CASES.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
