"""Decision dataset (E0 step 1).

Self-play games of gold_v11 against itself and older gold models (1-ply movers, a
little exploration noise). At each decision: gold_v11 1-ply values of every legal
move; 2-ply values of the top candidates (+ the move actually played). A decision is
a *mistake* when a plausible move (played by an older model, gold_v11's own 1-ply
choice where 2-ply disagrees, or a top-3 near-miss) loses 3-15pp to the 2-ply best.

Also stored, for concept naming and forecasting:
- every decision's sibling afterstates (Pos rows of all legal moves, capped),
- the played trajectory with its future-event vectors (self-play forecast, M4).

Output: training_runs/explain_e0/dataset/part_<k>.npz + decisions_<k>.jsonl
"""
from __future__ import annotations

import argparse
import json
import os
import random
import time
from multiprocessing import Pool

import numpy as np

from explain.core import (Engine, Pos, board_state, move_notation, out_path, DEFAULT_CONFIG, ROOT)
from explain import variant as V
from explain.play import play_ply, event_vector, snapshot, forced_flags, is_race, end_of_ply
from domain.constants import WHITE, BLACK

OLDER = V.OLDER
MAX_SIBLINGS = 40
TOPK_2PLY = 5


def _load_older(eng):
    from ai.checkpoint_io import load_agent_from_checkpoint
    out = {}
    for p in OLDER:
        a, _ = load_agent_from_checkpoint(os.path.join(ROOT, p), eng.config)
        a.board_evaluator.eval()
        out[p] = a
    return out


def run_part(args):
    part, n_games, seed = args
    import torch
    torch.set_num_threads(1)
    rng = random.Random(seed)
    eng = Engine()
    older = _load_older(eng)
    decisions = []
    sib_rows, sib_dec, sib_move = [], [], []
    traj_rows, traj_dec, traj_events = [], [], []
    t0 = time.time()
    dec_id = 0
    for g in range(n_games):
        b = V.initial_board(eng)
        players = {}
        for c in (WHITE, BLACK):
            players[c] = (V.MODEL_TAG, None) if rng.random() < 0.5 else (lambda p: (os.path.basename(p)[:-4], older[p]))(rng.choice(OLDER))
        c = BLACK
        game_recs = []   # (dec_id or -1, mover, pos_row, snap0, record)
        for ply in range(400):
            d1, d2 = rng.randint(1, 6), rng.randint(1, 6)
            moves = eng.legal_moves(b, c, d1, d2)
            if not moves:
                rec, _ = play_ply(eng, b, c, d1, d2)
                game_recs.append((-1, c, None, None, rec))
                c = -c
                continue
            v1 = eng.static_values(b, moves, c)
            order = np.argsort(-np.asarray(v1))
            name, ag = players[c]
            if ag is None:
                played = int(order[0])
            else:
                played = int(np.argmax(ag.evaluate_moves(b, moves, c, lookahead_plies=1)))
            if rng.random() < 0.06 and len(moves) > 1:      # exploration: a random top-5 move
                played = int(order[rng.randrange(min(5, len(moves)))])
            did = -1
            if len(moves) >= 2:
                did = dec_id
                dec_id += 1
                cands = [int(i) for i in order[:TOPK_2PLY]]
                if played not in cands:
                    cands.append(played)
                v2c = eng.twoply_values(b, [moves[i] for i in cands], c)
                best = cands[int(np.argmax(v2c))]
                v2 = {i: v for i, v in zip(cands, v2c)}
                # plausible candidates, in order of preference
                plausible = []
                if played != best:
                    plausible.append((played, "played_" + name))
                if int(order[0]) != best:
                    plausible.append((int(order[0]), "v11_1ply_vs_2ply"))
                for i in order[:3]:
                    plausible.append((int(i), "near_miss_top3"))
                mistake, source = None, None
                for i, src in plausible:
                    loss = v2[best] - v2[i]
                    if i != best and 0.03 <= loss <= 0.15:
                        mistake, source = i, src
                        break
                pos_before = Pos.from_board(b, c)
                sib = [int(i) for i in order[:MAX_SIBLINGS]]
                for i in sib:
                    tok = b.apply(moves[i], c)
                    sib_rows.append(Pos.from_board(b, c).to_row())
                    b.undo(tok)
                    sib_dec.append(did)
                    sib_move.append(i)
                decisions.append({
                    "id": f"{part}:{did}", "part": part, "did": did, "game": g, "ply": ply, "mover": c,
                    "roll": [d1, d2], "state": board_state(b), "pos_before": pos_before.to_row().tolist(),
                    "moves": [[[h.src, h.dst] for h in m.halves] for m in moves],
                    "notation": [move_notation(b, m, c) for m in moves],
                    "v1": [float(x) for x in v1], "cands": cands, "v2": [float(v2[i]) for i in cands],
                    "best": best, "played": played, "player": name, "mistake": mistake, "source": source,
                    "siblings": sib,
                })
            fb, fl = forced_flags(b, c, moves, snapshot(b, c).get("blots", 0))
            bars_before = (V.bar_count(b, c), V.bar_count(b, -c))
            b.apply(moves[played], c)
            rec = {"mover": c, "pass": False, "forced_break": fb, "forced_blot": fl, "n_moves": len(moves),
                   "snap": {c: snapshot(b, c), -c: snapshot(b, -c)}, "race": is_race(b)}
            rec["over"], rec["win_type"] = end_of_ply(b, c)
            if V.FEVGA:
                rec["pins_made"] = 0
            else:
                prev = game_recs[-1][4]["snap"][c]["pins_held"] if game_recs else 0
                rec["pins_made"] = max(0, rec["snap"][c]["pins_held"] - prev)
            if V.PORTES:   # as play_ply: hits = opponent checkers newly on the bar
                rec["bar_before"] = bars_before[0]
                rec["hits_made"] = max(0, rec["snap"][-c]["bar"] - bars_before[1])
            game_recs.append((did, c, Pos.from_board(b, c).to_row(), rec["snap"], rec))
            if rec["over"]:
                break
            c = -c
        # forecast events for every played afterstate of a decision
        recs = [r for (_d, _c, _p, _s, r) in game_recs]
        for t, (did, mover, row, s0, _r) in enumerate(game_recs):
            if did < 0:
                continue
            traj_rows.append(row)
            traj_dec.append(did)
            traj_events.append(event_vector(recs[t + 1:t + 17], mover, s0))
        if g % 5 == 4:
            print(f"[part {part}] game {g + 1}/{n_games} decisions={dec_id} "
                  f"mistakes={sum(1 for d in decisions if d['mistake'] is not None)} {time.time() - t0:.0f}s", flush=True)
    np.savez_compressed(out_path("dataset", f"part_{part}.npz"),
                        sib_rows=np.array(sib_rows, np.int8), sib_dec=np.array(sib_dec, np.int32),
                        sib_move=np.array(sib_move, np.int16), traj_rows=np.array(traj_rows, np.int8),
                        traj_dec=np.array(traj_dec, np.int32), traj_events=np.array(traj_events, bool))
    with open(out_path("dataset", f"decisions_{part}.jsonl"), "w") as f:
        for d in decisions:
            f.write(json.dumps(d) + "\n")
    return part, len(decisions)


def load_all():
    """-> (decisions list, dict of concatenated arrays with global decision indices)."""
    d = out_path("dataset", "x")
    base = os.path.dirname(d)
    decisions, arrays = [], {k: [] for k in ("sib_rows", "sib_dec", "sib_move", "traj_rows", "traj_dec", "traj_events")}
    parts = sorted(int(f[5:-4]) for f in os.listdir(base) if f.startswith("part_") and f.endswith(".npz"))
    for part in parts:
        offset = len(decisions)
        local = {}
        with open(os.path.join(base, f"decisions_{part}.jsonl")) as f:
            for line in f:
                dd = json.loads(line)
                local[dd["did"]] = len(decisions)
                dd["gidx"] = len(decisions)
                decisions.append(dd)
        z = np.load(os.path.join(base, f"part_{part}.npz"))
        for k in arrays:
            v = z[k]
            if k in ("sib_dec", "traj_dec"):
                v = np.array([local[int(x)] for x in v], np.int32)
            arrays[k].append(v)
    arrays = {k: (np.concatenate(v) if v else np.zeros(0)) for k, v in arrays.items()}
    return decisions, arrays


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--games", type=int, default=120)
    ap.add_argument("--workers", type=int, default=2)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--first-part", type=int, default=0)
    ap.add_argument("--games-per-part", type=int, default=10)
    a = ap.parse_args()
    nparts = max(1, a.games // a.games_per_part)
    jobs = [(a.first_part + i, a.games_per_part, a.seed * 1000 + a.first_part + i) for i in range(nparts)
            if not os.path.exists(out_path("dataset", f"part_{a.first_part + i}.npz"))]
    if a.workers == 1:
        for j in jobs:
            print(run_part(j))
    else:
        with Pool(a.workers) as p:
            print(p.map(run_part, jobs))
