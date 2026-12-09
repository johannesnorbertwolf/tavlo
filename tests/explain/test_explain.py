"""Tests for the explainer research package (explain/): positions, board language,
event grammar, attribution identities and the claim checker."""
import unittest

import numpy as np

from domain.board import Board
from domain.constants import WHITE, BLACK
from explain.core import Pos, to_you, from_you
from explain.boardlang import Ctx, evaluate, run_scalar, bank_matrix, ProgramError
from explain.narrate import check, allowed_numbers


def _opening_black():
    b = Board.initial()
    b.apply_half(24, 18, BLACK)
    b.apply_half(24, 20, BLACK)
    return b


class TestPos(unittest.TestCase):
    def test_coordinates_roundtrip(self):
        for you in (WHITE, BLACK):
            for i in range(1, 25):
                self.assertEqual(from_you(to_you(i, you), you), i)

    def test_board_roundtrip_and_mirror(self):
        b = _opening_black()
        b.apply_half(1, 5, WHITE)
        for you in (WHITE, BLACK):
            p = Pos.from_board(b, you)
            q = Pos.from_board(p.to_board(you), you)
            self.assertTrue(np.array_equal(p.to_row(), q.to_row()))
        # the same situation seen by the other colour gives the same side-relative row
        pb = Pos.from_board(b, BLACK)
        mirror = Board()
        for i in range(1, 25):
            if b.n[i]:
                mirror.set_point(25 - i, -b.color[i], b.n[i], b.pinned[i])
        pw = Pos.from_board(mirror, WHITE)
        self.assertTrue(np.array_equal(pb.to_row(), pw.to_row()))

    def test_pips(self):
        p = Pos.from_board(_opening_black(), BLACK)
        self.assertEqual(p.pips(), (13 * 24 + 20 + 18, 15 * 24))


class TestBoardLanguage(unittest.TestCase):
    def setUp(self):
        self.ctx = Ctx(np.stack([Pos.from_board(_opening_black(), BLACK).to_row()]))

    def run1(self, prog):
        return float(run_scalar(prog, self.ctx)[0])

    def test_primitives(self):
        self.assertEqual(self.run1({"op": "pips", "side": "you"}), 350)
        self.assertEqual(self.run1({"op": "on_start", "side": "you"}), 13)
        self.assertEqual(self.run1({"op": "on_start", "side": "opp"}), 15)
        self.assertEqual(self.run1({"op": "sum", "args": [{"op": "blot", "side": "you"}]}), 2)
        self.assertEqual(self.run1({"op": "rear", "side": "you"}), 1)
        self.assertEqual(self.run1({"op": "contact"}), 1)

    def test_shots_are_direct_reach_counts(self):
        shots = evaluate({"op": "shots", "side": "you"}, self.ctx)[0]
        # opponent stacked on your 1-point: your 2-point is reached by every roll containing a 1
        self.assertEqual(shots[1], 11)
        # 17 pips away (your 18-point): no single, combined or doubles route
        self.assertEqual(shots[17], 0)
        # 16 pips (your 17-point): only 4-4
        self.assertEqual(shots[16], 1)

    def test_rolls_hitting_is_a_union(self):
        b = Board.initial()
        b.apply_half(24, 22, BLACK)   # blot on your 22 (21 pips from opp)
        b.apply_half(24, 23, BLACK)   # blot on your 23
        ctx = Ctx(np.stack([Pos.from_board(b, BLACK).to_row()]))
        per_point = evaluate({"op": "mul", "args": [{"op": "blot", "side": "you"}, {"op": "shots", "side": "you"}]}, ctx)[0]
        union = run_scalar({"op": "rolls_hitting", "side": "you", "args": [{"op": "blot", "side": "you"}]}, ctx)[0]
        self.assertLessEqual(union, per_point.sum())

    def test_errors(self):
        with self.assertRaises(ProgramError):
            run_scalar({"op": "checkers", "side": "you"}, self.ctx)   # a FIELD, not a scalar
        with self.assertRaises(ProgramError):
            run_scalar({"op": "nope"}, self.ctx)

    def test_bank(self):
        names, M = bank_matrix(self.ctx)
        self.assertEqual(len(names), M.shape[1])
        self.assertGreater(len(names), 150)
        # bank names are accepted as programs (library reuse)
        self.assertEqual(self.run1({"op": "you.pips"}), 350)


class TestRound2Primitives(unittest.TestCase):
    """mobile / blocked_rolls / ahead / behind (#336)."""

    def setUp(self):
        self.ctx = Ctx(np.stack([Pos.from_board(_opening_black(), BLACK).to_row()]))

    def test_mobile_and_ahead_behind(self):
        mob = evaluate({"op": "mobile", "side": "you"}, self.ctx)[0]
        # your start stack on 24: every die is playable except 6 (opp holds nothing; 18 is your own blot)
        self.assertEqual(mob[23], 6)
        self.assertEqual(mob[0], 0)                       # no checker of yours on 1
        ahead = evaluate({"op": "ahead", "side": "you", "args": [{"op": "checkers", "side": "you"}]}, self.ctx)[0]
        behind = evaluate({"op": "behind", "side": "you", "args": [{"op": "checkers", "side": "you"}]}, self.ctx)[0]
        self.assertEqual(ahead[23], 2)                    # your 20 and 18 lie ahead of 24
        self.assertEqual(behind[17], 14)                  # 24 (13) and 20 (1) behind 18
        opp_ahead = evaluate({"op": "ahead", "side": "opp", "args": [{"op": "checkers", "side": "you"}]}, self.ctx)[0]
        self.assertEqual(opp_ahead[0], 15)                # everything of yours is ahead of opp's start

    def test_blocked_rolls_matches_move_generator(self):
        """blocked_rolls{side} = rolls with no legal move, checked against the real rules
        on positions from random play (both sides, bear-off included)."""
        import random
        from explain.core import Engine
        eng = Engine()
        rng = random.Random(5)
        checked = 0
        for game in range(6):
            b = Board.initial()
            color = WHITE
            for ply in range(220):
                d1, d2 = rng.randint(1, 6), rng.randint(1, 6)
                moves = eng.legal_moves(b, color, d1, d2)
                if ply % 7 == 0:
                    for side, c in (("you", color), ("opp", -color)):
                        ctx = Ctx(np.stack([Pos.from_board(b, color).to_row()]))
                        want = sum(1 for x in range(1, 7) for y in range(1, 7)
                                   if not any(m.halves for m in eng.legal_moves(b, c, x, y)))
                        self.assertEqual(float(run_scalar({"op": "blocked_rolls", "side": side}, ctx)[0]), want)
                        checked += 1
                moves = [m for m in moves if m.halves]
                if moves:
                    b.apply(rng.choice(moves), color)
                if b.has_won(WHITE) or b.has_won(BLACK):
                    break
                color = -color
        self.assertGreater(checked, 20)


class TestChecker(unittest.TestCase):
    PK = {"played": "13/7 8/4", "best": "13/9 8/2", "roll": "64", "gap": {"id": "G1", "pp": 6.1, "depth": 2, "static_pp": 5.5},
          "segments": [], "reasons": [{"id": "R1", "name": "Builders aimed at their start", "played": 2, "best": 3, "pp": 3.9}],
          "rolls": [{"id": "K1", "what": "rolls on which the opponent pins one of your checkers", "played_of_36": 11, "best_of_36": 3}],
          "events": [], "edit": None}

    def test_pass_and_fail(self):
        good = {"headline": "Keep the builders", "body": "x", "claims": [
            {"text": "After your move they pin you with 11 rolls instead of 3.", "refs": ["K1"]}]}
        self.assertTrue(check(good, self.PK, ["Builders aimed at their start"])["ok"])
        bad = {"headline": "", "body": "", "claims": [
            {"text": "They pin you with 12 rolls.", "refs": ["K1"]},
            {"text": "Builders aimed at their start matter.", "refs": ["G1"]},
            {"text": "Unit 12 fires.", "refs": ["X9"]}]}
        r = check(bad, self.PK, ["Builders aimed at their start"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["n_ok"], 0)

    def test_percentages_allowed(self):
        nums = allowed_numbers([{"played": 0.11, "best": 0.27}])
        self.assertIn(11.0, nums)
        self.assertIn(27.0, nums)
        self.assertIn(16.0, nums)   # the difference in percent


if __name__ == "__main__":
    unittest.main()
