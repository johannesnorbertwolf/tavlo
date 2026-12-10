"""Fevga board language vs the real rules (explain/variant.py, EXPLAIN_VARIANT=fevga).

The variant is chosen once per process, so the checks run in a subprocess."""
import os
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

SCRIPT = r'''
import random, numpy as np
from explain.core import Engine, Pos
from explain.boardlang import Ctx, run_scalar, bank_matrix
from explain.variant import fevga_snapshot, fevga_is_race
eng = Engine(); rng = random.Random(7)
rows, T = [], []
for g in range(6):
    b = eng.ruleset.initial_board(eng.config); c = -1
    for ply in range(300):
        ms = eng.legal_moves(b, c, rng.randint(1, 6), rng.randint(1, 6))
        if ms: b.apply(rng.choice(ms), c)
        if b.has_won(c): break
        p = Pos.from_board(b, c)
        rb = p.to_board(c)
        assert list(rb.n) == list(b.n) and list(rb.color[1:25]) == [b.color[i] if b.n[i] else rb.color[i] for i in range(1, 25)]
        sy, so = fevga_snapshot(b, c), fevga_snapshot(b, -c)
        blocked = sum(1 for a in range(1, 7) for d in range(1, 7) if not eng.legal_moves(b, -c, a, d))
        rows.append(p.to_row())
        T.append((sy["pips"], so["pips"], sy["start"], so["start"], sy["max_prime"], so["max_prime"],
                  sy["rear"], so["rear"], blocked, int(not fevga_is_race(b)), sy["locked"], so["locked"]))
        c = -c
ctx = Ctx(np.array(rows)); T = np.array(T)
P = lambda op, **k: run_scalar(dict(op=op, **k), ctx)
got = [P("pips", side="you"), P("pips", side="opp"), P("on_start", side="you"), P("on_start", side="opp"),
       P("max_prime", side="you"), P("max_prime", side="opp"), P("rear", side="you"), P("rear", side="opp"),
       P("blocked_rolls", side="opp"), P("contact"), P("locked", side="you"), P("locked", side="opp")]
bad = [k for k, v in enumerate(got) if not np.array_equal(v, T[:, k])]
names, M = bank_matrix(ctx)
assert np.isfinite(M).all()
print("BAD", bad, len(T))
'''


class FevgaBoardLanguageTest(unittest.TestCase):
    def test_primitives_match_rules(self):
        env = dict(os.environ, EXPLAIN_VARIANT="fevga", PYTHONPATH=ROOT)
        out = subprocess.run([sys.executable, "-c", SCRIPT], cwd=ROOT, env=env, capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr[-2000:])
        self.assertIn("BAD [] ", out.stdout)

    def test_coordinates(self):
        env = dict(os.environ, EXPLAIN_VARIANT="fevga", PYTHONPATH=ROOT)
        code = ("from explain import variant as V; from domain.fevga_board import START_SLOT\n"
                "for y in (1, -1):\n"
                "  assert V.to_you(START_SLOT[y], y) == 24 and V.to_you(START_SLOT[-y], y) == 12\n"
                "  assert [V.to_you(s, y) for s in V.path_slots(-y)] == V.opp_path_points()\n"
                "  assert all(V.from_you(V.to_you(i, y), y) == i for i in range(1, 25))\n"
                "print('ok')")
        out = subprocess.run([sys.executable, "-c", code], cwd=ROOT, env=env, capture_output=True, text=True)
        self.assertEqual(out.stdout.strip(), "ok", out.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
