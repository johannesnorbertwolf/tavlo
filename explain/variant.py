"""Which game the explainer studies (house Plakoto, standard Plakoto, Fevga or Portes), chosen
once per process with `$EXPLAIN_VARIANT` ("plakoto", the default, "plakoto_standard", "fevga" or
"portes").

Portes (#334) is backgammon without the cube: a blot that is landed on is hit to its owner's
bar and must re-enter in the opponent's home before anything else moves; a gammon (the loser
has borne off none) is 2 points. Its coordinates are Plakoto's (White runs slot 1 -> 24). The
domain board (`PortesBoard`, a signed slot array with the bars on slots 0 / 25) is wrapped in
`ExplainPortesBoard`, which adds the `n` / `color` / `pinned` arrays the shared code reads
(no pins ever; the bars show as slot 0 = White's, slot 25 = Black's).

Standard Plakoto (#335) shares house Plakoto's board, coordinates and pins; it differs in
the end of the game (mother pin: a 2-point win once the pinner's own start is empty; both
mothers pinned = draw; 2 points when the loser has borne off none), the move rules (max dice,
larger die, larger-die bear-off from the highest point) and its net (`plakoto_std_v1` =
`unary_v3` + 8 mother/bear-off features). Shared Plakoto code runs for it unless `STD`.

Everything rules-specific that the shared pipeline needs goes through `V`:
model/config, board class, the side-relative coordinates, the per-side path order of
slots, and the mechanical snapshot used by the event grammar (`explain/play.py`).

Coordinates (both games): points 1..24 on YOUR path, i.e. your point p is 25 minus your
path index. You start on 24 and bear off from 1..6. The opponent's path in these points:
- Plakoto (both rule sets): 1 -> 24 (starts on your 1, home 19..24).
- Fevga: 12 -> 1, then 24 -> 13 (starts on your 12, home 13..18; both sides run the same
  way round, so the opponent's path wraps in your coordinates).
"""
from __future__ import annotations

import os
from typing import Dict, List

from domain.constants import WHITE

NAME = os.environ.get("EXPLAIN_VARIANT", "plakoto").lower()
if NAME not in ("plakoto", "plakoto_standard", "fevga", "portes"):
    raise SystemExit(f"EXPLAIN_VARIANT must be plakoto, plakoto_standard, fevga or portes, not {NAME!r}")
FEVGA = NAME == "fevga"
STD = NAME == "plakoto_standard"
PORTES = NAME == "portes"
#: games scored 1 or 2 points (the net's value is 0.5 + points / 4)
TWO_POINT = FEVGA or STD or PORTES
#: ended games are valued by the ruleset's terminal value (0.5 + points / 4; draw 0.5), as
#: the agent does: every 2-point variant (Fevga too since the #334 follow-up; before, its
#: explainer valued every win 1.0 / every loss 0.0).
TERMINAL_VALUE = TWO_POINT
#: file suffix of the variant's outputs (vocabulary, resources, fixtures, results)
SUFFIX = "" if NAME == "plakoto" else "_" + NAME     # = the app's ExplainResources.name rule


def opp_path_points(variant: str = NAME) -> List[int]:
    """The opponent's path as YOUR points, from its start to its last home point."""
    if variant == "fevga":
        return list(range(12, 0, -1)) + list(range(24, 12, -1))
    return list(range(1, 25))


def you_path_points() -> List[int]:
    return list(range(24, 0, -1))


if FEVGA:
    from domain.fevga_board import FevgaBoard as BoardClass, SLOT_OF, PATH_OF

    CONFIG = "config/config-fevga.yml"
    MODEL = "models/fevga_gold_v4.pth"
    MODEL_TAG = "fevga_gold_v4"
    OLDER = ["models/fevga_gold_v1.pth", "models/fevga_gold_v2.pth", "models/fevga_gold_v3.pth"]
    SMART_N = 20
    OUT_DEFAULT = "training_runs/explain_fevga"

    def to_you(i: int, you: int) -> int:
        return 25 - PATH_OF[you][i]

    def from_you(p: int, you: int) -> int:
        return SLOT_OF[you][25 - p]

    def path_slots(c: int) -> List[int]:
        return [SLOT_OF[c][k] for k in range(1, 25)]

    def set_point(b, i, color, n, pinned=False):
        b.set_point(i, color, n)
else:
    if PORTES:
        from domain.portes_board import PortesBoard as _PortesBoard

        class ExplainPortesBoard(_PortesBoard):
            """PortesBoard + the `n` / `color` / `pinned` arrays (slots 0..25) of the shared
            explain code, rebuilt lazily after every change. Bars: slot 0 = White's, 25 =
            Black's; borne-off checkers are only in `borne_off`. Nothing is ever pinned."""
            __slots__ = ("_nc",)

            def __init__(self) -> None:
                super().__init__()
                self._nc = None

            def _arrays(self):
                if self._nc is None:
                    p = self.p
                    self._nc = ([abs(v) for v in p], [(1 if v > 0 else -1) if v else 0 for v in p])
                return self._nc

            @property
            def n(self):
                return self._arrays()[0]

            @property
            def color(self):
                return self._arrays()[1]

            @property
            def pinned(self):
                return [False] * 26

            def clone(self):
                b = ExplainPortesBoard.__new__(ExplainPortesBoard)
                b.p = self.p[:]
                b.borne_off = dict(self.borne_off)
                b._nc = None
                return b

            def apply_half(self, src, dst, c):
                self._nc = None
                return super().apply_half(src, dst, c)

            def undo_half(self, entry):
                self._nc = None
                super().undo_half(entry)

            def set_point(self, i, color, n, pinned=False):
                self._nc = None
                self.p[i] = color * n

            def is_off_board(self, i):
                return i <= 0 or i >= 25

            def is_over(self):
                return self.has_won(1) or self.has_won(-1)

        BoardClass = ExplainPortesBoard
        CONFIG = "config/config-portes.yml"
        MODEL = "models/portes_gold_v5.pth"
        MODEL_TAG = "portes_gold_v5"
        OLDER = ["models/portes_gold_v1.pth", "models/portes_gold_v2.pth",
                 "models/portes_gold_v3.pth", "models/portes_gold_v4.pth"]
        SMART_N = 18          # portes_v1 smart block (from the side on roll)
        OUT_DEFAULT = "training_runs/explain_portes"
    elif STD:
        from domain.plakoto_standard_board import StandardPlakotoBoard as BoardClass

        CONFIG = "config/config-plakoto-standard.yml"
        MODEL = "models/plakoto_standard_gold_v7.pth"
        MODEL_TAG = "plakoto_standard_gold_v7"
        OLDER = ["models/plakoto_standard_gold_v3.pth", "models/plakoto_standard_gold_v4.pth",
                 "models/plakoto_standard_gold_v5.pth", "models/plakoto_standard_gold_v6.pth"]
        SMART_N = 26          # the 18 unary_v3 smart features + the 8 mother/bear-off features
        OUT_DEFAULT = "training_runs/explain_std"
    else:
        from domain.board import Board as BoardClass

        CONFIG = "config/config.yml"
        MODEL = "models/gold_v11.pth"
        MODEL_TAG = "gold_v11"
        OLDER = ["models/gold_v5.pth", "models/gold_v7.pth", "models/gold_v9.pth", "models/gold_v10.pth"]
        SMART_N = 18
        OUT_DEFAULT = "training_runs/explain_e0"

    def to_you(i: int, you: int) -> int:
        return 25 - i if you == WHITE else i

    def from_you(p: int, you: int) -> int:
        return 25 - p if you == WHITE else p

    def path_slots(c: int) -> List[int]:
        return list(range(1, 25)) if c == WHITE else list(range(24, 0, -1))

    def set_point(b, i, color, n, pinned=False):
        b.set_point(i, color, n, pinned=pinned)


# ----------------------------------------------------------------------------- Fevga snapshot

FEVGA_SNAP_KEYS = ("held", "singles", "start", "max_prime", "borne", "home_held", "pips", "rear",
                   "locked", "behind_prime")


def _runs(flags: List[bool]) -> List[tuple]:
    """(start, length) of runs of True in flags (index order)."""
    out, k = [], 0
    while k < len(flags):
        if flags[k]:
            j = k
            while j < len(flags) and flags[j]:
                j += 1
            out.append((k, j - k))
            k = j
        else:
            k += 1
    return out


def fevga_snapshot(b, c: int) -> Dict[str, int]:
    """Mechanical state of side c in Fevga (rules-level counts only).

    behind_prime = c's checkers that still have to pass a block of >= 4 consecutive
    opponent points on c's own path (the Fevga analogue of "trapped")."""
    slots = path_slots(c)
    mine = [b.n[s] if b.color[s] == c else 0 for s in slots]           # index k = path k+1
    theirs = [b.n[s] > 0 and b.color[s] == -c for s in slots]
    held = [m >= 1 for m in mine]
    prime = max((ln for _st, ln in _runs(held)), default=0)
    pips = sum(m * (25 - (k + 1)) for k, m in enumerate(mine))
    rear = next((k + 1 for k, m in enumerate(mine) if m), 25)
    unlocked = b.borne_off[c] > 0 or any(mine[k] for k in range(13, 24))   # path >= 14
    behind = 0
    for st, ln in _runs(theirs):
        if ln >= 4:
            behind = max(behind, sum(mine[:st]))
    return {"held": sum(held), "singles": sum(1 for m in mine if m == 1), "start": mine[0],
            "max_prime": prime, "borne": b.borne_off[c], "home_held": sum(held[18:]),
            "pips": pips, "rear": rear, "locked": int(not unlocked), "behind_prime": behind}


def fevga_is_race(b) -> bool:
    """No contact: no checker of either side still has an enemy checker ahead on its path."""
    for c in (WHITE, -WHITE):
        slots = path_slots(c)
        seen_mine = False
        for s in slots:
            if b.n[s] and b.color[s] == c:
                seen_mine = True
            elif b.n[s] and b.color[s] == -c and seen_mine:
                return False
    return True


# ----------------------------------------------------------------------------- Portes

def initial_board(eng):
    """The starting board of a game (Portes: the explain wrapper class)."""
    if PORTES:
        return BoardClass.initial()
    return eng.ruleset.initial_board(eng.config)


def bar_count(b, c: int) -> int:
    """Portes: c's checkers on the bar (0 elsewhere)."""
    return b.bar(c) if PORTES else 0


def terminal(b) -> bool:
    """The game is over and its value is the ruleset's terminal value (2-point variants)."""
    if not TERMINAL_VALUE:
        return False
    if hasattr(b, "is_over"):
        return b.is_over()
    return b.has_won(1) or b.has_won(-1)     # FevgaBoard has no is_over
