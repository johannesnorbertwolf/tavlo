"""E0 step 3: paired short rollouts with common dice for ~60 decisions, scored by the
event grammar (explain.play.EVENT_NAMES, 35 events x 4 horizons = 140), with
Benjamini-Hochberg correction per decision.

Output: training_runs/explain_e0/rollouts/part_<k>.pkl  {gidx: {"shifts": rows, ...}}
"""
from __future__ import annotations

import argparse
import os
import pickle
import random
import time
from multiprocessing import Pool

import numpy as np

from explain.core import Engine, out_path
from explain.dataset import load_all
from explain.attribution import after
from explain.play import paired_rollouts, event_shifts


def pick(analysis, n: int = 60, seed: int = 11):
    rng = random.Random(seed)
    pool = [a for a in analysis if a["gap2"] >= 0.03]
    rng.shuffle(pool)
    # spread over gap sizes: 3-5, 5-10, 10-15pp in proportion 2:2:1
    bins = {(0.03, 0.05): int(n * 0.4), (0.05, 0.10): int(n * 0.4), (0.10, 0.151): n - 2 * int(n * 0.4)}
    out = []
    for (lo, hi), k in bins.items():
        out += [a["gidx"] for a in pool if lo <= a["gap2"] < hi][:k]
    return out


def run_part(args):
    part, idxs, pairs, depth = args
    import torch
    torch.set_num_threads(1)
    eng = Engine()
    decisions, _ = load_all()
    res = {}
    t0 = time.time()
    for k, gi in enumerate(idxs):
        d = decisions[gi]
        you = d["mover"]
        bA, bB = after(d, d["mistake"]), after(d, d["best"])
        evp, evb = paired_rollouts(eng, bA, bB, you, n_pairs=pairs, depth=depth, seed=1000 + gi)
        res[gi] = {"shifts": event_shifts(evp, evb), "pairs": pairs, "depth": depth,
                   # seed-stability half split: top event on each half
                   "half": [event_shifts(evp[:pairs // 2], evb[:pairs // 2]),
                            event_shifts(evp[pairs // 2:], evb[pairs // 2:])]}
        print(f"[rollouts {part}] {k + 1}/{len(idxs)} {time.time() - t0:.0f}s", flush=True)
    with open(out_path("rollouts", f"part_{part}.pkl"), "wb") as f:
        pickle.dump(res, f)
    return len(res)


def load_rollouts():
    base = os.path.dirname(out_path("rollouts", "x"))
    out = {}
    for f in sorted(os.listdir(base)):
        if f.endswith(".pkl"):
            with open(os.path.join(base, f), "rb") as fh:
                out.update(pickle.load(fh))
    return out


if __name__ == "__main__":
    from explain.analyze import load_analysis
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=60)
    ap.add_argument("--pairs", type=int, default=300)
    ap.add_argument("--depth", type=int, default=16)
    ap.add_argument("--workers", type=int, default=2)
    ap.add_argument("--min-gidx", type=int, default=0, help="only decisions from this index on (round 2: the new games)")
    ap.add_argument("--first-part", type=int, default=0, help="output part numbers start here (keeps earlier parts)")
    a = ap.parse_args()
    idxs = pick([x for x in load_analysis() if x["gidx"] >= a.min_gidx], a.n)
    print(f"selected {len(idxs)}")
    chunks = [(a.first_part + i, idxs[i::a.workers], a.pairs, a.depth) for i in range(a.workers)]
    if a.workers == 1:
        print(run_part(chunks[0]))
    else:
        with Pool(a.workers) as p:
            print(p.map(run_part, chunks))
