"""Portes board language + events vs the real rules (EXPLAIN_VARIANT=portes, #334).

The variant is chosen once per process, so the checks run in a subprocess."""
import os
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

SCRIPT = r'''
import random, numpy as np
from explain.core import Engine, Pos
from explain.boardlang import Ctx, run_scalar, bank_programs, bank_matrix
from explain.play import end_of_ply, snapshot, EVENT_NAMES
from explain import variant as V
assert V.PORTES and V.TWO_POINT and V.SUFFIX == "_portes"
eng = Engine(); rng = random.Random(5)
rows, T, ends, bars = [], [], set(), 0
for g in range(10):
    b = V.initial_board(eng); c = -1
    for ply in range(500):
        ms = eng.legal_moves(b, c, rng.randint(1, 6), rng.randint(1, 6))
        if ms: b.apply(rng.choice(ms), c)
        over, kind = end_of_ply(b, c)
        assert over == b.has_won(c)
        if over:
            ends.add(kind); break
        p = Pos.from_board(b, c)
        rb = p.to_board(c)
        assert rb.p == b.p and rb.borne_off == b.borne_off, (rb.p, b.p)
        assert Pos.from_row(p.to_row()).to_board(c).p == b.p
        bars += (b.bar(c) + b.bar(-c)) > 0
        blk = lambda s: sum(1 for a in range(1, 7) for d in range(1, 7) if not eng.legal_moves(b, s, a, d))
        sy, so = snapshot(b, c), snapshot(b, -c)
        T.append((blk(c), blk(-c), b.bar(c), b.bar(-c), sy["pips"], so["pips"]))
        rows.append(p.to_row())
        c = -c
ctx = Ctx(np.array(rows)); T = np.array(T)
P = lambda op, **k: run_scalar(dict(op=op, **k), ctx)
got = [P("blocked_rolls", side="you"), P("blocked_rolls", side="opp"), P("bar", side="you"),
       P("bar", side="opp"), P("pips", side="you"), P("pips", side="opp")]
bad = [k for k, v in enumerate(got) if not np.array_equal(v, T[:, k])]
names, M = bank_matrix(ctx)
assert np.isfinite(M).all()
assert len(EVENT_NAMES) == 148, len(EVENT_NAMES)
assert bars > 20, bars
print("BAD", bad, len(T), bars, sorted(ends), len(bank_programs()))
'''


class PortesBoardLanguageTest(unittest.TestCase):
    def test_primitives_and_events_match_rules(self):
        env = dict(os.environ, EXPLAIN_VARIANT="portes", PYTHONPATH=ROOT)
        out = subprocess.run([sys.executable, "-c", SCRIPT], cwd=ROOT, env=env, capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr[-2000:])
        self.assertIn("BAD [] ", out.stdout)


if __name__ == "__main__":
    unittest.main()
