"""E0 step 5: evidence files for the 20 most decision-relevant L2 units and the naming
loop (hypothesis = name + program, scored by the engine on held-out positions,
counterexamples fed back, at most 3 rounds), run per LLM backend.

    python -m explain.naming prepare            # evidence files (engine only)
    python -m explain.naming step --backend deepseek|apple|claude
    python -m explain.naming status

`step` is resumable; for the file-based Claude backend it writes prompt files and
picks up answers on the next call (see explain/llm.py).
"""
from __future__ import annotations

import argparse
import json
import os
import pickle
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import numpy as np

from explain.core import Engine, out_path, ROOT
from explain import variant as V
from explain.boardlang import grammar, Ctx, bank_matrix, to_text, size
from explain.llm import get_backend, Pending, extract_json
from explain import units as U

MAX_ROUNDS = 3
EVID_DIR = lambda: os.path.dirname(out_path("naming", "evidence", "x"))


FEVGA_RULES = ("Fevga (Greek long backgammon): 24 points, 15 checkers each, all start on one point; both sides "
               "move the same way round. Nothing is hit or pinned: ONE checker holds a point and the other side "
               "may not land there. Start lock: until a side's first checker has passed the opponent's start "
               "point, only that one checker may leave the start. A side may not hold all six points of its own "
               "start quarter, and may not build a six-point prime with no enemy checker in front of it. Bear off "
               "only with all checkers home (exact number, or a larger die from the rearmost checker). Bearing off "
               "all 15 wins; a double win if the opponent has borne off none.")


STD_RULES = ("Standard Plakoto (Greek backgammon): 24 points, 15 checkers each, all start on one point (the "
             "opponent's home ace). No hitting: landing on a lone enemy checker PINS it (it cannot move until you "
             "leave); two or more checkers block a point. You must use both dice if you can (all four on doubles), "
             "and the larger die if only one can be played. Bear off only with all checkers home (none pinned "
             "outside): the exact number, or a larger die from your highest point. The last checker on a side's "
             "start point is its 'mother': pinning it wins 2 points as soon as the pinner has no checkers left on "
             "its own start (until then play goes on); both mothers pinned is a draw. Bearing off all 15 wins 1 "
             "point, or 2 if the opponent has borne off none.")


PORTES_RULES = ("Portes (Greek backgammon, no doubling cube): 24 points, 15 checkers each, starting 2-5-3-5 as in "
                "backgammon. Landing on a lone enemy checker (a blot) HITS it: it goes to its owner's bar and must "
                "re-enter in the opponent's home board before that side moves anything else; two or more checkers "
                "block a point. A side on the bar against a closed home board (all six points held) cannot move. You "
                "must use both dice if you can (all four on doubles), and the larger die if only one can be played. "
                "Bear off only with all checkers home: the exact number, or a larger die from your highest point. "
                "Bearing off all 15 wins 1 point, or 2 (a double game) if the opponent has borne off none.")


GAME_WORDS = ({"game": "Portes", "game_long": "Portes (backgammon without the cube; 1- and 2-point games)",
               "concepts": "hitting, blots and shots, the bar and entering, making points and primes, closing out, "
                           "escaping back checkers, the race, bearing off, double games"}
              if V.PORTES else
              {"game": "Fevga", "game_long": "Fevga (Greek long backgammon)",
               "concepts": "blocking, primes, timing, the start lock, getting past the opponent's points, the race"}
              if V.FEVGA else
              {"game": "Plakoto", "game_long": "standard Plakoto (1- and 2-point games)",
               "concepts": "structure, timing, pins, primes, escape, the mother checker, 2-point wins"}
              if V.STD else
              {"game": "Plakoto", "game_long": "house-rules Plakoto",
               "concepts": "structure, timing, pins, primes, escape, the race to pin the start checker"})


def _rules_text(compact=False):
    if V.FEVGA:
        return FEVGA_RULES
    if V.STD:
        return STD_RULES
    if V.PORTES:
        return PORTES_RULES
    with open(os.path.join(ROOT, "rules.md")) as f:
        t = f.read()
    if compact:
        return ("House Plakoto: 24 points, 15 checkers each. All checkers start on one point. No hitting: "
                "landing on a lone enemy checker PINS it (it cannot move until you leave). Two or more "
                "checkers block a point. Bear off only with all checkers home, exact dice only. You win by "
                "bearing off all 15, or immediately by pinning the opponent's last checker on its start point.")
    return t


SYSTEM_TMPL = """You are a backgammon/{game} expert and an interpretability scientist. You name an
internal feature (a hidden unit) of a neural network that evaluates {game_long} positions.

{rules}

{grammar}

TASK: read the evidence about one unit and propose {n} hypotheses for what it detects.
Each hypothesis needs a PROGRAM in the board language above that should rank positions
like the unit's activation does (the engine scores it by rank correlation on unseen
positions and by whether it moves the same way as the unit between sibling moves).
Prefer expert-level, specific concepts ({concepts}) over generic ones, but fidelity decides.

Answer with JSON only:
{{"hypotheses": [{{"name": "short expert name (<= 6 words)", "summary": "one line",
  "description": "2-3 sentences", "program": <program JSON>, "polarity": "+" or "-",
  "why_it_matters": "phrased via what it predicts for the next turns"}}]}}
"""


def system_prompt(compact: bool) -> str:
    g = grammar()
    if compact:
        # drop the long examples to fit the on-device model's ~4k context
        g = g.split("Example:")[0].strip()
    return SYSTEM_TMPL.format(rules=_rules_text(compact), grammar=g, n=2 if compact else 3, **GAME_WORDS)


# --------------------------------------------------------------------------- prepare

def regime_descriptions(data, reg_ids, k=8):
    C = Ctx(data["rows"])
    feats = {
        "contact": U.run_scalar({"op": "contact"}, C),
        "you_on_start": U.run_scalar({"op": "on_start", "side": "you"}, C),
        "opp_on_start": U.run_scalar({"op": "on_start", "side": "opp"}, C),
        "you_off": U.run_scalar({"op": "borne_off", "side": "you"}, C),
        "opp_off": U.run_scalar({"op": "borne_off", "side": "opp"}, C),
        "you_pips": U.run_scalar({"op": "pips", "side": "you"}, C),
        "opp_pips": U.run_scalar({"op": "pips", "side": "opp"}, C),
        "pins_held_you": U.run_scalar({"op": "max_prime", "side": "you"} if V.FEVGA else {"op": "bar", "side": "you"}
                                      if V.PORTES else {"op": "sum", "side": "you", "args": [{"op": "pinning", "side": "you"}]}, C),
        "pins_held_opp": U.run_scalar({"op": "max_prime", "side": "opp"} if V.FEVGA else {"op": "bar", "side": "opp"}
                                      if V.PORTES else {"op": "sum", "side": "opp", "args": [{"op": "pinning", "side": "opp"}]}, C),
    }
    pin_word = "longest prime" if V.FEVGA else "on the bar" if V.PORTES else "pins held"
    out = {}
    for r in range(k + 1):
        m = reg_ids == r
        if not m.any():
            continue
        d = {n: float(v[m].mean()) for n, v in feats.items()}
        out[r] = (f"{m.mean():.0%} of positions; contact {d['contact']:.0%}; on start you {d['you_on_start']:.1f} / opp "
                  f"{d['opp_on_start']:.1f}; borne off you {d['you_off']:.1f} / opp {d['opp_off']:.1f}; pips you "
                  f"{d['you_pips']:.0f} / opp {d['opp_pips']:.0f}; {pin_word} you {d['pins_held_you']:.2f} / opp {d['pins_held_opp']:.2f}; "
                  f"mean value {float(data['value'][m].mean()):.2f}")
    return out


def prepare():
    from explain.dataset import load_all
    from explain.analyze import load_analysis
    eng = Engine()
    decisions, arrays = load_all()
    analysis = load_analysis()
    data = U.build_naming_data(eng, decisions, arrays)
    reg_ids, _ = U.regimes(data["l3"])
    reg_desc = regime_descriptions(data, reg_ids)
    rel = U.unit_relevance(analysis)
    top = [r for r in rel[: U.N_UNITS]]
    units = [r["unit"] for r in top]
    print("units:", units, "top-20 share of top-3 slots:",
          round(sum(r["top3_share"] for r in top) / max(sum(r["top3_share"] for r in rel), 1e-9), 3))
    fc = U.forecast_profiles(eng, decisions, arrays, units)
    disc = np.where(data["heldout"] == 0)[0]
    names, B = bank_matrix(Ctx(data["rows"][disc]))
    # value role: pp per unit of activation (mean gradient of YOUR value at L2) on firing positions
    import torch
    X_l2 = torch.from_numpy(data["l2"][disc][:5000]).requires_grad_(True)
    out = eng.value_from(2, X_l2).sum()
    (g,) = torch.autograd.grad(out, X_l2)
    g = g.numpy()
    evs = {}
    for r in top:
        u = r["unit"]
        firing = data["l2"][disc][:5000, u] > 0
        role = {"top3_share_of_mistakes": round(r["top3_share"], 3),
                "pp_of_your_win_chance_per_unit_activation": round(float(g[firing, u].mean() * 100), 2) if firing.any() else 0.0}
        ev = U.build_evidence(eng, data, decisions, arrays, analysis, u, reg_ids, reg_desc, names, B, role, fc)
        evs[u] = ev
        with open(os.path.join(EVID_DIR(), f"unit_{u:03d}.json"), "w") as f:
            json.dump(ev, f, indent=1)
        with open(os.path.join(EVID_DIR(), f"unit_{u:03d}.md"), "w") as f:
            f.write(U.evidence_text(ev))
        print("evidence", u, flush=True)
    meta = {"units": units, "relevance": rel[:40], "regimes": {int(k): v for k, v in reg_desc.items()},
            "n_positions": int(len(data["rows"])), "n_heldout": int((data["heldout"] == 1).sum())}
    with open(out_path("naming", "meta.json"), "w") as f:
        json.dump(meta, f, indent=1)


# --------------------------------------------------------------------------- loop

_SCORERS = {}
_LOCK = threading.Lock()


def scorer(unit, split=1):
    with _LOCK:
        if "data" not in _SCORERS:
            eng = None
            z = np.load(out_path("naming", "naming_data.npz"))
            _SCORERS["data"] = {k: z[k] for k in z}
            _SCORERS["reg"], _ = U.regimes(_SCORERS["data"]["l3"])
            _SCORERS["ctx"] = {}
        key = unit if split == 1 else (unit, split)
        if key not in _SCORERS:
            with open(os.path.join(EVID_DIR(), f"unit_{unit:03d}.json")) as f:
                ev = json.load(f)
            _SCORERS[key] = U.UnitScorer(_SCORERS["data"], unit, _SCORERS["reg"], ev["primary_regime"], _SCORERS["ctx"],
                                         split=split)
        return _SCORERS[key]


def feedback_text(rounds, sc, compact):
    L = ["PREVIOUS ATTEMPTS (scored by the engine on unseen positions; accept needs rank corr >= 0.7 "
         "(overall or in the unit's main regime) or AUROC >= 0.85, AND contrast sign agreement >= 0.80):"]
    best = None
    for r, rd in enumerate(rounds):
        for h in rd["hypotheses"]:
            s = h.get("score", {})
            if "error" in s:
                L.append(f"- round {r + 1} '{h.get('name')}': PROGRAM ERROR {s['error']}")
                continue
            L.append(f"- round {r + 1} '{h.get('name')}': rank corr overall {s['rho_all']:+.2f}, in main regime "
                     f"{s['rho_regime']:+.2f}, AUROC {s['auroc_all']:.2f}, contrast sign {s['contrast_sign']:.2f}; "
                     f"program {to_text(h.get('program'))[:400 if not compact else 200]}")
            if best is None or s["a2_score"] > best[0]:
                best = (s["a2_score"], h)
        if rd.get("parse_error"):
            L.append(f"- round {r + 1}: your answer was not valid JSON ({rd['parse_error']}).")
    if best is not None:
        vals = scorer_values(sc, best[1])
        if vals is not None:
            L.append(f"COUNTEREXAMPLES for your best so far ('{best[1].get('name')}'):")
            for c in sc.counterexamples(vals, k=2 if compact else 3):
                L.append(f"- {c['kind']}: activation {c['activation']:.2f}, program {c['program']:.2f}\n{c['position']}")
    L.append("Propose improved hypotheses (you may refine the best one, add conditions, or try a new idea).")
    return "\n".join(L)


def scorer_values(sc, h):
    r = sc.score(h.get("program"), h.get("polarity", "+"))
    return r.get("_values")


def preferred_backends():
    """`naming/prefer.json` = {unit: backend}: use that backend's accepted hypothesis for the unit
    even if another one has a higher rho (a documented editorial choice, e.g. a much simpler
    program with nearly the same fidelity). Absent file = pure best-rho selection."""
    p = out_path("naming", "prefer.json")
    if not os.path.exists(p):
        return {}
    with open(p) as f:
        return {int(u): b for u, b in json.load(f).items() if not u.startswith("_")}


def state_path(backend):
    return out_path("naming", f"state_{backend}.json")


def load_state(backend):
    p = state_path(backend)
    if os.path.exists(p):
        with open(p) as f:
            return json.load(f)
    return {}


def save_state(backend, st):
    with open(state_path(backend), "w") as f:
        json.dump(st, f, indent=1)


def run_unit(be, unit, st):
    key = str(unit)
    us = st.setdefault(key, {"rounds": [], "done": False, "calls": []})
    sc = scorer(unit)
    with open(os.path.join(EVID_DIR(), f"unit_{unit:03d}.json")) as f:
        ev = json.load(f)
    while not us["done"] and len(us["rounds"]) < MAX_ROUNDS:
        r = len(us["rounds"])
        user = U.evidence_text(ev, compact=be.compact)
        if r:
            user += "\n\n" + feedback_text(us["rounds"], sc, be.compact)
        try:
            text, meta = be.complete(system_prompt(be.compact), user, key=f"name_u{unit:03d}_r{r}", **({} if be.name != "deepseek" else {"max_tokens": 48000}))
        except Pending:
            return "pending"
        except Exception as e:  # noqa: BLE001
            meta = {"seconds": 0, "tokens_in": 0, "tokens_out": 0, "cost_usd": 0.0}
            text = None
            err = f"{type(e).__name__}: {str(e)[:200]}"
        us["calls"].append(meta)
        rd = {"hypotheses": [], "raw": (text or "")[:3000]}
        try:
            obj = extract_json(text)
            hyps = obj.get("hypotheses", obj.get("hypothesis", [])) if isinstance(obj, dict) else obj
            if isinstance(hyps, dict):
                hyps = [hyps]
            if not hyps and isinstance(obj, dict) and "program" in obj:
                hyps = [obj]
            hyps = [h for h in hyps if isinstance(h, dict)]
            if not hyps:
                raise ValueError("no hypotheses in the answer")
            for h in hyps[:3]:
                s = sc.score(h.get("program"), h.get("polarity", "+"))
                s.pop("_values", None)
                if "program" in h and "error" not in s:
                    s["program_size"] = size(h["program"])
                h["score"] = s
                rd["hypotheses"].append(h)
        except Exception as e:  # noqa: BLE001
            rd["parse_error"] = (err if text is None else f"{type(e).__name__}: {str(e)[:120]}")
        us["rounds"].append(rd)
        if any(h.get("score", {}).get("accepted") for h in rd["hypotheses"]):
            us["done"] = True
    us["done"] = True
    best = None
    for rd in us["rounds"]:
        for h in rd["hypotheses"]:
            s = h.get("score", {})
            if "error" in s:
                continue
            k = (s.get("accepted", False), s.get("a2_score", -1))
            if best is None or k > best[0]:
                best = (k, h)
    us["best"] = best[1] if best else None
    return "done"


def step(backend: str, workers: int = 1):
    be = get_backend(backend)
    with open(out_path("naming", "meta.json")) as f:
        units = json.load(f)["units"]
    st = load_state(backend)
    lock = threading.Lock()

    def one(u):
        res = run_unit(be, u, st)
        with lock:
            save_state(backend, st)
        print(f"[{backend}] unit {u}: {res}", flush=True)
        return res

    scorer(units[0])  # load data once before threads
    if workers > 1:
        with ThreadPoolExecutor(workers) as ex:
            res = list(ex.map(one, units))
    else:
        res = [one(u) for u in units]
    save_state(backend, st)
    return res


def status():
    for b in ("claude", "deepseek", "apple"):
        st = load_state(b)
        if not st:
            continue
        acc = sum(1 for v in st.values() if v.get("best") and v["best"]["score"].get("accepted"))
        a2 = sum(1 for v in st.values() if v.get("best") and v["best"]["score"].get("a2_score", 0) >= 0.7)
        print(f"{b}: units {len(st)} done {sum(v['done'] for v in st.values())} accepted {acc} a2(>=0.7) {a2}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["prepare", "step", "status"])
    ap.add_argument("--backend", default="deepseek")
    ap.add_argument("--workers", type=int, default=1)
    a = ap.parse_args()
    if a.cmd == "prepare":
        prepare()
    elif a.cmd == "step":
        step(a.backend, a.workers)
    else:
        status()
