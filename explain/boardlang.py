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

ZONES = {"your_home": (1, 6), "your_outer": (7, 12), "opp_outer": (13, 18), "opp_home": (19, 24), "all": (1, 24)}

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
        self._cache: Dict[str, np.ndarray] = {}

    def side(self, s: str):
        if s in ("you", "me"):
            return self.me_n, self.me_trap, self.op_trap, -1
        if s == "opp":
            return self.op_n, self.op_trap, self.me_trap, +1
        raise ProgramError(f"bad side {s!r}")

    # direction of travel in your coordinates: you -1, opp +1
    def held(self, s):
        n, _tr, pinning, _ = self.side(s)
        return ((n >= 2) | ((n >= 1) & (pinning > 0))).astype(np.float32)

    def blot(self, s):
        n, _tr, pinning, _ = self.side(s)
        return ((n == 1) & (pinning == 0)).astype(np.float32)

    def open_for(self, s):
        """Points where side s may land."""
        other = "opp" if s in ("you", "me") else "you"
        on, _otr, opinning, _ = self.side(other)
        _n, trapped, _p, _ = self.side(s)
        blocked = (on >= 2) | ((on == 1) & (opinning > 0))
        return (~blocked).astype(np.float32)

    def all_home(self, s):
        """[N] bool: every checker of side s is in its home board (none trapped)."""
        n, tr, _p, d = self.side(s)
        outside = (n + tr)[:, 6:] if d < 0 else (n + tr)[:, :18]
        return (outside.sum(1) == 0)

    def mobile(self, s):
        """[N, 24]: number of die values 1..6 a free checker of side s on p can play."""
        key = "mobile_" + s
        if key in self._cache:
            return self._cache[key]
        n, _tr, _p, d = self.side(s)
        op = self.open_for(s) > 0
        home = self.all_home(s)[:, None]
        out = np.zeros((self.N, 24), np.float32)
        idx = np.arange(24)
        for die in range(1, 7):
            tgt = np.zeros_like(op)
            if d > 0:
                tgt[:, :-die] = op[:, die:]
                off = (idx == 24 - die)[None, :]      # opp: point p bears off with 25 - p
            else:
                tgt[:, die:] = op[:, :-die]
                off = (idx == die - 1)[None, :]       # you: point p bears off with p
            out += (tgt | (off & home)).astype(np.float32)
        out *= (n > 0)
        self._cache[key] = out
        return out

    def reach(self, attacker: str):
        """[36, N, 24] bool: can attacker land on point p with roll r (ordered)."""
        key = "reach_" + attacker
        if key in self._cache:
            return self._cache[key]
        n, _tr, _pin, direction = self.side(attacker)
        src = n > 0
        op = self.open_for(attacker) > 0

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
        self._cache[key] = res
        return res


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
    if op == "blot":
        return ctx.blot(side)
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
            if prog["name"] not in ZONES:
                raise ProgramError(f"unknown zone {prog['name']}")
            lo, hi = ZONES[prog["name"]]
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
    if op == "pips":
        n, tr, _p, d = ctx.side(side)
        dist = np.arange(1, 25, dtype=np.float32) if d < 0 else (25 - np.arange(1, 25, dtype=np.float32))
        return ((n + tr) * dist).sum(1)
    if op == "borne_off":
        return (ctx.me_off if side in ("you", "me") else ctx.op_off).copy()
    if op == "on_start":
        n = ctx.side(side)[0]
        return n[:, 23].copy() if side in ("you", "me") else n[:, 0].copy()
    if op == "start_trapped":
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
    if op == "blocked_rolls":
        n, _tr, _p, d = ctx.side(side)
        op_ = ctx.open_for(side) > 0
        home = ctx.all_home(side)[:, None]
        idx = np.arange(24)
        can = []
        for die in range(1, 7):
            tgt = np.zeros_like(op_)
            if d > 0:
                tgt[:, :-die] = op_[:, die:]
                off = (idx == 24 - die)[None, :]
            else:
                tgt[:, die:] = op_[:, :-die]
                off = (idx == die - 1)[None, :]
            can.append(((tgt | (off & home)) & (n > 0)).any(1))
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
        return (my_rear > opp_rear).astype(np.float32)
    if op == "rear":
        n, tr, _p, d = ctx.side(side)
        occ = (n + tr) > 0
        pts = np.arange(1, 25)
        if d < 0:   # you: start 24 -> steps from start = 25 - p
            v = np.where(occ, 25 - pts, 99).min(1)
        else:
            v = np.where(occ, pts, 99).min(1)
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


@lru_cache(maxsize=1)
def _bank_dict():
    return dict(feature_bank())


@lru_cache(maxsize=1)
def bank_programs():
    return feature_bank()


def bank_matrix(ctx: Ctx) -> Tuple[List[str], np.ndarray]:
    names, cols = [], []
    for n, p in bank_programs():
        names.append(n)
        cols.append(run_scalar(p, ctx))
    return names, np.stack(cols, 1)


def to_text(prog) -> str:
    return json.dumps(prog, separators=(",", ":"))
