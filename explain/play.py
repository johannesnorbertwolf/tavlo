"""Playing plies with full bookkeeping, the mechanical event grammar, and paired
short rollouts with common dice.

A ply record keeps, for the side that moved: whether it had to pass, whether EVERY
legal move broke one of its held points / left a new blot (forced events = timing
pressure in mechanical form), and a snapshot of both sides after the ply.
Events are predicates over a trajectory window of h plies (see `EVENTS`).
"""
from __future__ import annotations

import random
from typing import Dict, List, Optional, Tuple

import numpy as np
import torch

from domain.board import Board
from domain.constants import WHITE
from explain.core import Engine
from explain import variant as V

# ---------------------------------------------------------------------------- snapshots

SNAP_KEYS = ("held", "blots", "pins_held", "trapped", "start", "max_prime", "borne",
             "home_held", "pips", "rear")


def _start_index(color: int) -> int:
    return 1 if color == WHITE else 24


def snapshot(b: Board, c: int) -> Dict[str, int]:
    """Mechanical state of side c (rules-level counts only)."""
    if V.FEVGA:
        return V.fevga_snapshot(b, c)
    held = blots = pins_held = trapped = home_held = 0
    run = best = 0
    pips = 0
    rear = None
    order = range(1, 25) if c == WHITE else range(24, 0, -1)
    k = 0
    for i in order:
        k += 1                                   # k = steps along c's path (1 = c's start)
        n, col, pin = b.n[i], b.color[i], b.pinned[i]
        mine = n if col == c else 0
        if col == c and mine >= 1:
            if rear is None:
                rear = k
            pips += mine * (25 - k)
            if pin:
                pins_held += 1
        if col == -c and pin:
            trapped += 1
            pips += 25 - k
            if rear is None:
                rear = k
        if mine >= 2 or (mine == 1 and pin):
            held += 1
            run += 1
            best = max(best, run)
            if k >= 19:
                home_held += 1
        else:
            run = 0
        if mine == 1 and not pin:
            blots += 1
    s = _start_index(c)
    start = b.n[s] if b.color[s] == c else 0
    out = {"held": held, "blots": blots, "pins_held": pins_held, "trapped": trapped,
           "start": start, "max_prime": best, "borne": b.borne_off[c],
           "home_held": home_held, "pips": pips, "rear": rear or 25}
    if V.STD:   # c's mother (last checker on c's start) is pinned by the opponent
        out["mother_pinned"] = int(b.pinned[s] and b.color[s] == -c)
    if V.PORTES:
        # bar = c's checkers on the bar (25 pips each, behind c's start: rear 0);
        # back = c's checkers still in the opponent's home (c's path 1..6) or on the bar
        bar = b.bar(c)
        out["bar"] = bar
        out["pips"] += 25 * bar
        if bar:
            out["rear"] = 0
        home_o = range(1, 7) if c == WHITE else range(24, 18, -1)
        out["back"] = bar + sum(b.n[i] for i in home_o if b.color[i] == c)
    return out


def end_of_ply(b: Board, c: int):
    """(over, win_type) right after c moved. win_type: Plakoto "startpin" / "bearoff";
    Fevga "double" / "single"; standard Plakoto "mother" (2 points), "double" (bear-off,
    the loser has none off), "single", or "draw" (both mothers pinned)."""
    if V.PORTES:
        if not b.has_won(c):
            return False, None
        return True, ("double" if b.borne_off[-c] == 0 else "single")
    if V.STD:
        if b.is_draw():
            return True, "draw"
        if b.mother_win(c):
            return True, "mother"
        if b.all_borne_off(c):
            return True, ("double" if b.borne_off[-c] == 0 else "single")
        return False, None
    over = b.has_won(c)
    if not over:
        return False, None
    if V.FEVGA:
        return True, ("double" if b.borne_off[-c] == 0 else "single")
    return True, ("startpin" if b.captured_starting(c) else "bearoff")


def is_race(b: Board) -> bool:
    """No contact: every White checker is past every Black checker."""
    if V.FEVGA:
        return V.fevga_is_race(b)
    if V.PORTES and (b.bar(WHITE) or b.bar(-WHITE)):
        return False
    w_rear = min((i for i in range(1, 25) if b.n[i] and (b.color[i] == WHITE or b.pinned[i])), default=25)
    b_rear = max((i for i in range(1, 25) if b.n[i] and (b.color[i] != WHITE or b.pinned[i])), default=0)
    return w_rear > b_rear


# ---------------------------------------------------------------------------- one ply

def forced_flags(b: Board, c: int, moves, blots_before: int):
    """(every legal move breaks one of c's held points, every legal move adds a blot)."""
    if V.FEVGA:   # one checker holds a point; there are no blots
        held_before = {i for i in range(1, 25) if b.color[i] == c and b.n[i] >= 1}
        for m in moves:
            tok = b.apply(m, c)
            br = any(b.color[i] != c for i in held_before)
            b.undo(tok)
            if not br:
                return False, False
        return bool(held_before), False
    breaks_all = blot_all = True
    held_before = {i for i in range(1, 25) if b.color[i] == c and (b.n[i] >= 2 or (b.n[i] == 1 and b.pinned[i]))}
    for m in moves:
        tok = b.apply(m, c)
        br = any(not (b.color[i] == c and (b.n[i] >= 2 or (b.n[i] == 1 and b.pinned[i]))) for i in held_before)
        nb = sum(1 for i in range(1, 25) if b.color[i] == c and b.n[i] == 1 and not b.pinned[i])
        b.undo(tok)
        breaks_all &= br
        blot_all &= nb > blots_before
        if not breaks_all and not blot_all:
            break
    return (breaks_all and bool(held_before)), blot_all


def play_ply(eng: Engine, b: Board, c: int, d1: int, d2: int, rng: Optional[random.Random] = None,
             agent=None, return_all: bool = False):
    """Play one ply for c with the 1-ply policy of `agent` (default gold_v11).
    Mutates b. Returns (record, extras)."""
    agent = agent or eng.agent
    moves = eng.legal_moves(b, c, d1, d2)
    before = snapshot(b, c)
    opp_bar_before = V.bar_count(b, -c)
    rec = {"mover": c, "pass": not moves, "forced_break": False, "forced_blot": False,
           "n_moves": len(moves)}
    extras = {}
    if moves:
        rec["forced_break"], rec["forced_blot"] = forced_flags(b, c, moves, before.get("blots", 0))
        vals = agent.evaluate_moves(b, moves, c, lookahead_plies=1)
        j = int(np.argmax(vals))
        if return_all:
            extras["moves"] = moves
            extras["values"] = vals
            extras["chosen"] = j
        b.apply(moves[j], c)
    rec["snap"] = {c: snapshot(b, c), -c: snapshot(b, -c)}
    rec["over"], rec["win_type"] = end_of_ply(b, c)
    rec["pins_made"] = 0 if V.FEVGA else max(0, rec["snap"][c]["pins_held"] - before["pins_held"])
    if V.PORTES:   # c's hits this ply = the opponent's checkers newly on the bar
        rec["bar_before"] = before["bar"]
        rec["hits_made"] = max(0, rec["snap"][-c]["bar"] - opp_bar_before)
    rec["race"] = is_race(b)
    return rec, extras


# ---------------------------------------------------------------------------- events

HORIZONS = (2, 4, 8, 16)

# Each event: (name, side_relative, fn(trajectory, side, you_snapshot0) -> bool)
# `traj` is a list of ply records after the decision (first ply = opponent's),
# `s0` the snapshots right after the decision. side in {+1 you, -1 opp} as colours.


def _any(traj, f):
    return any(f(r) for r in traj)


def _ev_defs():
    E = []
    side_events = {
        "passes": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pass"]),
        "forced_to_break_a_point": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_break"]),
        "forced_to_leave_a_blot": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_blot"]),
        "pins_a_checker": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pins_made"] > 0),
        "holds_2plus_pins": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["pins_held"] >= 2),
        "gets_a_checker_pinned": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["trapped"] > s0[s]["trapped"]),
        "frees_a_pinned_checker": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["trapped"] < s0[s]["trapped"]),
        "has_all_start_checkers_moved": lambda tr, s, s0: s0[s]["start"] > 0 and _any(tr, lambda r: r["snap"][s]["start"] == 0),
        "down_to_last_start_checker": lambda tr, s, s0: s0[s]["start"] > 1 and _any(tr, lambda r: r["snap"][s]["start"] == 1),
        "builds_4prime": lambda tr, s, s0: s0[s]["max_prime"] < 4 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 4),
        "builds_5prime": lambda tr, s, s0: s0[s]["max_prime"] < 5 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 5),
        "has_3plus_blots": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["blots"] >= 3),
        "makes_a_home_point": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["home_held"] > s0[s]["home_held"]),
        "bears_off_first_checker": lambda tr, s, s0: s0[s]["borne"] == 0 and _any(tr, lambda r: r["snap"][s]["borne"] > 0),
        "wins_by_startpin": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s and r["win_type"] == "startpin"),
        "wins": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s),
        "holds_a_pin_at_horizon": lambda tr, s, s0: bool(tr) and tr[-1]["snap"][s]["pins_held"] > 0,
    }
    for name, f in side_events.items():
        E.append(("you_" + name, +1, f))
        E.append(("opp_" + name, -1, f))
    E.append(("race_reached", 0, lambda tr, s, s0: _any(tr, lambda r: r["race"])))
    return E


def _fevga_ev_defs():
    """Fevga: no hitting or pinning. Blocking (primes), passes, timing, the start lock."""
    E = []
    side_events = {
        "passes": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pass"]),
        "forced_to_break_a_point": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_break"]),
        "builds_4prime": lambda tr, s, s0: s0[s]["max_prime"] < 4 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 4),
        "builds_5prime": lambda tr, s, s0: s0[s]["max_prime"] < 5 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 5),
        "builds_6prime": lambda tr, s, s0: s0[s]["max_prime"] < 6 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 6),
        "is_stuck_behind_a_prime": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["behind_prime"] >= 2),
        "escapes_a_prime": lambda tr, s, s0: s0[s]["behind_prime"] > 0 and _any(tr, lambda r: r["snap"][s]["behind_prime"] == 0),
        "unlocks_the_start": lambda tr, s, s0: s0[s]["locked"] == 1 and _any(tr, lambda r: r["snap"][s]["locked"] == 0),
        "has_all_start_checkers_moved": lambda tr, s, s0: s0[s]["start"] > 0 and _any(tr, lambda r: r["snap"][s]["start"] == 0),
        "has_5plus_points": lambda tr, s, s0: s0[s]["held"] < 5 and _any(tr, lambda r: r["snap"][s]["held"] >= 5),
        "makes_a_home_point": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["home_held"] > s0[s]["home_held"]),
        "bears_off_first_checker": lambda tr, s, s0: s0[s]["borne"] == 0 and _any(tr, lambda r: r["snap"][s]["borne"] > 0),
        "wins_double": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s and r["win_type"] == "double"),
        "wins": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s),
        "holds_a_4prime_at_horizon": lambda tr, s, s0: bool(tr) and tr[-1]["snap"][s]["max_prime"] >= 4,
    }
    for name, f in side_events.items():
        E.append(("you_" + name, +1, f))
        E.append(("opp_" + name, -1, f))
    E.append(("race_reached", 0, lambda tr, s, s0: _any(tr, lambda r: r["race"])))
    return E


def _std_ev_defs():
    """Standard Plakoto: the house events, with the mother rules in place of the start pin.
    "wins" excludes draws; a 2-point win is a mother win or a bear-off with the loser at 0."""
    E = []
    won = lambda r, s: r["over"] and r["mover"] == s and r["win_type"] != "draw"  # noqa: E731
    side_events = {
        "passes": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pass"]),
        "forced_to_break_a_point": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_break"]),
        "forced_to_leave_a_blot": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_blot"]),
        "pins_a_checker": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pins_made"] > 0),
        "holds_2plus_pins": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["pins_held"] >= 2),
        "gets_a_checker_pinned": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["trapped"] > s0[s]["trapped"]),
        "frees_a_pinned_checker": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["trapped"] < s0[s]["trapped"]),
        "pins_the_mother": lambda tr, s, s0: not s0[-s]["mother_pinned"] and _any(tr, lambda r: r["snap"][-s]["mother_pinned"]),
        "has_all_start_checkers_moved": lambda tr, s, s0: s0[s]["start"] > 0 and _any(tr, lambda r: r["snap"][s]["start"] == 0),
        "down_to_last_start_checker": lambda tr, s, s0: s0[s]["start"] > 1 and _any(tr, lambda r: r["snap"][s]["start"] == 1),
        "builds_4prime": lambda tr, s, s0: s0[s]["max_prime"] < 4 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 4),
        "builds_5prime": lambda tr, s, s0: s0[s]["max_prime"] < 5 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 5),
        "has_3plus_blots": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["blots"] >= 3),
        "makes_a_home_point": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["home_held"] > s0[s]["home_held"]),
        "bears_off_first_checker": lambda tr, s, s0: s0[s]["borne"] == 0 and _any(tr, lambda r: r["snap"][s]["borne"] > 0),
        "wins_by_mother_pin": lambda tr, s, s0: _any(tr, lambda r: won(r, s) and r["win_type"] == "mother"),
        "wins_2_points": lambda tr, s, s0: _any(tr, lambda r: won(r, s) and r["win_type"] in ("mother", "double")),
        "wins": lambda tr, s, s0: _any(tr, lambda r: won(r, s)),
        "holds_a_pin_at_horizon": lambda tr, s, s0: bool(tr) and tr[-1]["snap"][s]["pins_held"] > 0,
    }
    for name, f in side_events.items():
        E.append(("you_" + name, +1, f))
        E.append(("opp_" + name, -1, f))
    E.append(("race_reached", 0, lambda tr, s, s0: _any(tr, lambda r: r["race"])))
    E.append(("draw_reached", 0, lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["win_type"] == "draw")))
    return E


def _portes_ev_defs():
    """Portes: backgammon events. Hits send a checker to the bar; it must re-enter in the
    opponent's home ("dances" = no entry); a closed-out side is on the bar against all six
    home points; a double game (gammon) = the loser has borne off none."""
    E = []
    side_events = {
        "passes": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pass"]),
        "forced_to_break_a_point": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_break"]),
        "forced_to_leave_a_blot": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["forced_blot"]),
        "hits_a_checker": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["hits_made"] > 0),
        "hits_2plus_in_one_turn": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["hits_made"] >= 2),
        "gets_hit": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == -s and r["hits_made"] > 0),
        "dances_on_the_bar": lambda tr, s, s0: _any(tr, lambda r: r["mover"] == s and r["pass"] and r["bar_before"] > 0),
        "closes_out": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["home_held"] == 6 and r["snap"][-s]["bar"] > 0),
        "builds_4prime": lambda tr, s, s0: s0[s]["max_prime"] < 4 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 4),
        "builds_5prime": lambda tr, s, s0: s0[s]["max_prime"] < 5 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 5),
        "builds_6prime": lambda tr, s, s0: s0[s]["max_prime"] < 6 and _any(tr, lambda r: r["snap"][s]["max_prime"] >= 6),
        "has_3plus_blots": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["blots"] >= 3),
        "makes_a_home_point": lambda tr, s, s0: _any(tr, lambda r: r["snap"][s]["home_held"] > s0[s]["home_held"]),
        "escapes_back_checkers": lambda tr, s, s0: s0[s]["back"] > 0 and _any(tr, lambda r: r["snap"][s]["back"] == 0),
        "bears_off_first_checker": lambda tr, s, s0: s0[s]["borne"] == 0 and _any(tr, lambda r: r["snap"][s]["borne"] > 0),
        "wins_double": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s and r["win_type"] == "double"),
        "wins": lambda tr, s, s0: _any(tr, lambda r: r["over"] and r["mover"] == s),
        "is_on_the_bar_at_horizon": lambda tr, s, s0: bool(tr) and tr[-1]["snap"][s]["bar"] > 0,
    }
    for name, f in side_events.items():
        E.append(("you_" + name, +1, f))
        E.append(("opp_" + name, -1, f))
    E.append(("race_reached", 0, lambda tr, s, s0: _any(tr, lambda r: r["race"])))
    return E


EVENT_DEFS = (_fevga_ev_defs() if V.FEVGA else _std_ev_defs() if V.STD
              else _portes_ev_defs() if V.PORTES else _ev_defs())
EVENT_NAMES = [f"{n}@{h}" for h in HORIZONS for (n, _s, _f) in EVENT_DEFS]


def event_vector(traj: List[dict], you: int, s0: dict) -> np.ndarray:
    """Binary vector over EVENT_NAMES for a trajectory after YOUR decision."""
    out = []
    for h in HORIZONS:
        tr = traj[:h]
        for (_n, rel, f) in EVENT_DEFS:
            side = you if rel >= 0 else -you
            out.append(bool(f(tr, side, s0)))
    return np.array(out, dtype=bool)


# ---------------------------------------------------------------------------- rollouts

def rollout(eng: Engine, b: Board, you: int, dice: List[Tuple[int, int]], depth: int = 16) -> List[dict]:
    """Play `depth` plies from b (opponent on roll), both sides gold_v11 1-ply."""
    b = b.clone()
    c = -you
    traj = []
    for t in range(depth):
        d1, d2 = dice[t]
        rec, _ = play_ply(eng, b, c, d1, d2)
        traj.append(rec)
        if rec["over"]:
            break
        c = -c
    return traj


def paired_rollouts(eng: Engine, b_played: Board, b_best: Board, you: int, n_pairs: int = 300,
                    depth: int = 16, seed: int = 0):
    """Common-dice paired rollouts. Returns (EV_played [n, E], EV_best [n, E], outcome dict)."""
    rng = random.Random(seed)
    s0p = {you: snapshot(b_played, you), -you: snapshot(b_played, -you)}
    s0b = {you: snapshot(b_best, you), -you: snapshot(b_best, -you)}
    evp, evb = [], []
    for _ in range(n_pairs):
        dice = [(rng.randint(1, 6), rng.randint(1, 6)) for _ in range(depth)]
        evp.append(event_vector(rollout(eng, b_played, you, dice, depth), you, s0p))
        evb.append(event_vector(rollout(eng, b_best, you, dice, depth), you, s0b))
    return np.array(evp), np.array(evb)


def event_shifts(evp: np.ndarray, evb: np.ndarray, q: float = 0.05):
    """Paired shift best - played per event, z-test on paired differences, BH-corrected."""
    from math import erf, sqrt
    d = evb.astype(np.int8) - evp.astype(np.int8)
    n = d.shape[0]
    mean = d.mean(0)
    sd = d.std(0, ddof=1)
    se = np.where(sd > 0, sd / np.sqrt(n), np.inf)
    z = np.where(np.isfinite(se), mean / se, 0.0)
    p = np.array([1 - erf(abs(zz) / sqrt(2)) for zz in z])  # two-sided
    order = np.argsort(p)
    m = len(p)
    thresh = q * (np.arange(1, m + 1)) / m
    passed = p[order] <= thresh
    k = np.max(np.where(passed)[0]) + 1 if passed.any() else 0
    sig = np.zeros(m, bool)
    sig[order[:k]] = True
    rows = []
    for e in range(m):
        rows.append({"event": EVENT_NAMES[e], "played": float(evp[:, e].mean()), "best": float(evb[:, e].mean()),
                     "shift": float(mean[e]), "ci95": [float(mean[e] - 1.96 * se[e]) if np.isfinite(se[e]) else None,
                                                       float(mean[e] + 1.96 * se[e]) if np.isfinite(se[e]) else None],
                     "p": float(p[e]), "sig": bool(sig[e])})
    return rows
