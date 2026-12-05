"""Shared weighted-dice slider calibration (#282): win-chance shift per slider level, per variant.

The online game's one handicap is the two-sided slider (#272): weighted dice, mode hybrid, levels
1-4 favouring one side (g = HYBRID_STEPS_PP = 0.1 / 0.2 / 0.35 / 0.5 win-chance pp per roll), the
bend mirrored onto the other side's rolls (#271), g and sigma_floor divided by the variant's
max_points - exactly `server/src/dice.ts` and `HandicapDice.swift`. This measures, per online
variant, how much each level moves the favoured side's win chance (and points per game) in gold
self-play with the handicap harness (`ai/handicap_sweep.py`: 1-ply, paired duplicate dice, each
pair = the same seed with the handicapped side White then Black; the weighted-dice oracle is the
agent's 1-ply `roll_values`, the same per-roll values the app sends the server).

    python scripts/slider_calibration.py run [--mode hybrid|gain] [--pairs-per-chunk 500] [--chunks 4] [--workers 6]
                                             [--variants plakoto,plakoto_standard,portes,fevga]
    python scripts/slider_calibration.py summarize [--out docs/handicap-slider-282]

`run` is resumable: chunk k (seeds k*P .. k*P+P-1, the same seeds for every level and variant)
of each variant is written to training_runs/slider_calibration/<variant>_c<k>.json and skipped
when present. Chunks interleave variants, so a partial run already covers all of them.
`summarize` pools the chunks and writes <out>.json / <out>.md: per variant and level the favoured
side's win rate with its 95% CI (per-pair standard error), the log-odds shift logit(rate), points
per game, and a least-squares fit of the log-odds shift against the level's g (through the origin).
"""

import argparse
import glob
import json
import math
import os
import sys
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, ROOT)

from ai.handicap_sweep import run_cells  # noqa: E402
from domain.handicap import GAIN_STEPS_PP, HYBRID_STEPS_PP  # noqa: E402

CONFIGS = {
    "plakoto": "config/config.yml",
    "plakoto_standard": "config/config-plakoto-standard.yml",
    "portes": "config/config-portes.yml",
    "fevga": "config/config-fevga.yml",
}
# `--mode`: hybrid (the original #282 run) or gain (fixed gain, the user's pick on 2026-12-05).
MODES = {"hybrid": ("weighted_hybrid", HYBRID_STEPS_PP, "slider_calibration"),
         "gain": ("weighted_gain", GAIN_STEPS_PP, "slider_calibration_gain")}
KIND, STEPS_PP, _RAW_NAME = MODES["hybrid"]
RAW_DIR = os.path.join(ROOT, "training_runs", _RAW_NAME)

# Level L (1..4) = cell <kind>:g_L with the handicapped side = the slider's OTHER side.
LEVEL_CELLS = [()] + [((KIND, g),) for g in STEPS_PP]


def set_mode(mode: str) -> None:
    """Switch the module to `mode` (its cells, strengths and raw-chunk folder)."""
    global KIND, STEPS_PP, RAW_DIR, LEVEL_CELLS
    KIND, STEPS_PP, name = MODES[mode]
    RAW_DIR = os.path.join(ROOT, "training_runs", name)
    LEVEL_CELLS = [()] + [((KIND, g),) for g in STEPS_PP]


def _chunk_path(variant: str, k: int) -> str:
    return os.path.join(RAW_DIR, f"{variant}_c{k}.json")


def cmd_run(args) -> None:
    from config.config_loader import ConfigLoader
    os.makedirs(RAW_DIR, exist_ok=True)
    variants = args.variants.split(",")
    for k in range(args.chunks):
        for v in variants:
            path = _chunk_path(v, k)
            if os.path.exists(path):
                continue
            cfg_path = os.path.join(ROOT, CONFIGS[v])
            cfg = ConfigLoader(cfg_path)
            model = cfg.get_gold_model_path()
            print(f"[{time.strftime('%H:%M:%S')}] {v} chunk {k}: {len(LEVEL_CELLS)} cells x "
                  f"{args.pairs_per_chunk} pairs, model {model}", flush=True)
            res = run_cells(LEVEL_CELLS, args.pairs_per_chunk, model, cfg_path, args.workers,
                            base_seed=k * args.pairs_per_chunk, progress=False)
            out = {"variant": v, "model": model, "chunk": k, "pairs": args.pairs_per_chunk,
                   "levels": {}}
            for level, cell in enumerate(LEVEL_CELLS):
                out["levels"][str(level)] = [
                    {"seed": r["seed"], "h": r["h"], "pts": r["pts"],
                     "plies": [r["a"]["plies"], r["b"]["plies"]],
                     "capped": sum(1 for g in (r["a"], r["b"]) if g["winner"] is None
                                   and g["plies"] >= 1500)}
                    for r in res[cell]]
            base = out["levels"]["0"]
            if any(r["h"] != 1.0 or r["pts"] != 0 for r in base):
                raise AssertionError(f"{v}: baseline pairs not symmetric")
            tmp = path + ".tmp"
            with open(tmp, "w") as f:
                json.dump(out, f)
            os.replace(tmp, path)
            print(f"[{time.strftime('%H:%M:%S')}] {v} chunk {k} done", flush=True)


def _stats(xs):
    n = len(xs)
    m = sum(xs) / n
    var = sum((x - m) ** 2 for x in xs) / (n - 1) if n > 1 else 0.0
    return m, math.sqrt(var / n)


def _logit(p: float) -> float:
    return math.log(p / (1 - p))


def summarize(raw_dir: str = None) -> dict:
    raw_dir = raw_dir or RAW_DIR
    by_variant = {}
    for path in sorted(glob.glob(os.path.join(raw_dir, "*_c*.json"))):
        d = json.load(open(path))
        vv = by_variant.setdefault(d["variant"], {"model": d["model"], "levels": {}})
        for lvl, pairs in d["levels"].items():
            vv["levels"].setdefault(int(lvl), []).extend(pairs)
    out = {"source": "scripts/slider_calibration.py (gold self-play, 1-ply, paired duplicate dice)",
           "mode": KIND, "mirrored": True,
           "strengths_pp": list(STEPS_PP), "variants": {}}
    for v in CONFIGS:
        if v not in by_variant:
            continue
        vv = by_variant[v]
        levels = []
        for lvl in sorted(vv["levels"]):
            pairs = vv["levels"][lvl]
            # Favoured side = the handicapped side's opponent: rate = 1 - h/2, points = -pts/2.
            rate, se = _stats([1 - p["h"] / 2 for p in pairs])
            ppg, pse = _stats([-p["pts"] / 2 for p in pairs])
            plies = [x for p in pairs for x in p["plies"]]
            row = {"level": lvl, "strength_pp": 0.0 if lvl == 0 else STEPS_PP[lvl - 1],
                   "pairs": len(pairs), "games": 2 * len(pairs),
                   "favoured_win_rate": rate, "ci95": [rate - 1.96 * se, rate + 1.96 * se],
                   "se": se, "log_odds_shift": _logit(rate) if 0 < rate < 1 else None,
                   "log_odds_se": se / (rate * (1 - rate)) if 0 < rate < 1 else None,
                   "points_per_game": ppg, "points_ci95": [ppg - 1.96 * pse, ppg + 1.96 * pse],
                   "points_se": pse, "mean_plies": sum(plies) / len(plies),
                   "capped_games": sum(p.get("capped", 0) for p in pairs)}
            levels.append(row)
        # Weighted LSQ through the origin: log_odds_shift ~= slope * g (g in pp per roll).
        num = den = 0.0
        for r in levels:
            if r["level"] == 0 or not r["log_odds_se"]:
                continue
            w = 1 / r["log_odds_se"] ** 2
            num += w * r["strength_pp"] * r["log_odds_shift"]
            den += w * r["strength_pp"] ** 2
        slope = num / den if den else None
        out["variants"][v] = {"model": vv["model"], "levels": levels,
                              "fit": {"log_odds_per_pp": slope,
                                      "fitted_log_odds": [None if slope is None else slope * g
                                                          for g in [0.0] + list(STEPS_PP)]}}
    return out


def to_markdown(s: dict) -> str:
    lines = ["| variant | level (g pp/roll) | favoured win % [95% CI] | Δ win pp | log-odds shift "
             "(fit) | points/game [95% CI] | games | mean plies |",
             "|---|---|---|---|---|---|---|---|"]
    for v, d in s["variants"].items():
        fit = d["fit"]["fitted_log_odds"]
        for r in d["levels"]:
            lo, hi = r["ci95"]
            plo, phi = r["points_ci95"]
            if r["level"] == 0:
                lshift = "0"
            elif r["log_odds_shift"] is None or fit[r["level"]] is None:
                lshift = "n/a"
            else:
                lshift = f"{r['log_odds_shift']:+.3f} ({fit[r['level']]:+.3f})"
            lines.append(
                f"| {v} | {r['level']} ({r['strength_pp']}) | {100*r['favoured_win_rate']:.1f} "
                f"[{100*lo:.1f}, {100*hi:.1f}] | {100*(r['favoured_win_rate']-0.5):+.1f} | {lshift} "
                f"| {r['points_per_game']:+.3f} [{plo:+.3f}, {phi:+.3f}] | {r['games']} "
                f"| {r['mean_plies']:.0f} |")
    return "\n".join(lines)


def cmd_summarize(args) -> None:
    s = summarize()
    with open(args.out + ".json", "w") as f:
        json.dump(s, f, indent=1)
    md = to_markdown(s)
    with open(args.out + ".md", "w") as f:
        f.write("# Shared weighted-dice slider calibration (#282)\n\n"
                "Generated by `scripts/slider_calibration.py summarize`; method in ai/REFERENCE.md "
                "(\"Slider calibration\").\n\n" + md + "\n")
    print(md)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--pairs-per-chunk", type=int, default=500)
    r.add_argument("--chunks", type=int, default=4)
    r.add_argument("--workers", type=int, default=6)
    r.add_argument("--variants", default=",".join(CONFIGS))
    r.set_defaults(fn=cmd_run)
    s = sub.add_parser("summarize")
    s.add_argument("--out", default=os.path.join(ROOT, "docs", "handicap-slider-282"))
    s.set_defaults(fn=cmd_summarize)
    for sp in (r, s):
        sp.add_argument("--mode", choices=sorted(MODES), default="hybrid",
                        help="weighted-dice mode to measure (gain = fixed gain)")
    a = ap.parse_args()
    set_mode(a.mode)
    a.fn(a)


if __name__ == "__main__":
    main()
