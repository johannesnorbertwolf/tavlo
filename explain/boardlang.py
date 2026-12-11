"""Executable board language (rules-level primitives only) + feature bank.

Programs are JSON trees `{"op": NAME, "args": [...], <params>}` or bare numbers.
They run vectorised over many positions at once. Every value is either a SCALAR
(one number per position, shape [N]) or a FIELD (one number per point, [N, 24]).
A naming program must end in a scalar.

Coordinates: YOUR path. You (the side that just moved) run 24 -> 1, your home is
1-6, you start on 24. The opponent (on roll) runs 1 -> 24, home 19-24, starts on
your 1. `side` is "you" or "opp".

See GRAMMAR (the text shown to language models) for the op list.
"""
from __future__ import annotations

import json
from functools import lru_cache
from typing import Dict, List, Tuple

import numpy as np

from explain import variant as V

GRAMMAR = r"""
BOARD LANGUAGE (JSON). A program is a number or {"op": NAME, "args": [...], params}.
Coordinates: points 1..24 on YOUR path. YOU (the side that just moved) move 24 -> 1,
home 1-6, start point 24. OPP (to roll next) moves 1 -> 24, home 19-24, start = your 1.
Values are SCALAR (one number per position) or FIELD (one number per point 1..24).
The whole program must return a SCALAR.

FIELDS (params: "side": "you"|"opp"):
  checkers{side}  free checkers of side on each point
  held{side}      1 if side holds the point (2+ checkers, or 1 sitting on a pinned enemy)
  blot{side}      1 if side has exactly one checker there that can be pinned
  pinning{side}   1 if side is pinning an enemy checker there
  trapped{side}   1 if a checker of side is pinned (trapped) there
  open{side}      1 if side may land there
  shots{side}     on each point: rolls out of 36 on which the OTHER side can land there
                  directly (one die, both dice via an open stop, doubles up to 4 steps)
  mobile{side}    on each point: how many die values (0-6) let a free checker of side there
                  move (to an open point, or bear off with the exact number once all of
                  side's checkers are home)
  point           the point number p (1..24, your coordinates)
  zone{name}      1 inside the zone: "your_home"(1-6) "your_outer"(7-12) "opp_outer"(13-18)
                  "opp_home"(19-24) "all"; or zone{from:a,to:b} for points a..b
FIELD TRANSFORMS:
  shift{k}[F]           value of F at point p+k (0 off board)
  window{lo,hi}[F]      at p: sum of F over points p+lo .. p+hi
  ahead{side}[F]        at p: sum of F over the points side still has to travel to from p
                        (strictly in front of p on side's path: you -> lower, opp -> higher)
  behind{side}[F]       at p: sum of F over the points side has already passed (the rest)
REDUCTIONS (FIELD -> SCALAR):
  sum[F]  max[F]  min[F]  count[F] (#points with F>0)
  first[F] (lowest point with F>0, else 0)   last[F] (highest point with F>0, else 0)
SCALARS (params side):
  pips{side} borne_off{side} on_start{side} (free checkers still on side's start point)
  start_trapped{side} (1 if side's start checker is pinned: that side has lost)
  max_prime{side} (longest run of consecutive held points; optional "from","to")
  rolls_hitting{side}[F] rolls out of 36 on which the OTHER side can land on at least
                  one point where F>0 (e.g. F = blot{side}) -- a union, not a sum
  contact (1 if any checkers still have to pass each other, else 0)
  rear{side} (side's rearmost checker, counted in pips from its own start: 1 = on start)
  blocked_rolls{side} rolls out of 36 on which side cannot move at all (neither die can be
                  played by any free checker) -- a pass if side were on roll
ARITHMETIC (scalars and fields broadcast): add sub mul div neg abs min2 max2 clip{lo,hi}
LOGIC (0/1): gt ge lt le eq and or not ; if[cond, a, b]
Example: blots of yours that the opponent can pin, weighted by their shots, outside home:
 {"op":"sum","args":[{"op":"mul","args":[{"op":"blot","side":"you"},{"op":"shots","side":"you"},
   {"op":"not","args":[{"op":"zone","name":"your_home"}]}]}]}
Example: opponent checkers (free or pinned) that still have to get past your pins:
 {"op":"sum","args":[{"op":"mul","args":[{"op":"pinning","side":"you"},
   {"op":"behind","side":"opp","args":[{"op":"add","args":[{"op":"checkers","side":"opp"},{"op":"trapped","side":"opp"}]}]}]}]}
Example: rolls on which the opponent pins any blot of yours:
 {"op":"rolls_hitting","side":"you","args":[{"op":"blot","side":"you"}]}
""".strip()

GRAMMAR_FEVGA = r"""
BOARD LANGUAGE (JSON). A program is a number or {"op": NAME, "args": [...], params}.
Game: FEVGA. Both sides run the same way round. Nothing is ever hit or pinned: ONE checker
holds a point, and nobody may land on a point the other side holds.
Coordinates: points 1..24 on YOUR path. YOU (the side that just moved) move 24 -> 1,
start point 24, home 1-6. OPP (to roll next) starts on your 12 and moves 12 -> 1, then
24 -> 13; its home is your 13-18 (its path wraps from your 1 to your 24).
Values are SCALAR (one number per position) or FIELD (one number per point 1..24).
The whole program must return a SCALAR.

FIELDS (params: "side": "you"|"opp"):
  checkers{side}  checkers of side on each point
  held{side}      1 if side holds the point (1 or more checkers)
  single{side}    1 if side has exactly one checker there
  open{side}      1 if side may land there (the other side has no checker there)
  reach{side}     on each point: rolls out of 36 on which side can land there directly
                  (one die, both dice via an open stop, doubles up to 4 steps)
  spares{side}    checkers of side beyond the first on each point (they can move without
                  giving the point up)
  gap{side}       at p: how many points ahead along side's path the first point held by the
                  other side is (0 if none is ahead): the room before the next enemy point
  wall{side}      at p: length of the run of consecutive points held by the other side that
                  starts at that first enemy point ahead (0 if none): the wall in front of p
  mobile{side}    on each point: how many die values (0-6) let a checker of side there move
                  (to an open point, or bear off once all of side's checkers are home: the
                  exact number, or a larger one from the rearmost checker); 0 on side's
                  start while the start lock holds it
  point           the point number p (1..24, your coordinates)
  zone{name}      1 inside the zone: "your_home"(1-6) "opp_start_table"(7-12: the opponent's
                  first quarter, its start is 12) "opp_home"(13-18) "your_start_table"(19-24:
                  your first quarter, your start is 24) "all"; or zone{from:a,to:b}
FIELD TRANSFORMS:
  shift{k}[F]           value of F at point p+k (0 off board)
  window{lo,hi}[F]      at p: sum of F over points p+lo .. p+hi
  ahead{side}[F]        at p: sum of F over the points side still has to travel to from p
                        (strictly in front of p on side's own path)
  behind{side}[F]       at p: sum of F over the points side has already passed (the rest)
REDUCTIONS (FIELD -> SCALAR):
  sum[F]  max[F]  min[F]  count[F] (#points with F>0)
  first[F] (lowest point with F>0, else 0)   last[F] (highest point with F>0, else 0)
SCALARS (params side):
  pips{side} borne_off{side} on_start{side} (checkers still on side's start point)
  max_prime{side} (longest run of consecutive held points along side's path; optional
                  "from","to" = points to consider)
  locked{side}    1 while no checker of side has passed the opponent's start yet (then only
                  one checker may leave side's start)
  contact (1 if any checker still has an enemy checker in front of it on its path, else 0)
  rear{side} (side's rearmost checker, counted in pips from its own start: 1 = on start)
  timing{side}    pips the spare checkers of side can still travel (sum over spares of their
                  distance to bearing off): how long side can keep moving without giving up a point
  blocked_rolls{side} rolls out of 36 on which side cannot move at all (neither die can be
                  played by any checker, as in mobile) -- a pass if side were on roll
ARITHMETIC (scalars and fields broadcast): add sub mul div neg abs min2 max2 clip{lo,hi}
LOGIC (0/1): gt ge lt le eq and or not ; if[cond, a, b]
Example: your points that opponent checkers still have to pass:
 {"op":"sum","args":[{"op":"mul","args":[{"op":"held","side":"you"},
   {"op":"gt","args":[{"op":"behind","side":"opp","args":[{"op":"checkers","side":"opp"}]},0]}]}]}
Example: rolls on which the opponent cannot move at all:
 {"op":"blocked_rolls","side":"opp"}
""".strip()

ZONES = {"your_home": (1, 6), "your_outer": (7, 12), "opp_outer": (13, 18), "opp_home": (19, 24), "all": (1, 24)}
GRAMMAR_STD = (GRAMMAR
    .replace("""Values are SCALAR""", """Game: STANDARD PLAKOTO. Pins as usual; the last checker on a side's start point is its
"mother": pinning it wins 2 points once the pinner has no checkers left on its own start
(both mothers pinned = draw). A bear-off win is 2 points if the loser has borne off none.
Values are SCALAR""")
    .replace("""move (to an open point, or bear off with the exact number once all of
                  side's checkers are home)""", """move (to an open point, or bear off once all of side's checkers are home: the
                  exact number, or a larger one from side's highest point)""")
    .replace("""start_trapped{side} (1 if side's start checker is pinned: that side has lost)""",
             """mother_pinned{side} (1 if side's last start checker, its mother, is pinned; same as
                  start_trapped{side}. The pinner wins 2 points once its own start is empty)"""))

GRAMMAR_PORTES = (GRAMMAR
    .replace("""Values are SCALAR""", """Game: PORTES (backgammon, no cube). A single checker (a blot) that the other side lands on
is HIT: it goes to its owner's BAR and must re-enter in the other side's home (you enter on
your 24..19 with die 1..6, opp on your 1..6) before any other checker of that side moves.
Nothing is ever pinned. A win is 2 points (a double game) if the loser has borne off none.
Values are SCALAR""")
    .replace("""  held{side}      1 if side holds the point (2+ checkers, or 1 sitting on a pinned enemy)
  blot{side}      1 if side has exactly one checker there that can be pinned
  pinning{side}   1 if side is pinning an enemy checker there
  trapped{side}   1 if a checker of side is pinned (trapped) there
""", """  held{side}      1 if side holds the point (2+ checkers; the other side cannot land there)
  blot{side}      1 if side has exactly one checker there (it can be hit)
""")
    .replace("""directly (one die, both dice via an open stop, doubles up to 4 steps)""",
             """directly (one die, both dice via an open stop, doubles up to 4 steps; a side
                  with checkers on the bar must enter first, from its bar)""")
    .replace("""move (to an open point, or bear off with the exact number once all of
                  side's checkers are home)""", """move (to an open point, or bear off once all of side's checkers are home: the
                  exact number, or a larger one from side's highest point); 0 everywhere
                  while side has checkers on the bar""")
    .replace("""  start_trapped{side} (1 if side's start checker is pinned: that side has lost)
""", """  bar{side} (side's checkers on the bar)
  entry_open{side} (how many of the 6 points where side enters from the bar are open for it:
                  0 = side is shut out while on the bar)
""")
    .replace("""blocked_rolls{side} rolls out of 36 on which side cannot move at all (neither die can be
                  played by any free checker) -- a pass if side were on roll""",
             """blocked_rolls{side} rolls out of 36 on which side cannot move at all (on the bar:
                  neither die enters; else neither die can be played) -- a pass if on roll""")
    .replace("""Example: blots of yours that the opponent can pin, weighted by their shots, outside home:""",
             """Example: blots of yours that the opponent can hit, weighted by their shots, outside home:""")
    .replace("""Example: opponent checkers (free or pinned) that still have to get past your pins:
 {"op":"sum","args":[{"op":"mul","args":[{"op":"pinning","side":"you"},
   {"op":"behind","side":"opp","args":[{"op":"add","args":[{"op":"checkers","side":"opp"},{"op":"trapped","side":"opp"}]}]}]}]}
Example: rolls on which the opponent pins any blot of yours:""",
             """Example: opponent on the bar against your home board (fewer open entry points = worse for it):
 {"op":"mul","args":[{"op":"bar","side":"opp"},{"op":"sub","args":[6,{"op":"entry_open","side":"opp"}]}]}
Example: rolls on which the opponent hits any blot of yours:"""))

ZONES_FEVGA = {"your_home": (1, 6), "opp_start_table": (7, 12), "opp_home": (13, 18),
               "your_start_table": (19, 24), "all": (1, 24)}


def grammar() -> str:
    return GRAMMAR_FEVGA if V.FEVGA else GRAMMAR_STD if V.STD else GRAMMAR_PORTES if V.PORTES else GRAMMAR


def zones() -> dict:
    return ZONES_FEVGA if V.FEVGA else ZONES

_ROLLS = [(a, b) for a in range(1, 7) for b in range(1, 7)]  # 36 ordered rolls


class ProgramError(Exception):
    pass


class Ctx:
    """Vectorised view of N Pos rows (see explain.core.Pos.to_row)."""

    def __init__(self, rows: np.ndarray):
        r = np.asarray(rows, dtype=np.int16)
        self.N = r.shape[0]
        self.me_n = r[:, 0:24].astype(np.float32)
        self.op_n = r[:, 24:48].astype(np.float32)
        self.me_trap = r[:, 48:72].astype(np.float32)   # your checker trapped under opp
        self.op_trap = r[:, 72:96].astype(np.float32)   # opp checker trapped under you
        self.me_off = r[:, 96].astype(np.float32)
        self.op_off = r[:, 97].astype(np.float32)
        # Portes rows carry the bars (columns 98, 99); zero elsewhere
        bars = r[:, 98:100].astype(np.float32) if r.shape[1] > 98 else np.zeros((self.N, 2), np.float32)
        self.me_bar, self.op_bar = bars[:, 0].copy(), bars[:, 1].copy()
        self.portes = V.PORTES
        self._cache: Dict[str, np.ndarray] = {}
        self.fevga = V.FEVGA
        self.std = V.STD     # standard Plakoto: larger-die bear-off from the highest point
        # point index (0-based) at each path position, from the side's start
        self.path = {"you": np.array([p - 1 for p in V.you_path_points()]),
                     "opp": np.array([p - 1 for p in V.opp_path_points()])}

    def _sk(self, s):
        return "you" if s in ("you", "me") else "opp"

    def bar(self, s):
        return self.me_bar if self._sk(s) == "you" else self.op_bar

    def entry_open(self, s):
        """[N, 6] bool: side s can enter from the bar with die 1..6 (its path points 1..6)."""
        return self.to_path(self.open_for(s) > 0, s)[:, :6]

    def to_path(self, f, s):
        """[N, 24] field in points -> in side s's path order (index 0 = its start)."""
        return f[:, self.path[self._sk(s)]]

    def from_path(self, g, s):
        out = np.zeros_like(g)
        out[:, self.path[self._sk(s)]] = g
        return out

    def side(self, s: str):
        if s in ("you", "me"):
            return self.me_n, self.me_trap, self.op_trap, -1
        if s == "opp":
            return self.op_n, self.op_trap, self.me_trap, +1
        raise ProgramError(f"bad side {s!r}")

    # direction of travel in your coordinates: you -1, opp +1
    def held(self, s):
        n, _tr, pinning, _ = self.side(s)
        if self.fevga:
            return (n >= 1).astype(np.float32)
        return ((n >= 2) | ((n >= 1) & (pinning > 0))).astype(np.float32)

    def blot(self, s):
        n, _tr, pinning, _ = self.side(s)
        if self.fevga:
            return (n == 1).astype(np.float32)
        return ((n == 1) & (pinning == 0)).astype(np.float32)

    def open_for(self, s):
        """Points where side s may land."""
        other = "opp" if s in ("you", "me") else "you"
        on, _otr, opinning, _ = self.side(other)
        if self.fevga:
            return (on == 0).astype(np.float32)
        _n, trapped, _p, _ = self.side(s)
        blocked = (on >= 2) | ((on == 1) & (opinning > 0))
        return (~blocked).astype(np.float32)

    def all_home(self, s):
        """[N] bool: every checker of side s is in its home board (none trapped)."""
        n, tr, _p, d = self.side(s)
        if self.fevga:
            return self.to_path(n + tr, s)[:, :18].sum(1) == 0
        outside = (n + tr)[:, 6:] if d < 0 else (n + tr)[:, :18]
        return (outside.sum(1) == 0) & (self.bar(s) == 0)

    def mobile(self, s):
        """[N, 24]: number of die values 1..6 a free checker of side s on p can play."""
        key = "mobile_" + s
        if key in self._cache:
            return self._cache[key]
        n, _tr, _p, d = self.side(s)
        op = self.open_for(s) > 0
        home = self.all_home(s)[:, None]
        if self.fevga:
            out = self.from_path(self._path_moves(s, op, home).sum(0).astype(np.float32), s) * (n > 0)
            self._cache[key] = out
            return out
        out = np.zeros((self.N, 24), np.float32)
        for die in range(1, 7):
            tgt = np.zeros_like(op)
            if d > 0:
                tgt[:, :-die] = op[:, die:]
            else:
                tgt[:, die:] = op[:, :-die]
            out += (tgt | (self.bear_off(s, die) & home)).astype(np.float32)
        out *= (n > 0)
        if self.portes:     # nothing else moves while side has checkers on the bar
            out *= (self.bar(s) == 0)[:, None]
        self._cache[key] = out
        return out

    def bear_off(self, s, die):
        """[N, 24] bool: a checker of side s on p bears off with `die` (all home assumed):
        the exact number; standard Plakoto also a larger die from side's highest point
        (the farthest from bearing off; its own pinned checkers count)."""
        idx = np.arange(24)
        n, tr, _p, d = self.side(s)
        dist = (24 - idx) if d > 0 else (idx + 1)          # pips to bear off from p
        off = np.broadcast_to((dist == die)[None, :], (self.N, 24))
        if self.std or self.portes:
            occ = (n + tr) > 0
            far = np.where(occ, dist[None, :], 0).max(1)    # the highest point's distance
            off = off | ((dist[None, :] == far[:, None]) & (far[:, None] > 0) & (die > dist[None, :]))
        return off

    def reach(self, attacker: str):
        """[36, N, 24] bool: can attacker land on point p with roll r (ordered)."""
        key = "reach_" + attacker
        if key in self._cache:
            return self._cache[key]
        if self.portes:
            res = self._reach_portes(attacker)
            self._cache[key] = res
            return res
        n, _tr, _pin, direction = self.side(attacker)
        src = n > 0
        op = self.open_for(attacker) > 0
        if self.fevga:     # work in the attacker's path order, map back to points at the end
            src, op = self.to_path(src, attacker), self.to_path(op, attacker)
            direction = +1

        def step(mask, d):
            out = np.zeros_like(mask)
            if direction > 0:       # moving to higher points
                out[:, d:] = mask[:, :-d]
            else:
                out[:, :-d] = mask[:, d:]
            return out & op

        single = {d: step(src, d) for d in range(1, 7)}
        res = np.zeros((36, self.N, 24), bool)
        for k, (a, b) in enumerate(_ROLLS):
            if a == b:
                cur = src
                acc = np.zeros_like(src)
                for _ in range(4):
                    cur = step(cur, a)
                    acc |= cur
                res[k] = acc
            else:
                res[k] = single[a] | single[b] | step(single[a], b) | step(single[b], a)
        if self.fevga:
            res = res[:, :, np.argsort(self.path[self._sk(attacker)])]
        self._cache[key] = res
        return res

    def _reach_portes(self, attacker):
        """Portes reach with the bar: [36, N, 24]. Worked in the attacker's path order, where
        its bar sits just before path point 1 (entering with die d lands on path point d).
        One checker on the bar: it enters with one die, then any checker may use the other;
        two or more: both dice enter. Doubles: up to 4 entries, the remaining steps free."""
        src = self.to_path(self.side(attacker)[0] > 0, attacker)
        op = self.to_path(self.open_for(attacker) > 0, attacker)
        bar = self.bar(attacker)

        def step(mask, d):
            out = np.zeros_like(mask)
            out[:, d:] = mask[:, :-d]
            return out & op

        def enter(d):
            out = np.zeros_like(src)
            out[:, d - 1] = op[:, d - 1]
            return out

        none, one, many = bar == 0, bar == 1, bar >= 2
        res = np.zeros((36, self.N, 24), bool)
        single = {d: step(src, d) for d in range(1, 7)}
        for k, (a, b) in enumerate(_ROLLS):
            if a == b:
                cur, free = src, np.zeros_like(src)
                for _ in range(4):
                    cur = step(cur, a)
                    free |= cur
                e = enter(a)
                has_e = e.any(1)
                barred = np.zeros_like(src)
                for m in range(1, 5):          # m = checkers to enter (bar count, capped at 4)
                    rows = (np.minimum(bar, 4) == m) & has_e
                    if not rows.any():
                        continue
                    acc, ce, cs = e.copy(), e.copy(), src.copy()
                    for _ in range(4 - m):     # the remaining dice: any checker, chained
                        ce, cs = step(ce, a), step(cs, a)
                        acc |= ce | cs
                    barred[rows] = acc[rows]
                res[k] = np.where(none[:, None], free, barred)
            else:
                ea, eb = enter(a), enter(b)
                base = single[a] | single[b] | step(single[a], b) | step(single[b], a)
                r1 = (ea | eb | step(ea, b) | step(eb, a)
                      | (ea.any(1)[:, None] & single[b]) | (eb.any(1)[:, None] & single[a]))
                rm = ea | eb
                res[k] = np.where(none[:, None], base, np.where(one[:, None], r1, rm))
        return res[:, :, np.argsort(self.path[self._sk(attacker)])]

    def _path_moves(self, s, op, home):
        """Fevga: [6, N, 24] bool in side s's PATH order: the checker at path k can play die d
        (to an open point, or bear off with the exact number once all of s's checkers are home)."""
        n = self.side(s)[0]
        npath = self.to_path(n, s)
        src = npath > 0
        # start lock: while no checker of s has passed the opponent's start, checkers on the
        # start may move only if all 15 are still there
        locked = ~self.unlocked(s)
        start_blocked = locked & (npath[:, 1:].sum(1) > 0)
        src = src.copy()
        src[:, 0] &= ~start_blocked
        opp_ = self.to_path(op, s)
        out = np.zeros((6, self.N, 24), bool)
        # rearmost checker (lowest path position): may bear off with a larger die
        rear = np.where(src.any(1), src.argmax(1), 99)
        k = np.arange(24)
        for die in range(1, 7):
            tgt = np.zeros_like(opp_)
            tgt[:, :24 - die] = opp_[:, die:]
            off = (k[None, :] == 24 - die) | ((k[None, :] > 24 - die) & (k[None, :] == rear[:, None]))
            out[die - 1] = (tgt | (off & home)) & src
        return out

    def unlocked(self, s):
        """Fevga first-checker rule: side has a checker past the opponent's start (path >= 14) or off."""
        n = self.to_path(self.side(s)[0], s)
        off = self.me_off if self._sk(s) == "you" else self.op_off
        return (n[:, 13:].sum(1) > 0) | (off > 0)


def _other(s):
    return "opp" if s in ("you", "me") else "you"


def _is_field(x):
    return isinstance(x, np.ndarray) and x.ndim == 2


def _num(x, ctx):
    if isinstance(x, (int, float)):
        return np.full(ctx.N, float(x), np.float32)
    return x


def _broadcast(a, b):
    if _is_field(a) and not _is_field(b):
        b = b[:, None]
    elif _is_field(b) and not _is_field(a):
        a = a[:, None]
    return a, b


def evaluate(prog, ctx: Ctx):
    """Evaluate a program on all positions of ctx; returns [N] or [N, 24] float32."""
    if isinstance(prog, (int, float)) and not isinstance(prog, bool):
        return np.full(ctx.N, float(prog), np.float32)
    # leniency: a feature-bank name (as shown in evidence files) is accepted as a scalar,
    # either as a bare string or as {"op": "<bank name>"} -- library reuse of validated programs
    bank = _bank_dict()
    if isinstance(prog, str) and prog in bank:
        return run_scalar(bank[prog], ctx)
    if isinstance(prog, dict) and prog.get("op") in bank and bank[prog["op"]].get("op") != prog["op"]:
        return run_scalar(bank[prog["op"]], ctx)
    if not isinstance(prog, dict) or "op" not in prog:
        raise ProgramError(f"not a program node: {str(prog)[:80]}")
    op = prog["op"]
    args = prog.get("args", [])
    if not isinstance(args, list):
        args = [args]
    side = prog.get("side", "you")

    def A(i):
        if i >= len(args):
            raise ProgramError(f"{op}: missing argument {i}")
        return _num(evaluate(args[i], ctx), ctx)

    def F(i):
        x = A(i)
        if not _is_field(x):
            raise ProgramError(f"{op}: argument {i} must be a FIELD")
        return x

    # ---- fields
    if op == "checkers":
        return ctx.side(side)[0].copy()
    if op == "held":
        return ctx.held(side)
    if op == "blot" or (op == "single" and ctx.fevga):
        return ctx.blot(side)
    if op == "reach" and ctx.fevga:
        return ctx.reach(side).sum(0).astype(np.float32)
    if op == "locked" and ctx.fevga:
        return (~ctx.unlocked(side)).astype(np.float32)
    if op == "pinning":
        return (ctx.side(side)[2] > 0).astype(np.float32)
    if op == "trapped":
        return (ctx.side(side)[1] > 0).astype(np.float32)
    if op == "open":
        return ctx.open_for(side)
    if op == "shots":
        r = ctx.reach(_other(side))
        return r.sum(0).astype(np.float32)
    if op == "mobile":
        return ctx.mobile(side).copy()
    if op == "point":
        return np.tile(np.arange(1, 25, dtype=np.float32), (ctx.N, 1))
    if op == "zone":
        if "name" in prog:
            Z = ZONES_FEVGA if ctx.fevga else ZONES
            if prog["name"] not in Z:
                raise ProgramError(f"unknown zone {prog['name']}")
            lo, hi = Z[prog["name"]]
        else:
            lo, hi = int(prog.get("from", 1)), int(prog.get("to", 24))
        lo, hi = min(lo, hi), max(lo, hi)
        m = np.zeros((ctx.N, 24), np.float32)
        m[:, max(lo, 1) - 1:min(hi, 24)] = 1
        return m
    if op == "shift":
        f = F(0)
        k = int(prog.get("k", 0))
        out = np.zeros_like(f)
        if k > 0:
            out[:, :-k] = f[:, k:]
        elif k < 0:
            out[:, -k:] = f[:, :k]
        else:
            out = f.copy()
        return out
    if op == "window":
        f = F(0)
        lo, hi = int(prog.get("lo", 0)), int(prog.get("hi", 0))
        out = np.zeros_like(f)
        for k in range(min(lo, hi), max(lo, hi) + 1):
            out += evaluate({"op": "shift", "k": k, "args": [args[0]]}, ctx)
        return out
    if op == "spares" and ctx.fevga:
        return np.maximum(ctx.side(side)[0] - 1, 0).astype(np.float32)
    if op in ("gap", "wall") and ctx.fevga:
        e = ctx.to_path(ctx.held(_other(side)), side) > 0        # enemy points in side's path order
        nxt = np.full((ctx.N, 25), 24, dtype=np.int64)          # nxt[:, j] = first enemy path index > j (24 = none)
        run = np.zeros((ctx.N, 25), dtype=np.float32)           # run[:, k] = enemy run length starting at k
        for j in range(23, -1, -1):
            nxt[:, j] = np.where(e[:, j + 1], j + 1, nxt[:, j + 1]) if j < 23 else 24
            run[:, j] = np.where(e[:, j], run[:, j + 1] + 1, 0)
        nj = nxt[:, :24]
        if op == "gap":
            g = np.where(nj < 24, nj - np.arange(24)[None, :], 0).astype(np.float32)
        else:
            g = np.take_along_axis(run, nj, 1).astype(np.float32)
        return ctx.from_path(g, side)
    if op in ("ahead", "behind") and ctx.fevga:
        g = ctx.to_path(F(0), side)
        before = np.cumsum(g, 1) - g                       # path positions < k (passed)
        after_ = g.sum(1, keepdims=True) - np.cumsum(g, 1)  # path positions > k (still to come)
        return ctx.from_path(after_ if op == "ahead" else before, side).astype(np.float32)
    if op in ("ahead", "behind"):
        f = F(0)
        d = ctx.side(side)[3]
        lower = np.cumsum(f, 1) - f                  # sum over points < p
        higher = f.sum(1, keepdims=True) - np.cumsum(f, 1)   # sum over points > p
        if op == "ahead":
            return (lower if d < 0 else higher).astype(np.float32)
        return (higher if d < 0 else lower).astype(np.float32)
    # ---- reductions
    if op in ("sum", "max", "min", "count", "first", "last"):
        f = F(0)
        if op == "sum":
            return f.sum(1)
        if op == "max":
            return f.max(1)
        if op == "min":
            return f.min(1)
        if op == "count":
            return (f > 0).sum(1).astype(np.float32)
        pts = np.arange(1, 25, dtype=np.float32)
        pos = f > 0
        if op == "first":
            v = np.where(pos, pts, 99).min(1)
            return np.where(v == 99, 0, v).astype(np.float32)
        return np.where(pos, pts, 0).max(1).astype(np.float32)
    # ---- scalars
    if op == "pips" and ctx.fevga:
        n = ctx.to_path(ctx.side(side)[0], side)
        return (n * (24 - np.arange(24, dtype=np.float32))).sum(1)
    if op == "on_start" and ctx.fevga:
        return ctx.to_path(ctx.side(side)[0], side)[:, 0].copy()
    if op == "start_trapped" and ctx.fevga:
        return np.zeros(ctx.N, np.float32)
    if op == "max_prime" and ctx.fevga:
        lo, hi = int(prog.get("from", 1)), int(prog.get("to", 24))
        lo, hi = min(lo, hi), max(lo, hi)
        mask = np.zeros(24, np.float32)
        mask[max(lo, 1) - 1:min(hi, 24)] = 1
        h = ctx.to_path(ctx.held(side) * mask[None, :], side)
        run = np.zeros(ctx.N, np.float32)
        best = np.zeros(ctx.N, np.float32)
        for j in range(24):
            run = (run + 1) * h[:, j]
            best = np.maximum(best, run)
        return best
    if op == "timing" and ctx.fevga:
        sp = ctx.to_path(np.maximum(ctx.side(side)[0] - 1, 0), side)
        return (sp * (24 - np.arange(24, dtype=np.float32))).sum(1)
    if op == "blocked_rolls" and ctx.fevga:
        can = ctx._path_moves(side, ctx.open_for(side) > 0, ctx.all_home(side)[:, None]).any(2)   # [6, N]
        blocked = np.zeros(ctx.N, np.float32)
        for a, b in _ROLLS:
            blocked += (~can[a - 1] & ~can[b - 1]).astype(np.float32)
        return blocked
    if op == "contact" and ctx.fevga:
        res = np.zeros(ctx.N, bool)
        for s_ in ("you", "opp"):
            mine = ctx.to_path(ctx.side(s_)[0], s_) > 0
            theirs = ctx.to_path(ctx.side(_other(s_))[0], s_) > 0
            first_mine = np.where(mine.any(1), mine.argmax(1), 99)
            last_theirs = np.where(theirs.any(1), 23 - theirs[:, ::-1].argmax(1), -1)
            res |= last_theirs > first_mine
        return res.astype(np.float32)
    if op == "rear" and ctx.fevga:
        occ = ctx.to_path(ctx.side(side)[0], side) > 0
        v = np.where(occ.any(1), occ.argmax(1) + 1, 25)
        return v.astype(np.float32)
    if op == "pips":
        n, tr, _p, d = ctx.side(side)
        dist = np.arange(1, 25, dtype=np.float32) if d < 0 else (25 - np.arange(1, 25, dtype=np.float32))
        return ((n + tr) * dist).sum(1) + 25 * ctx.bar(side)
    if op == "bar" and ctx.portes:
        return ctx.bar(side).copy()
    if op == "entry_open" and ctx.portes:
        return ctx.entry_open(side).sum(1).astype(np.float32)
    if op == "borne_off":
        return (ctx.me_off if side in ("you", "me") else ctx.op_off).copy()
    if op == "on_start":
        n = ctx.side(side)[0]
        return n[:, 23].copy() if side in ("you", "me") else n[:, 0].copy()
    if op == "start_trapped" or (op == "mother_pinned" and ctx.std):
        tr = ctx.side(side)[1]
        return tr[:, 23].copy() if side in ("you", "me") else tr[:, 0].copy()
    if op == "max_prime":
        h = ctx.held(side)
        lo, hi = int(prog.get("from", 1)), int(prog.get("to", 24))
        h = h[:, lo - 1:hi]
        run = np.zeros(ctx.N, np.float32)
        best = np.zeros(ctx.N, np.float32)
        for j in range(h.shape[1]):
            run = (run + 1) * h[:, j]
            best = np.maximum(best, run)
        return best
    if op == "rolls_hitting":
        mask = F(0) > 0
        r = ctx.reach(_other(side))
        return (r & mask[None]).any(2).sum(0).astype(np.float32)
    if op == "blocked_rolls" and ctx.portes:
        n, _tr, _p, d = ctx.side(side)
        op_ = ctx.open_for(side) > 0
        home = ctx.all_home(side)[:, None]
        ent = ctx.entry_open(side)                      # [N, 6]
        on_bar = ctx.bar(side) > 0
        can = []
        for die in range(1, 7):
            tgt = np.zeros_like(op_)
            if d > 0:
                tgt[:, :-die] = op_[:, die:]
            else:
                tgt[:, die:] = op_[:, :-die]
            free = ((tgt | (ctx.bear_off(side, die) & home)) & (n > 0)).any(1)
            can.append(np.where(on_bar, ent[:, die - 1], free))
        can = np.stack(can, 0)
        blocked = np.zeros(ctx.N, np.float32)
        for a, b in _ROLLS:
            blocked += (~can[a - 1] & ~can[b - 1]).astype(np.float32)
        return blocked
    if op == "blocked_rolls":
        n, _tr, _p, d = ctx.side(side)
        op_ = ctx.open_for(side) > 0
        home = ctx.all_home(side)[:, None]
        can = []
        for die in range(1, 7):
            tgt = np.zeros_like(op_)
            if d > 0:
                tgt[:, :-die] = op_[:, die:]
            else:
                tgt[:, die:] = op_[:, :-die]
            can.append(((tgt | (ctx.bear_off(side, die) & home)) & (n > 0)).any(1))
        can = np.stack(can, 0)               # [6, N]
        blocked = np.zeros(ctx.N, np.float32)
        for a, b in _ROLLS:
            blocked += (~can[a - 1] & ~can[b - 1]).astype(np.float32)
        return blocked
    if op == "contact":
        me = (ctx.me_n + ctx.me_trap) > 0
        opp = (ctx.op_n + ctx.op_trap) > 0
        pts = np.arange(1, 25)
        my_rear = np.where(me, pts, 0).max(1)
        opp_rear = np.where(opp, pts, 99).min(1)
        return ((my_rear > opp_rear) | (ctx.me_bar > 0) | (ctx.op_bar > 0)).astype(np.float32)
    if op == "rear":
        n, tr, _p, d = ctx.side(side)
        occ = (n + tr) > 0
        pts = np.arange(1, 25)
        if d < 0:   # you: start 24 -> steps from start = 25 - p
            v = np.where(occ, 25 - pts, 99).min(1)
        else:
            v = np.where(occ, pts, 99).min(1)
        v = np.where(ctx.bar(side) > 0, 0, v)       # Portes: a checker on the bar is behind the start
        return np.where(v == 99, 25, v).astype(np.float32)
    # ---- arithmetic / logic
    if op in ("add", "mul", "and", "or"):
        if not args:
            raise ProgramError(f"{op}: needs arguments")
        acc = A(0)
        for i in range(1, len(args)):
            x, acc = _broadcast(A(i), acc)
            if op == "add":
                acc = acc + x
            elif op == "mul":
                acc = acc * x
            elif op == "and":
                acc = ((acc > 0) & (x > 0)).astype(np.float32)
            else:
                acc = ((acc > 0) | (x > 0)).astype(np.float32)
        if op in ("and", "or") and len(args) == 1:
            acc = (acc > 0).astype(np.float32)
        return acc
    if op in ("sub", "div", "min2", "max2", "gt", "ge", "lt", "le", "eq"):
        a, b = _broadcast(A(0), A(1))
        if op == "sub":
            return a - b
        if op == "div":
            return np.where(np.abs(b) > 1e-9, a / np.where(np.abs(b) > 1e-9, b, 1), 0).astype(np.float32)
        if op == "min2":
            return np.minimum(a, b)
        if op == "max2":
            return np.maximum(a, b)
        cmp = {"gt": np.greater, "ge": np.greater_equal, "lt": np.less, "le": np.less_equal,
               "eq": lambda x, y: np.abs(x - y) < 1e-6}[op]
        return cmp(a, b).astype(np.float32)
    if op == "neg":
        return -A(0)
    if op == "abs":
        return np.abs(A(0))
    if op == "not":
        return (A(0) <= 0).astype(np.float32)
    if op == "clip":
        return np.clip(A(0), float(prog.get("lo", -1e9)), float(prog.get("hi", 1e9)))
    if op == "if":
        c, a = _broadcast(A(0), A(1))
        c, b = _broadcast(c, A(2))
        a, b = _broadcast(a, b)
        return np.where(c > 0, a, b).astype(np.float32)
    raise ProgramError(f"unknown op {op!r}")


def run_scalar(prog, ctx: Ctx) -> np.ndarray:
    v = evaluate(prog, ctx)
    if _is_field(v):
        raise ProgramError("program returns a FIELD; wrap it in sum/max/count/...")
    v = np.asarray(v, np.float32)
    if not np.all(np.isfinite(v)):
        v = np.nan_to_num(v, nan=0.0, posinf=0.0, neginf=0.0)
    return v


def size(prog) -> int:
    if isinstance(prog, dict):
        return 1 + sum(size(a) for a in prog.get("args", []) if isinstance(a, (dict, int, float)))
    return 1


# ------------------------------------------------------------------------- feature bank

def _P(op, **kw):
    args = kw.pop("args", None)
    d = {"op": op, **kw}
    if args is not None:
        d["args"] = args
    return d


def feature_bank() -> List[Tuple[str, dict]]:
    """~250 mechanical combinations of primitive x side x zone (named by construction)."""
    bank = []
    zones = [("your_home", {"name": "your_home"}), ("your_outer", {"name": "your_outer"}),
             ("opp_outer", {"name": "opp_outer"}), ("opp_home", {"name": "opp_home"})]
    blocks = [(f"pts{a}-{a + 2}", {"from": a, "to": a + 2}) for a in range(1, 25, 3)]
    for s in ("you", "opp"):
        fields = [("checkers", _P("checkers", side=s)), ("held", _P("held", side=s)),
                  ("blots", _P("blot", side=s)), ("pinning", _P("pinning", side=s)),
                  ("trapped", _P("trapped", side=s)),
                  ("blot_shots", _P("mul", args=[_P("blot", side=s), _P("shots", side=s)]))]
        for fn, f in fields:
            bank.append((f"{s}.{fn}", _P("sum", args=[f])))
            for zn, z in zones + blocks:
                bank.append((f"{s}.{fn}@{zn}", _P("sum", args=[_P("mul", args=[f, _P("zone", **z)])])))
        bank += [
            (f"{s}.pips", _P("pips", side=s)), (f"{s}.borne_off", _P("borne_off", side=s)),
            (f"{s}.on_start", _P("on_start", side=s)), (f"{s}.max_prime", _P("max_prime", side=s)),
            (f"{s}.rear", _P("rear", side=s)),
            (f"{s}.rolls_hitting_blots", _P("rolls_hitting", side=s, args=[_P("blot", side=s)])),
            (f"{s}.last_start_checker", _P("eq", args=[_P("on_start", side=s), 1])),
            (f"{s}.stacks3plus", _P("count", args=[_P("ge", args=[_P("checkers", side=s), 3])])),
            (f"{s}.spare_checkers", _P("sum", args=[_P("max2", args=[_P("sub", args=[_P("checkers", side=s), 2]), 0])])),
            # round 2 (#336): mobility and "still to pass" primitives
            (f"{s}.blocked_rolls", _P("blocked_rolls", side=s)),
            (f"{s}.mobility", _P("sum", args=[_P("mul", args=[_P("mobile", side=s), _P("checkers", side=s)])])),
            (f"{s}.immobile_checkers", _P("sum", args=[_P("mul", args=[_P("checkers", side=s),
                                                                        _P("eq", args=[_P("mobile", side=s), 0])])])),
            (f"{s}.pins_with_enemy_behind", _P("sum", args=[_P("mul", args=[_P("pinning", side=s), _P("behind", side=_other(s), args=[
                _P("add", args=[_P("checkers", side=_other(s)), _P("trapped", side=_other(s))])])])])),
            (f"{s}.blots_facing_enemy", _P("sum", args=[_P("mul", args=[_P("blot", side=s), _P("behind", side=_other(s), args=[
                _P("checkers", side=_other(s))])])])),
        ]
    # relational: checkers of yours within 1-6 pips in front of (i.e. able to land on) opp's start / blots
    bank += [
        ("you.builders_near_opp_start", _P("sum", args=[_P("mul", args=[_P("checkers", side="you"), _P("zone", **{"from": 2, "to": 7})])])),
        ("opp.builders_near_your_start", _P("sum", args=[_P("mul", args=[_P("checkers", side="opp"), _P("zone", **{"from": 18, "to": 23})])])),
        ("you.held_in_front_of_opp_rear", _P("sum", args=[_P("mul", args=[_P("held", side="you"),
                                                                          _P("gt", args=[_P("point"), _P("first", args=[_P("add", args=[_P("checkers", side="opp"), _P("trapped", side="opp")])])])])])),
        ("contact", _P("contact")),
        ("pip_diff", _P("sub", args=[_P("pips", side="opp"), _P("pips", side="you")])),
    ]
    return bank


def feature_bank_fevga() -> List[Tuple[str, dict]]:
    """Fevga: no blots/pins/shots. Fields x side x zone + blocking/timing scalars."""
    bank = []
    zones_ = [(z, {"name": z}) for z in ("your_home", "opp_start_table", "opp_home", "your_start_table")]
    blocks = [(f"pts{a}-{a + 2}", {"from": a, "to": a + 2}) for a in range(1, 25, 3)]
    for s in ("you", "opp"):
        o = _other(s)
        fields = [("checkers", _P("checkers", side=s)), ("held", _P("held", side=s)),
                  ("singles", _P("single", side=s)),
                  ("spares", _P("max2", args=[_P("sub", args=[_P("checkers", side=s), 1]), 0])),
                  ("reach_open", _P("mul", args=[_P("reach", side=s), _P("open", side=s)]))]
        for fn, f in fields:
            bank.append((f"{s}.{fn}", _P("sum", args=[f])))
            for zn, z in zones_ + blocks:
                bank.append((f"{s}.{fn}@{zn}", _P("sum", args=[_P("mul", args=[f, _P("zone", **z)])])))
        bank += [
            (f"{s}.pips", _P("pips", side=s)), (f"{s}.borne_off", _P("borne_off", side=s)),
            (f"{s}.on_start", _P("on_start", side=s)), (f"{s}.max_prime", _P("max_prime", side=s)),
            (f"{s}.rear", _P("rear", side=s)), (f"{s}.locked", _P("locked", side=s)),
            (f"{s}.stacks3plus", _P("count", args=[_P("ge", args=[_P("checkers", side=s), 3])])),
            (f"{s}.blocked_rolls", _P("blocked_rolls", side=s)),
            (f"{s}.mobility", _P("sum", args=[_P("mul", args=[_P("mobile", side=s), _P("checkers", side=s)])])),
            (f"{s}.immobile_checkers", _P("sum", args=[_P("mul", args=[_P("checkers", side=s),
                                                                        _P("eq", args=[_P("mobile", side=s), 0])])])),
            # blocking: points of s that the other side's checkers still have to pass, and
            # the other side's checkers that still have to pass s's points
            (f"{s}.points_in_front_of_enemy", _P("sum", args=[_P("mul", args=[_P("held", side=s), _P("gt", args=[
                _P("behind", side=o, args=[_P("checkers", side=o)]), 0])])])),
            (f"{s}.enemy_checkers_behind_points", _P("sum", args=[_P("mul", args=[_P("checkers", side=o), _P("ahead", side=o, args=[
                _P("held", side=s)])])])),
            (f"{s}.points_in_enemy_path6", _P("sum", args=[_P("mul", args=[_P("held", side=s), _P("gt", args=[
                _P("window", lo=-6, hi=6, args=[_P("checkers", side=o)]), 0])])])),
        ]
    bank += [("contact", _P("contact")),
             ("pip_diff", _P("sub", args=[_P("pips", side="opp"), _P("pips", side="you")]))]
    # timing and walls (follow-up to #333: quantities the namers kept approximating)
    for s in ("you", "opp"):
        n = _P("checkers", side=s)
        wall, gap = _P("wall", side=s), _P("gap", side=s)
        bank += [
            (f"{s}.timing", _P("timing", side=s)),
            (f"{s}.checkers_x_wall_ahead", _P("sum", args=[_P("mul", args=[n, wall])])),
            (f"{s}.checkers_facing_wall3_within6", _P("sum", args=[_P("mul", args=[n, _P("and", args=[
                _P("ge", args=[wall, 3]), _P("and", args=[_P("gt", args=[gap, 0]), _P("le", args=[gap, 6])])])])])),
            (f"{s}.checkers_x_gap", _P("sum", args=[_P("mul", args=[n, gap])])),
        ]
    return bank


@lru_cache(maxsize=1)
def _bank_dict():
    return dict(bank_programs())


def feature_bank_std() -> List[Tuple[str, dict]]:
    """Standard Plakoto: the house bank plus the mother rules and the 2-point bear-off."""
    bank = feature_bank()
    for s in ("you", "opp"):
        o = _other(s)
        start = {"from": 24, "to": 24} if s == "you" else {"from": 1, "to": 1}
        bank += [
            (f"{s}.mother_pinned", _P("mother_pinned", side=s)),
            # s pins the other mother but still has checkers on its own start to clear
            (f"{s}.pins_mother_start_left", _P("mul", args=[_P("mother_pinned", side=o), _P("on_start", side=s)])),
            # s's last start checker (the mother) alone, and the rolls that pin it
            (f"{s}.mother_shots", _P("sum", args=[_P("mul", args=[_P("blot", side=s), _P("shots", side=s),
                                                                  _P("zone", **start)])])),
            (f"{s}.has_borne_off", _P("gt", args=[_P("borne_off", side=s), 0])),
        ]
    return bank


def feature_bank_portes() -> List[Tuple[str, dict]]:
    """Portes: fields x side x zone (no pins) + hitting, the bar and entering."""
    bank = []
    zones_ = [(z, {"name": z}) for z in ("your_home", "your_outer", "opp_outer", "opp_home")]
    blocks = [(f"pts{a}-{a + 2}", {"from": a, "to": a + 2}) for a in range(1, 25, 3)]
    for s in ("you", "opp"):
        o = _other(s)
        fields = [("checkers", _P("checkers", side=s)), ("held", _P("held", side=s)),
                  ("blots", _P("blot", side=s)),
                  ("blot_shots", _P("mul", args=[_P("blot", side=s), _P("shots", side=s)]))]
        for fn, f in fields:
            bank.append((f"{s}.{fn}", _P("sum", args=[f])))
            for zn, z in zones_ + blocks:
                bank.append((f"{s}.{fn}@{zn}", _P("sum", args=[_P("mul", args=[f, _P("zone", **z)])])))
        home = {"name": "your_home"} if s == "you" else {"name": "opp_home"}
        entry = {"name": "opp_home"} if s == "you" else {"name": "your_home"}
        bank += [
            (f"{s}.pips", _P("pips", side=s)), (f"{s}.borne_off", _P("borne_off", side=s)),
            (f"{s}.on_start", _P("on_start", side=s)), (f"{s}.max_prime", _P("max_prime", side=s)),
            (f"{s}.rear", _P("rear", side=s)),
            (f"{s}.bar", _P("bar", side=s)), (f"{s}.entry_open", _P("entry_open", side=s)),
            (f"{s}.on_bar_x_closed", _P("mul", args=[_P("bar", side=s), _P("sub", args=[6, _P("entry_open", side=s)])])),
            (f"{s}.rolls_hitting_blots", _P("rolls_hitting", side=s, args=[_P("blot", side=s)])),
            (f"{s}.stacks3plus", _P("count", args=[_P("ge", args=[_P("checkers", side=s), 3])])),
            (f"{s}.spare_checkers", _P("sum", args=[_P("max2", args=[_P("sub", args=[_P("checkers", side=s), 2]), 0])])),
            (f"{s}.blocked_rolls", _P("blocked_rolls", side=s)),
            (f"{s}.mobility", _P("sum", args=[_P("mul", args=[_P("mobile", side=s), _P("checkers", side=s)])])),
            (f"{s}.home_points", _P("sum", args=[_P("mul", args=[_P("held", side=s), _P("zone", **home)])])),
            # back checkers: still in the other side's home, or on the bar
            (f"{s}.back_checkers", _P("add", args=[_P("bar", side=s), _P("sum", args=[_P("mul", args=[
                _P("checkers", side=s), _P("zone", **entry)])])])),
            (f"{s}.anchors", _P("sum", args=[_P("mul", args=[_P("held", side=s), _P("zone", **entry)])])),
            # each blot x the enemy checkers that can still reach it (behind it on their path, or on the bar)
            (f"{s}.blots_facing_enemy", _P("sum", args=[_P("mul", args=[_P("blot", side=s), _P("add", args=[
                _P("behind", side=o, args=[_P("checkers", side=o)]), _P("bar", side=o)])])])),
            (f"{s}.points_in_front_of_enemy", _P("sum", args=[_P("mul", args=[_P("held", side=s), _P("gt", args=[
                _P("behind", side=o, args=[_P("checkers", side=o)]), 0])])])),
        ]
    bank += [("contact", _P("contact")),
             ("pip_diff", _P("sub", args=[_P("pips", side="opp"), _P("pips", side="you")]))]
    return bank


@lru_cache(maxsize=1)
def bank_programs():
    return (feature_bank_fevga() if V.FEVGA else feature_bank_std() if V.STD
            else feature_bank_portes() if V.PORTES else feature_bank())


def bank_matrix(ctx: Ctx) -> Tuple[List[str], np.ndarray]:
    names, cols = [], []
    for n, p in bank_programs():
        names.append(n)
        cols.append(run_scalar(p, ctx))
    return names, np.stack(cols, 1)


def to_text(prog) -> str:
    return json.dumps(prog, separators=(",", ":"))
