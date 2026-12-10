"""E0 step 2: per-decision analyses over a sample of the mistake set.

For each sampled mistake (played/plausible move A vs 2-ply best B, both valued by the
net, i.e. no terminal or exact-race afterstates): L2 attribution + k70, Shapley over
move segments, single-checker edits, the opponent-roll breakdown, smart-feature diffs
(the trivial explainer's inputs).

Output: training_runs/explain_e0/analysis/part_<k>.pkl (list of dicts).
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
from explain import variant as V
from explain.dataset import load_all
from explain.attribution import (after, is_net_position, l2_attribution, roll_breakdown, edits, segments)


def select(decisions, n: int, seed: int = 7, min_gidx: int = 0):
    ms = [d for d in decisions if d["mistake"] is not None and d["gidx"] >= min_gidx]
    rng = random.Random(seed)
    rng.shuffle(ms)
    # stratify: at most 45% from any one source family
    fam = lambda s: s.split("_gold")[0] if s.startswith("played") else s
    out, per = [], {}
    for d in ms:
        f = fam(d["source"])
        if per.get(f, 0) >= 0.45 * n:
            continue
        per[f] = per.get(f, 0) + 1
        out.append(d["gidx"])
        if len(out) >= n:
            break
    return out


def analyze_one(eng: Engine, d) -> dict:
    you = d["mover"]
    a, b = d["mistake"], d["best"]
    bA, bB = after(d, a), after(d, b)
    if not (is_net_position(eng, bA, you) and is_net_position(eng, bB, you)):
        return None
    xA, xB = eng.encode_after(bA, you), eng.encode_after(bB, you)
    att = l2_attribution(eng, xA, xB)
    v2 = dict(zip(d["cands"], d["v2"]))
    res = {
        "gidx": d["gidx"], "id": d["id"], "source": d["source"], "mover": you, "roll": d["roll"],
        "played_idx": a, "best_idx": b, "played": d["notation"][a], "best": d["notation"][b],
        "gap2": v2[b] - v2[a], "gap_static": att["gap_static"], "vA": att["vA"], "vB": att["vB"],
        "attr": att["attr"].astype(np.float32), "hA": att["hA"].astype(np.float32), "hB": att["hB"].astype(np.float32),
        "order": att["order"], "k70": att["k70"], "recovered": att["recovered"], "gross_over_net": att["gross_over_net"],
        "smartA": xA[-V.SMART_N:].astype(np.float32), "smartB": xB[-V.SMART_N:].astype(np.float32),
    }
    res["segments"] = segments(eng, d, a, b)
    res["edits"] = edits(eng, bA, you, att["vA"], att["vB"])
    rb = roll_breakdown(eng, bA, bB, you)
    res["rolls"] = rb
    return res


def run_part(args):
    part, idxs = args
    import torch
    torch.set_num_threads(1)
    eng = Engine()
    decisions, _ = load_all()
    out = []
    t0 = time.time()
    for k, gi in enumerate(idxs):
        r = analyze_one(eng, decisions[gi])
        if r is not None:
            out.append(r)
        if k % 100 == 99:
            print(f"[analyze {part}] {k + 1}/{len(idxs)} kept={len(out)} {time.time() - t0:.0f}s", flush=True)
    with open(out_path("analysis", f"part_{part}.pkl"), "wb") as f:
        pickle.dump(out, f)
    return len(out)


def load_analysis():
    base = os.path.dirname(out_path("analysis", "x"))
    out = []
    for f in sorted(os.listdir(base)):
        if f.endswith(".pkl"):
            with open(os.path.join(base, f), "rb") as fh:
                out += pickle.load(fh)
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=2000)
    ap.add_argument("--workers", type=int, default=2)
    ap.add_argument("--min-gidx", type=int, default=0, help="only decisions from this index on (round 2: the new games)")
    ap.add_argument("--first-part", type=int, default=0, help="output part numbers start here (keeps earlier parts)")
    a = ap.parse_args()
    decisions, _ = load_all()
    idxs = select(decisions, a.n, min_gidx=a.min_gidx)
    print(f"mistakes total={sum(1 for d in decisions if d['mistake'] is not None)} selected={len(idxs)}")
    chunks = [idxs[i::a.workers] for i in range(a.workers)]
    jobs = [(a.first_part + i, c) for i, c in enumerate(chunks)]
    if a.workers == 1:
        print(run_part(jobs[0]))
    else:
        with Pool(a.workers) as p:
            print(p.map(run_part, jobs))
