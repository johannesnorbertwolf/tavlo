"""Standard Plakoto board language + events vs the real rules (EXPLAIN_VARIANT=plakoto_standard, #335).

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
from explain.play import end_of_ply, EVENT_NAMES
from explain import variant as V
assert V.STD and V.TWO_POINT and V.SUFFIX == "_plakoto_standard"
eng = Engine(); rng = random.Random(11)
rows, T, ends = [], [], set()
for g in range(8):
    b = eng.ruleset.initial_board(eng.config); c = -1
    for ply in range(400):
        ms = eng.legal_moves(b, c, rng.randint(1, 6), rng.randint(1, 6))
        if ms: b.apply(rng.choice(ms), c)
        over, kind = end_of_ply(b, c)
        assert over == b.is_over()
        if over:
            ends.add(kind); break
        p = Pos.from_board(b, c)
        rows.append(p.to_row())
        blk = lambda s: sum(1 for a in range(1, 7) for d in range(1, 7) if not eng.legal_moves(b, s, a, d))
        T.append((blk(c), blk(-c), int(b.mother_pinned(c)), int(b.mother_pinned(-c))))
        c = -c
ctx = Ctx(np.array(rows)); T = np.array(T)
P = lambda op, **k: run_scalar(dict(op=op, **k), ctx)
got = [P("blocked_rolls", side="you"), P("blocked_rolls", side="opp"),
       P("mother_pinned", side="you"), P("mother_pinned", side="opp")]
bad = [k for k, v in enumerate(got) if not np.array_equal(v, T[:, k])]
names, M = bank_matrix(ctx)
assert np.isfinite(M).all() and len(bank_programs()) == 197
assert len(EVENT_NAMES) == 160, len(EVENT_NAMES)
print("BAD", bad, len(T), sorted(ends))
'''


class StdPlakotoBoardLanguageTest(unittest.TestCase):
    def test_primitives_and_events_match_rules(self):
        env = dict(os.environ, EXPLAIN_VARIANT="plakoto_standard", PYTHONPATH=ROOT)
        out = subprocess.run([sys.executable, "-c", SCRIPT], cwd=ROOT, env=env, capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr[-2000:])
        self.assertIn("BAD [] ", out.stdout)


if __name__ == "__main__":
    unittest.main()
