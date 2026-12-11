"""Shared plumbing for the explainer research package (E0).

- `Engine`: gold_v11 + its encoder + layer-wise access to the MLP (activations,
  value from a hidden layer, integrated gradients).
- `Pos`: a side-relative position snapshot ("you" = the side that just moved,
  "opp" = the side on roll), in YOUR path coordinates: your checkers run 24 -> 1,
  your home is 1..6, the opponent starts on your 1 and runs 1 -> 24.
- move notation in the app's mover-relative style (`64: 13/7^ 8/4`).

Value convention everywhere: win probability of YOU after your move, i.e.
1 - net(position encoded for the opponent on roll) — exactly what `Agent` scores.
"""
from __future__ import annotations

import os
import sys
from dataclasses import dataclass
from typing import List, Optional, Sequence, Tuple

import numpy as np
import torch

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from config.config_loader import ConfigLoader  # noqa: E402
from ai.checkpoint_io import load_agent_from_checkpoint  # noqa: E402
from domain.board import Board  # noqa: E402
from domain.constants import WHITE, BLACK  # noqa: E402
from domain.move import Move  # noqa: E402

from explain import variant as V  # noqa: E402

DEFAULT_CONFIG = os.path.join(ROOT, V.CONFIG)
DEFAULT_MODEL = os.path.join(ROOT, V.MODEL)
OUT_DIR = os.environ.get("EXPLAIN_OUT", os.path.join(ROOT, V.OUT_DEFAULT))

DICE_OUTCOMES: List[Tuple[int, int, float]] = []
for _i in range(1, 7):
    for _j in range(_i, 7):
        DICE_OUTCOMES.append((_i, _j, (1 / 36) if _i == _j else (2 / 36)))


def out_path(*parts: str) -> str:
    p = os.path.join(OUT_DIR, *parts)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    return p


# ----------------------------------------------------------------------------- engine

class Engine:
    """gold_v11 with layer access. Layer index k: 0 = input, 1 = L1, 2 = L2, 3 = L3."""

    def __init__(self, model_path: str = DEFAULT_MODEL, config_path: str = DEFAULT_CONFIG):
        self.config = ConfigLoader(config_path)
        self.agent, self.meta = load_agent_from_checkpoint(model_path, self.config)
        self.net = self.agent.board_evaluator.eval()
        self.enc = self.agent.board_encoder
        self.ruleset = self.agent.ruleset
        self.layers = self.net.layers
        for p in self.net.parameters():
            p.requires_grad_(False)

    # --- encoding -------------------------------------------------------------------
    def encode_after(self, board: Board, mover: int) -> np.ndarray:
        """Encoding of `board` right after `mover` moved (opponent on roll)."""
        return self.enc.encode_board(board, is_whites_turn=(mover != WHITE))

    # --- layer helpers (x: torch [N, 486] float32) ----------------------------------
    def acts(self, x: torch.Tensor, upto: int) -> torch.Tensor:
        h = x
        for li in range(upto):
            h = torch.relu(self.layers[li](h))
        return h

    def value_from(self, layer: int, h: torch.Tensor) -> torch.Tensor:
        """YOUR win prob from activation `h` at hidden layer `layer`."""
        for li in range(layer, len(self.layers) - 1):
            h = torch.relu(self.layers[li](h))
        return 1.0 - torch.sigmoid(self.layers[-1](h)).squeeze(-1)

    def values(self, X: np.ndarray) -> np.ndarray:
        with torch.no_grad():
            return self.value_from(0, torch.from_numpy(np.asarray(X, dtype=np.float32))).numpy()

    def layer_acts(self, X: np.ndarray, layer: int) -> np.ndarray:
        with torch.no_grad():
            return self.acts(torch.from_numpy(np.asarray(X, dtype=np.float32)), layer).numpy()

    def ig(self, layer: int, h_from: torch.Tensor, h_to: torch.Tensor, steps: int = 32) -> np.ndarray:
        """Integrated gradients of YOUR value along h_from -> h_to (sums to the gap)."""
        alphas = (torch.arange(steps, dtype=torch.float32) + 0.5) / steps
        path = h_from.unsqueeze(0) + alphas.unsqueeze(1) * (h_to - h_from).unsqueeze(0)
        path.requires_grad_(True)
        out = self.value_from(layer, path).sum()
        (grad,) = torch.autograd.grad(out, path)
        return (grad.mean(0) * (h_to - h_from)).detach().numpy()

    # --- move evaluation ------------------------------------------------------------
    def legal_moves(self, board: Board, color: int, d1: int, d2: int) -> List[Move]:
        from domain.dice import Dice
        dice = Dice(6)
        dice.set(d1, d2)
        return self.ruleset.legal_moves(board, color, dice)

    def static_values(self, board: Board, moves: Sequence[Move], color: int) -> List[float]:
        return self.agent.evaluate_moves(board, list(moves), color, lookahead_plies=1)

    def twoply_values(self, board: Board, moves: Sequence[Move], color: int) -> List[float]:
        return self.agent.evaluate_moves(board, list(moves), color, lookahead_plies=2)


# ----------------------------------------------------------------------------- positions

def to_you(i: int, you: int) -> int:
    """Board slot (1..24) -> YOUR point (your checkers run 24 -> 1); see explain/variant.py."""
    return V.to_you(i, you)


def from_you(p: int, you: int) -> int:
    return V.from_you(p, you)


@dataclass
class Pos:
    """Side-relative snapshot. Arrays are length 24, index p-1 = your point p."""
    me_n: np.ndarray        # your free (top) checkers on p
    op_n: np.ndarray        # opponent's free checkers on p
    me_pinned: np.ndarray   # 1 if one of YOUR checkers is trapped under the opponent on p
    op_pinned: np.ndarray   # 1 if an OPPONENT checker is trapped under you on p
    me_off: int
    op_off: int
    me_bar: int = 0         # Portes: your checkers on the bar (= your point 25)
    op_bar: int = 0         # Portes: the opponent's checkers on the bar (= your point 0)

    @staticmethod
    def from_board(board: Board, you: int) -> "Pos":
        if V.PORTES:
            me_n, op_n = np.zeros(24, np.int8), np.zeros(24, np.int8)
            z = np.zeros(24, np.int8)
            for i in range(1, 25):
                v = board.p[i] * you
                if v:
                    (me_n if v > 0 else op_n)[to_you(i, you) - 1] = abs(v)
            return Pos(me_n, op_n, z, z.copy(), board.borne_off[you], board.borne_off[-you],
                       board.bar(you), board.bar(-you))
        me_n = np.zeros(24, np.int8)
        op_n = np.zeros(24, np.int8)
        me_p = np.zeros(24, np.int8)
        op_p = np.zeros(24, np.int8)
        for i in range(1, 25):
            n = board.n[i]
            if n == 0:
                continue
            p = to_you(i, you) - 1
            if board.color[i] == you:
                me_n[p] = n
                if board.pinned[i]:
                    op_p[p] = 1
            else:
                op_n[p] = n
                if board.pinned[i]:
                    me_p[p] = 1
        return Pos(me_n, op_n, me_p, op_p, board.borne_off[you], board.borne_off[-you])

    def to_row(self) -> np.ndarray:
        tail = [self.me_off, self.op_off] + ([self.me_bar, self.op_bar] if V.PORTES else [])
        return np.concatenate([self.me_n, self.op_n, self.me_pinned, self.op_pinned, tail]).astype(np.int8)

    @staticmethod
    def from_row(r: np.ndarray) -> "Pos":
        r = np.asarray(r)
        bars = (int(r[98]), int(r[99])) if len(r) > 98 else (0, 0)
        return Pos(r[0:24], r[24:48], r[48:72], r[72:96], int(r[96]), int(r[97]), *bars)

    def to_board(self, you: int) -> Board:
        if V.PORTES:
            b = V.BoardClass()
            for p in range(24):
                i = from_you(p + 1, you)
                if self.me_n[p]:
                    b.set_point(i, you, int(self.me_n[p]))
                elif self.op_n[p]:
                    b.set_point(i, -you, int(self.op_n[p]))
            for c, k in ((you, self.me_bar), (-you, self.op_bar)):
                b.set_point(0 if c == WHITE else 25, c, int(k))
            b.borne_off = {you: int(self.me_off), -you: int(self.op_off)}
            return b
        b = V.BoardClass()
        for p in range(24):
            i = from_you(p + 1, you)
            if self.me_n[p]:
                V.set_point(b, i, you, int(self.me_n[p]), pinned=bool(self.op_pinned[p]))
            elif self.op_n[p]:
                V.set_point(b, i, -you, int(self.op_n[p]), pinned=bool(self.me_pinned[p]))
        b.borne_off = {you: self.me_off, -you: self.op_off}
        # the bear-off trays hold the borne-off checkers too (Black's slot 0, White's slot 25),
        # as on a played board -- the encoder reads the trays
        for c, k in ((you, self.me_off), (-you, self.op_off)):
            slot = 0 if c == BLACK else 25
            b.n[slot] = int(k)
            b.color[slot] = c if k else 0
        return b

    def pips(self) -> Tuple[int, int]:
        idx = np.arange(1, 25)
        me = int(((self.me_n + self.me_pinned) * idx).sum())
        # opponent: pips = 25 - its path index; its path in your points is V.opp_path_points()
        dist = np.zeros(24, np.int64)
        for k, p in enumerate(V.opp_path_points()):
            dist[p - 1] = 24 - k
        op = int(((self.op_n + self.op_pinned) * dist).sum())
        return me + 25 * int(self.me_bar), op + 25 * int(self.op_bar)

    def render(self) -> str:
        """Compact list format for LLM prompts (never ask a model to count from it)."""
        def side(n, trapped, mine):
            parts = []
            for p in range(24, 0, -1):
                k = int(n[p - 1])
                if k:
                    tag = ""
                    if k == 1 and not (self.op_pinned if mine else self.me_pinned)[p - 1]:
                        tag = "(blot)"
                    if (self.op_pinned if mine else self.me_pinned)[p - 1]:
                        tag += "(pinning)"
                    parts.append(f"{p}:{k}{tag}")
            pins = [str(p) for p in range(24, 0, -1) if trapped[p - 1]]
            s = " ".join(parts)
            if pins:
                s += "  | pinned under opponent on " + ",".join(pins)
            return s
        me_pip, op_pip = self.pips()
        if V.PORTES:
            def pside(n):
                return " ".join(f"{p}:{int(n[p - 1])}" + ("(blot)" if n[p - 1] == 1 else "")
                                for p in range(24, 0, -1) if n[p - 1])
            return (f"YOU (path 24->1, home 1-6, you enter on 24..19): {pside(self.me_n)}  bar={self.me_bar} "
                    f"off={self.me_off} pips={me_pip}\n"
                    f"OPP (path 1->24, home 19-24, enters on your 1..6): {pside(self.op_n)}  bar={self.op_bar} "
                    f"off={self.op_off} pips={op_pip}")
        if V.FEVGA:
            def fside(n):
                return " ".join(f"{p}:{int(n[p - 1])}" for p in range(24, 0, -1) if n[p - 1])
            return (f"YOU (path 24->1, start 24, home 1-6): {fside(self.me_n)}  off={self.me_off} pips={me_pip}\n"
                    f"OPP (path 12->1 then 24->13, start = your 12, home 13-18): {fside(self.op_n)}  "
                    f"off={self.op_off} pips={op_pip}")
        return (f"YOU (path 24->1, home 1-6): {side(self.me_n, self.me_pinned, True)}  "
                f"off={self.me_off} pips={me_pip}\n"
                f"OPP (path 1->24, home 19-24, start=your 1): {side(self.op_n, self.op_pinned, False)}  "
                f"off={self.op_off} pips={op_pip}")


def move_notation(board_before: Board, move: Move, you: int) -> str:
    """App-style mover-relative notation: `13/7^ 8/4`, `3/off`."""
    b = board_before.clone()
    toks = []
    for h in move.halves:
        if V.PORTES:
            src_s = "bar" if h.src in (0, 25) else str(to_you(h.src, you))
            if h.dst <= 0 or h.dst >= 25:
                toks.append(f"{src_s}/off")
            else:
                hit = b.p[h.dst] * you == -1
                toks.append(f"{src_s}/{to_you(h.dst, you)}" + ("*" if hit else ""))
            b.apply_half(h.src, h.dst, you)
            continue
        src = to_you(h.src, you)
        if b.is_off_board(h.dst):
            dst_s = "off"
            mark = ""
        else:
            dst_s = str(to_you(h.dst, you))
            mark = "^" if (b.n[h.dst] == 1 and b.color[h.dst] == -you and not b.pinned[h.dst]) else ""
        toks.append(f"{src}/{dst_s}{mark}")
        b.apply_half(h.src, h.dst, you)
    return " ".join(toks)


def board_from_state(state: list) -> Board:
    if V.PORTES:     # ["portes", p, white_off, black_off]
        b = V.BoardClass()
        b.p = list(state[1])
        b.borne_off = {WHITE: state[2], BLACK: state[3]}
        return b
    b = V.BoardClass()
    b.n = list(state[0])
    b.color = list(state[1])
    b.pinned = [bool(x) for x in state[2]]
    b.borne_off = {WHITE: state[3], BLACK: state[4]}
    return b


def board_state(b: Board) -> list:
    if V.PORTES:
        return ["portes", list(b.p), b.borne_off[WHITE], b.borne_off[BLACK]]
    return [list(b.n), list(b.color), [int(x) for x in b.pinned], b.borne_off[WHITE], b.borne_off[BLACK]]
