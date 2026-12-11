"""Per-decision analyses for E0 step 2 (played move A vs best move B):

- `l2_attribution`: integrated gradients over the 128 L2 units from A' to B' (sums to
  the static gap) + the smallest k such that copying the top-k |attribution| units of
  B' into A' reproduces 70-130% of the gap (the A1 sparsity measure);
- `roll_breakdown`: the 1-ply opponent-roll channel: per opponent roll, the reply the
  opponent picks after A' and after B', its value and its mechanical effect;
- `edits`: single-checker edits of A' and how much of the gap each closes;
- `segments`: Shapley attribution over the differing checker paths of A and B.

All values are YOUR win probability (the side that just moved), as `Agent` scores.
"""
from __future__ import annotations

from itertools import combinations
from math import factorial
from typing import Dict, List, Optional, Tuple

import numpy as np
import torch

from domain.board import Board
from domain.constants import WHITE
from domain.move import Move, HalfMove
from explain.core import Engine, DICE_OUTCOMES, to_you, from_you, board_from_state
from explain.play import snapshot
from explain import variant as V

# roll-channel groups (rolls of 36 per effect of the opponent's best reply)
#: the per-point list key of a reply effect (pins in Plakoto, hits in Portes; none in Fevga)
POINT_KEY = "hits_your_checker_on" if V.PORTES else "pins_your_checker_on"
ROLL_GROUPS = (("opp_blocks_you", "opp_passes", "opp_makes_point", "opp_wins") if V.FEVGA
               else (POINT_KEY, "opp_passes", "opp_makes_point", "opp_wins"))

L2 = 2


def dec_moves(dec) -> List[Move]:
    return [Move(tuple(HalfMove(s, d) for s, d in m)) for m in dec["moves"]]


def after(dec, idx: int) -> Board:
    b = board_from_state(dec["state"])
    b.apply(dec_moves(dec)[idx], dec["mover"])
    return b


def is_net_position(eng: Engine, b: Board, mover: int) -> bool:
    """True if the afterstate is valued by the net (not terminal, not an exact race)."""
    if V.terminal(b):
        return False
    if b.has_won(mover):
        return False
    return eng.agent._exact_value(b, mover != WHITE) is None


def value_after(eng: Engine, b: Board, mover: int) -> float:
    if V.terminal(b):   # draws and 2-point wins: the ruleset's terminal value
        return eng.ruleset.terminal_value(b, mover)
    if b.has_won(mover):
        return 1.0
    ex = eng.agent._exact_value(b, mover != WHITE)
    if ex is not None:
        return 1.0 - ex
    return float(eng.values(eng.encode_after(b, mover)[None])[0])


# --------------------------------------------------------------------------- L2

def l2_attribution(eng: Engine, xA: np.ndarray, xB: np.ndarray, kmax: int = 20) -> dict:
    tA, tB = torch.from_numpy(xA).float(), torch.from_numpy(xB).float()
    with torch.no_grad():
        hA, hB = eng.acts(tA, L2), eng.acts(tB, L2)
        vA, vB = float(eng.value_from(L2, hA)), float(eng.value_from(L2, hB))
    gap = vB - vA
    attr = eng.ig(L2, hA, hB)
    order = np.argsort(-np.abs(attr))
    k70 = None
    rec = {}
    patched = []
    for k in range(1, kmax + 1):
        hp = hA.clone()
        idx = torch.from_numpy(order[:k].copy())
        hp[idx] = hB[idx]
        patched.append(hp)
    with torch.no_grad():
        vals = eng.value_from(L2, torch.stack(patched)).numpy()
    for k in range(1, kmax + 1):
        r = (vals[k - 1] - vA) / gap if abs(gap) > 1e-9 else 0.0
        rec[k] = float(r)
        if k70 is None and 0.7 <= r <= 1.3:
            k70 = k
    return {"gap_static": gap, "vA": vA, "vB": vB, "attr": attr, "order": order[:kmax].tolist(),
            "k70": k70, "recovered": rec, "hA": hA.numpy(), "hB": hB.numpy(),
            "gross_over_net": float(np.abs(attr).sum() / max(abs(attr.sum()), 1e-9))}


def recover_with_units(eng: Engine, hA: np.ndarray, hB: np.ndarray, units: List[int]) -> Tuple[float, float]:
    """(sufficiency: copy units B'->A', necessity: copy units A'->B') as fractions of the gap."""
    tA, tB = torch.from_numpy(hA), torch.from_numpy(hB)
    p1, p2 = tA.clone(), tB.clone()
    idx = torch.tensor(units, dtype=torch.long)
    p1[idx] = tB[idx]
    p2[idx] = tA[idx]
    with torch.no_grad():
        v = eng.value_from(L2, torch.stack([tA, tB, p1, p2])).numpy()
    gap = v[1] - v[0]
    if abs(gap) < 1e-9:
        return 0.0, 0.0
    return float((v[2] - v[0]) / gap), float((v[1] - v[3]) / gap)


# --------------------------------------------------------------------------- roll channel

def _opp_reply(eng: Engine, b: Board, you: int, d1: int, d2: int):
    """Opponent's best reply (minimising YOUR value) on roll (d1,d2) after your move.
    Returns (your value, reply move or None, board after reply)."""
    opp = -you
    moves = eng.legal_moves(b, opp, d1, d2)
    if not moves:
        return value_on_roll(eng, b, you), None, b.clone()
    vals = []
    xs, slots = [], []
    for k, m in enumerate(moves):
        tok = b.apply(m, opp)
        if V.terminal(b):
            vals.append(eng.ruleset.terminal_value(b, you))
        elif b.has_won(opp):
            vals.append(0.0)
        else:
            ex = eng.agent._exact_value(b, you == WHITE)
            if ex is not None:
                vals.append(ex)
            else:
                vals.append(None)
                xs.append(eng.enc.encode_board(b, is_whites_turn=(you == WHITE)))
                slots.append(k)
        b.undo(tok)
    if xs:
        with torch.no_grad():
            nv = torch.sigmoid(eng.net.forward_logits(torch.from_numpy(np.stack(xs)).float())).squeeze(1).numpy()
        for s, v in zip(slots, nv):
            vals[s] = float(v)
    j = int(np.argmin(vals))
    nb = b.clone()
    nb.apply(moves[j], opp)
    return vals[j], moves[j], nb


def value_on_roll(eng: Engine, b: Board, you: int) -> float:
    """YOUR value with you on roll (after an opponent pass)."""
    if V.terminal(b):
        return eng.ruleset.terminal_value(b, you)
    if b.has_won(you):
        return 1.0
    ex = eng.agent._exact_value(b, you == WHITE)
    if ex is not None:
        return ex
    with torch.no_grad():
        return float(torch.sigmoid(eng.net.forward_logits(
            torch.from_numpy(eng.enc.encode_board(b, is_whites_turn=(you == WHITE))[None]).float())))


def _reply_effect(b_before: Board, b_after: Board, you: int, move) -> Dict:
    """Mechanical effect of the opponent's reply on one ply."""
    opp = -you
    if V.FEVGA:
        # Fevga: nothing is hit or pinned; the reply can block you (more of your checkers
        # behind a 4+ block of its points), make a point, win; or it has to pass
        if move is None:
            return {"opp_passes": True, "opp_blocks_you": False, "opp_wins": False, "opp_makes_point": False}
        s0, s1 = snapshot(b_before, opp), snapshot(b_after, opp)
        y0, y1 = snapshot(b_before, you), snapshot(b_after, you)
        return {"opp_passes": False, "opp_blocks_you": y1["behind_prime"] > y0["behind_prime"],
                "opp_wins": b_after.has_won(opp), "opp_makes_point": s1["held"] > s0["held"]}
    if move is None:
        return {"opp_passes": True, POINT_KEY: [], "opp_wins": False, "opp_makes_point": False}
    s0, s1 = snapshot(b_before, opp), snapshot(b_after, opp)
    if V.PORTES:
        # your blots the reply hits (your points, from the slots that changed hands)
        hit_pts = [to_you(i, you) for i in range(1, 25)
                   if b_before.p[i] * you == 1 and b_after.p[i] * you <= 0
                   and b_after.bar(you) > b_before.bar(you)]
        return {"opp_passes": False, POINT_KEY: sorted(hit_pts), "opp_wins": b_after.has_won(opp),
                "opp_makes_point": s1["held"] > s0["held"]}
    pinned_pts = []
    for i in range(1, 25):
        if b_after.pinned[i] and b_after.color[i] == opp and not (b_before.pinned[i] and b_before.color[i] == opp):
            pinned_pts.append(to_you(i, you))
    return {"opp_passes": False, "pins_your_checker_on": pinned_pts, "opp_wins": b_after.has_won(opp),
            "opp_makes_point": s1["held"] > s0["held"], "frees_its_checker": s1["trapped"] < s0["trapped"]}


def roll_breakdown(eng: Engine, bA: Board, bB: Board, you: int) -> dict:
    rows = []
    for (i, j, w) in DICE_OUTCOMES:
        vA, mA, aA = _opp_reply(eng, bA.clone(), you, i, j)
        vB, mB, aB = _opp_reply(eng, bB.clone(), you, i, j)
        rows.append({"roll": f"{max(i, j)}{min(i, j)}", "w36": round(w * 36), "vA": vA, "vB": vB,
                     "effA": _reply_effect(bA, aA, you, mA), "effB": _reply_effect(bB, aB, you, mB)})
    gap2 = sum(r["w36"] / 36 * (r["vB"] - r["vA"]) for r in rows)

    def count(eff_key, which):
        return sum(r["w36"] for r in rows if bool(r[which][eff_key]))

    groups = {}
    for key in ROLL_GROUPS:
        groups[key] = {"played": count(key, "effA"), "best": count(key, "effB")}
    # pins by point (your coordinates)
    pin_pts = {}
    for r in rows:
        for side, k in (("played", "effA"), ("best", "effB")):
            for p in r[k].get(POINT_KEY, []):
                pin_pts.setdefault(p, {"played": 0, "best": 0})[side] += r["w36"]
    return {"rows": rows, "gap_2ply_recomputed": gap2, "groups": groups, "pins_by_point": pin_pts}


# --------------------------------------------------------------------------- edits

def edits(eng: Engine, bA: Board, you: int, vA: float, vB: float, max_report: int = 5) -> dict:
    """Move one of YOUR free checkers in A' from p to q (q empty or yours); rank by recovery."""
    gap = vB - vA
    cands, xs = [], []
    for i in range(1, 25):
        if bA.color[i] != you or bA.n[i] == 0:
            continue
        for j in range(1, 25):
            if j == i or (bA.n[j] > 0 and bA.color[j] != you):
                continue
            b = bA.clone()
            # move one top checker i -> j without pins
            b.apply_half(i, j, you)
            if not is_net_position(eng, b, you):
                continue
            cands.append((to_you(i, you), to_you(j, you)))
            xs.append(eng.encode_after(b, you))
    if not xs:
        return {"best": None, "top": []}
    v = eng.values(np.stack(xs))
    rec = (v - vA) / gap if abs(gap) > 1e-9 else np.zeros_like(v)
    out = [{"from": a, "to": c, "recovers": float(r), "value": float(vv)} for (a, c), r, vv in zip(cands, rec, v)]
    good = [e for e in out if e["recovers"] >= 0.7]
    good.sort(key=lambda e: (abs(e["from"] - e["to"]), -e["recovers"]))
    top = sorted(out, key=lambda e: -e["recovers"])[:max_report]
    return {"best": good[0] if good else None, "n_closing": len(good), "top": top}


# --------------------------------------------------------------------------- segments

def paths(move: Move) -> List[Tuple[int, int]]:
    """Checker paths (src, final dst): chained halves are merged."""
    ps: List[List[int]] = []
    for h in move.halves:
        for p in ps:
            if p[1] == h.src and p[2]:
                p[1] = h.dst
                break
        else:
            ps.append([h.src, h.dst, True])
    return [(a, b) for a, b, _ in ps]


def segments(eng: Engine, dec, a_idx: int, b_idx: int) -> dict:
    you = dec["mover"]
    mv = dec_moves(dec)
    pa, pb = paths(mv[a_idx]), paths(mv[b_idx])
    shared = []
    rb = list(pb)
    a_only = []
    for p in pa:
        if p in rb:
            rb.remove(p)
            shared.append(p)
        else:
            a_only.append(p)
    b_only = rb
    players = [("A", p) for p in a_only] + [("B", p) for p in b_only]
    n = len(players)
    if n == 0 or n > 8:
        return {"segments": [], "note": "identical or too many"}
    base = board_from_state(dec["state"])
    vals = {}
    for r in range(n + 1):
        for S in combinations(range(n), r):
            Sset = set(S)
            apply = list(shared)
            for k, (who, p) in enumerate(players):
                if (who == "A" and k not in Sset) or (who == "B" and k in Sset):
                    apply.append(p)
            b = base.clone()
            ok = True
            for (s, d) in apply:
                if b.n[s] == 0 or b.color[s] != you or (0 < d < 25 and b.n[d] > 0 and b.color[d] != you and (b.n[d] > 1 or b.pinned[d] or V.FEVGA)):
                    ok = False
                    break
                b.apply_half(s, d, you)
            vals[frozenset(S)] = value_after(eng, b, you) if ok else None
    if any(v is None for v in vals.values()):
        # fall back: drop invalid coalitions by treating them as the mean of their neighbours
        valid = {k: v for k, v in vals.items() if v is not None}
        if frozenset() not in valid or frozenset(range(n)) not in valid:
            return {"segments": [], "note": "invalid hybrids"}
        for k in vals:
            if vals[k] is None:
                near = [valid[j] for j in valid if len(j ^ k) == 1]
                vals[k] = float(np.mean(near)) if near else valid[frozenset()]
    phi = np.zeros(n)
    for k in range(n):
        for r in range(n):
            for S in combinations([j for j in range(n) if j != k], r):
                wgt = factorial(r) * factorial(n - r - 1) / factorial(n)
                phi[k] += wgt * (vals[frozenset(S) | {k}] - vals[frozenset(S)])

    def fmt(p):
        s, d = p
        src = "bar" if V.PORTES and s in (0, 25) else to_you(s, you)
        return f"{src}/{'off' if d in (0, 25) else to_you(d, you)}"
    segs = [{"who": "played" if who == "A" else "best", "path": fmt(p),
             "pp": float(phi[k] * 100)} for k, (who, p) in enumerate(players)]
    return {"segments": segs, "shared": [fmt(p) for p in shared],
            "gap_check": float(vals[frozenset(range(n))] - vals[frozenset()])}
