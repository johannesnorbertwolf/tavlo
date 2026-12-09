"""Record per-answer time/token metadata for the file-based Claude backend: a batch of
answer files written by one Claude Code subagent gets its wall time and token count split evenly."""
import json
import os
import sys

from explain.core import out_path

if __name__ == "__main__":
    # usage: python -m explain.claude_meta <seconds> <subagent_tokens> key1 key2 ...
    secs, toks, keys = float(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
    d = os.path.dirname(out_path("exchange", "claude", "x"))
    for k in keys:
        with open(os.path.join(d, k + ".meta.json"), "w") as f:
            json.dump({"seconds": secs / len(keys), "subagent_tokens": toks // len(keys), "cost_usd": 0.0}, f)
