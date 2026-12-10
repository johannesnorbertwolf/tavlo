"""Interchangeable language-model backends behind one switch (`get_backend(name)`).

- "deepseek": DeepSeek API (OpenAI-compatible), model deepseek-v4-pro, JSON mode.
  Key from ~/.config/tavli/deepseek_key (never printed or logged).
- "apple":    Apple's on-device foundation model via the `explain/apple_fm/fmcli`
  Swift CLI (FoundationModels; ~4k-token context, so callers pass compact prompts).
- "claude":   Claude through the user's subscription, NOT the API. Headless `claude -p`
  is not usable here (its OAuth login had expired), so this backend is file-based:
  `complete` writes the request to training_runs/explain_e0/exchange/claude/<id>.prompt.md
  and returns the response from <id>.response.json once Claude Code (a session or its
  subagents) has written it; until then it raises `Pending`. Drivers are resumable, so
  "run step -> let Claude answer the prompt files -> run step again" is the loop.

Every call returns (text, meta) with meta = {seconds, tokens_in, tokens_out, cost_usd}.
Token counts for "apple" and "claude" are estimates (chars / 4).
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import time
import urllib.request
from typing import Tuple

from explain.core import out_path, ROOT


class Pending(Exception):
    """The file-based backend is waiting for an answer."""


# DeepSeek list prices per 1M tokens (USD) for deepseek-v4-pro, PEAK rates from
# api-docs.deepseek.com/quick_start/pricing (2026-12-06); off-peak (weekends, most hours) is half.
# The API reports token counts, not prices; cost is computed from these constants (an upper bound).
DEEPSEEK_PRICE = {"in_miss": 1.32, "in_hit": 0.044, "out": 3.96}


def extract_json(text: str):
    """First JSON object in text (tolerates ```json fences and chatter)."""
    if text is None:
        raise ValueError("no text")
    t = text.strip()
    t = re.sub(r"^```(?:json)?\s*", "", t)
    t = re.sub(r"\s*```\s*$", "", t)
    try:
        return json.loads(t)
    except Exception:
        pass
    dec = json.JSONDecoder()
    start = t.find("{")
    while start >= 0:
        try:
            obj, _end = dec.raw_decode(t, start)
            return obj
        except Exception:
            start = t.find("{", start + 1)
    raise ValueError("no JSON object found")


class Backend:
    name = "base"
    compact = False

    def complete(self, system: str, user: str, key: str, max_tokens: int = 4000) -> Tuple[str, dict]:
        raise NotImplementedError


class DeepSeek(Backend):
    name = "deepseek"
    model = "deepseek-v4-pro"

    def __init__(self):
        with open(os.path.expanduser("~/.config/tavli/deepseek_key")) as f:
            self._key = f.read().strip()

    def complete(self, system, user, key, max_tokens=48000):
        body = {"model": self.model, "messages": [{"role": "system", "content": system},
                                                   {"role": "user", "content": user}],
                "response_format": {"type": "json_object"}, "max_tokens": max_tokens}
        req = urllib.request.Request("https://api.deepseek.com/chat/completions", data=json.dumps(body).encode(),
                                     headers={"Authorization": "Bearer " + self._key,
                                              "Content-Type": "application/json"})
        t0 = time.time()
        last = None
        for attempt in range(3):
            try:
                with urllib.request.urlopen(req, timeout=600) as r:
                    d = json.loads(r.read())
                break
            except Exception as e:  # noqa: BLE001
                last = e
                time.sleep(5 * (attempt + 1))
        else:
            raise RuntimeError(f"deepseek failed: {type(last).__name__}")
        u = d.get("usage", {})
        hit = u.get("prompt_cache_hit_tokens", 0)
        miss = u.get("prompt_cache_miss_tokens", u.get("prompt_tokens", 0) - hit)
        out = u.get("completion_tokens", 0)
        cost = (miss * DEEPSEEK_PRICE["in_miss"] + hit * DEEPSEEK_PRICE["in_hit"] + out * DEEPSEEK_PRICE["out"]) / 1e6
        return d["choices"][0]["message"]["content"], {"seconds": time.time() - t0, "tokens_in": u.get("prompt_tokens", 0),
                                                         "tokens_out": out, "cost_usd": cost}


class Apple(Backend):
    name = "apple"
    compact = True
    binary = os.path.join(ROOT, "explain", "apple_fm", "fmcli")

    def __init__(self):
        if not os.path.exists(self.binary):
            src = self.binary + ".swift"
            subprocess.run(["swiftc", "-O", "-parse-as-library", src, "-o", self.binary], check=True)

    def complete(self, system, user, key, max_tokens=1200):
        t0 = time.time()
        p = subprocess.run([self.binary], input=json.dumps({"system": system, "prompt": user, "max_tokens": max_tokens,
                                                              "temperature": 0.3}).encode(),
                           capture_output=True, timeout=600)
        d = json.loads(p.stdout or b"{}")
        if d.get("error"):
            raise RuntimeError("apple: " + d["error"][:300])
        return d.get("text", ""), {"seconds": time.time() - t0, "tokens_in": (len(system) + len(user)) // 4,
                                   "tokens_out": len(d.get("text") or "") // 4, "cost_usd": 0.0}


class ClaudeFiles(Backend):
    name = "claude"

    def __init__(self):
        self.dir = os.path.dirname(out_path("exchange", "claude", "x"))

    def complete(self, system, user, key, max_tokens=4000):
        pfile = os.path.join(self.dir, key + ".prompt.md")
        rfile = os.path.join(self.dir, key + ".response.json")
        if os.path.exists(rfile):
            with open(rfile) as f:
                text = f.read()
            meta = {"seconds": None, "tokens_in": (len(system) + len(user)) // 4, "tokens_out": len(text) // 4,
                    "cost_usd": 0.0}
            mfile = os.path.join(self.dir, key + ".meta.json")
            if os.path.exists(mfile):
                with open(mfile) as f:
                    meta.update(json.load(f))
            return text, meta
        if not os.path.exists(pfile):
            with open(pfile, "w") as f:
                f.write("# SYSTEM\n\n" + system + "\n\n# USER\n\n" + user +
                        f"\n\n# ANSWER FILE\n\nWrite ONLY the JSON answer to: {rfile}\n")
        raise Pending(key)


class ClaudeOpusFiles(ClaudeFiles):
    """Same file exchange, answered by Opus subagents (Fevga refinement round, #333 follow-up);
    its own keys (`r2claude_opus_…`) and naming state (`state_claude_opus_r2.json`)."""
    name = "claude_opus"


_BACKENDS = {"deepseek": DeepSeek, "apple": Apple, "claude": ClaudeFiles, "claude_opus": ClaudeOpusFiles}


def get_backend(name: str) -> Backend:
    return _BACKENDS[name]()
