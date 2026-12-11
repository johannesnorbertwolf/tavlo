"""E0 step 6: explanation packets, narration through the claim checker, templates, the
trivial explainer and the specificity judge (A5).

    python -m explain.narrate packets          # build 30 packets (needs naming + rollouts)
    python -m explain.narrate narrate --backend deepseek|apple|claude
    python -m explain.narrate judge            # A5 specificity (judge: DeepSeek)

Packet facts carry IDs; a narration is JSON {headline, body, claims:[{text, refs}]} and
every claim is checked deterministically (`check`).
"""
from __future__ import annotations

import argparse
import json
import os
import random
import re
from typing import Dict, List

import numpy as np

from explain import variant as V
from explain.core import Engine, Pos, out_path
from explain.boardlang import Ctx, run_scalar
from explain.llm import get_backend, Pending, extract_json

N_PACKETS = 30


# --------------------------------------------------------------------------- vocabulary

def state_names():
    """Backends with a naming state in this run: `naming/state_<name>.json` (E0: claude,
    deepseek, apple; round 2 adds claude_r2 and the re-scored E0 states e0_claude, e0_deepseek)."""
    base = os.path.dirname(out_path("naming", "x"))
    if not os.path.isdir(base):
        return []
    return sorted(f[len("state_"):-len(".json")] for f in os.listdir(base) if f.startswith("state_") and f.endswith(".json"))


def vocabulary() -> Dict[int, dict]:
    """Per unit: the best ACCEPTED hypothesis over all backends (by fidelity)."""
    from explain.naming import load_state, preferred_backends
    voc, pref = {}, preferred_backends()
    for b in state_names():
        st = load_state(b)
        for u, v in st.items():
            h = v.get("best")
            if not h or not h.get("score", {}).get("accepted"):
                continue
            if pref.get(int(u)) == b:
                voc[int(u)] = dict(h, backend=b, preferred=True)
            elif not voc.get(int(u), {}).get("preferred") and (
                    int(u) not in voc or h["score"]["a2_score"] > voc[int(u)]["score"]["a2_score"]):
                voc[int(u)] = dict(h, backend=b)
    return voc


EVENT_TEXT = {  # (you, opponent)
    "passes": ("you cannot move (a pass)", "the opponent cannot move (a pass)"),
    "forced_to_break_a_point": ("you are forced to break a point", "the opponent is forced to break a point"),
    "forced_to_leave_a_blot": ("you are forced to leave a new blot", "the opponent is forced to leave a new blot"),
    "pins_a_checker": ("you pin a checker", "the opponent pins a checker"),
    "holds_2plus_pins": ("you hold two or more pins at once", "the opponent holds two or more pins at once"),
    "gets_a_checker_pinned": ("you get a checker pinned", "the opponent gets a checker pinned"),
    "frees_a_pinned_checker": ("you free a pinned checker", "the opponent frees a pinned checker"),
    "has_all_start_checkers_moved": ("you get all checkers off your start point", "the opponent gets all checkers off its start point"),
    "down_to_last_start_checker": ("you are down to your last checker on the start point", "the opponent is down to its last checker on the start point"),
    "builds_4prime": ("you build a 4-point prime", "the opponent builds a 4-point prime"),
    "builds_5prime": ("you build a 5-point prime", "the opponent builds a 5-point prime"),
    "has_3plus_blots": ("you have three or more blots", "the opponent has three or more blots"),
    "makes_a_home_point": ("you make a new home-board point", "the opponent makes a new home-board point"),
    "bears_off_first_checker": ("you bear off a first checker", "the opponent bears off a first checker"),
    "wins_by_startpin": ("you win by pinning the start checker", "the opponent wins by pinning your start checker"),
    "wins": ("you win the game", "the opponent wins the game"),
    "holds_a_pin_at_horizon": ("you are still holding a pin", "the opponent is still holding a pin"),
    # Fevga
    "builds_6prime": ("you build a 6-point prime", "the opponent builds a 6-point prime"),
    "is_stuck_behind_a_prime": ("two or more of your checkers are stuck behind a prime",
                                "two or more of the opponent's checkers are stuck behind a prime"),
    "escapes_a_prime": ("your last checker behind a prime gets past it", "the opponent's last checker behind a prime gets past it"),
    "unlocks_the_start": ("your first checker passes the opponent's start, so more can leave yours",
                          "the opponent's first checker passes your start, so more can leave its start"),
    "has_5plus_points": ("you hold five or more points", "the opponent holds five or more points"),
    "wins_double": ("you win a double game", "the opponent wins a double game"),
    # Portes
    "hits_a_checker": ("you hit a checker", "the opponent hits a checker"),
    "hits_2plus_in_one_turn": ("you hit two checkers in one turn", "the opponent hits two checkers in one turn"),
    "gets_hit": ("you get a checker hit", "the opponent gets a checker hit"),
    "dances_on_the_bar": ("you cannot enter from the bar", "the opponent cannot enter from the bar"),
    "closes_out": ("you close out a checker on the bar (all six home points held)",
                   "the opponent closes out your checker on the bar (all six home points held)"),
    "escapes_back_checkers": ("your last back checker escapes the opponent's home",
                              "the opponent's last back checker escapes your home"),
    "is_on_the_bar_at_horizon": ("you still have a checker on the bar", "the opponent still has a checker on the bar"),
    "holds_a_4prime_at_horizon": ("you still hold a 4-point prime", "the opponent still holds a 4-point prime"),
}


def event_phrase(key: str) -> str:
    name, h = key.split("@")
    if name == "race_reached":
        base = "the game becomes a pure race"
    else:
        side, rest = name.split("_", 1)
        base = EVENT_TEXT[rest][0 if side == "you" else 1]
    return f"{base} within the next {h} plies"


# --------------------------------------------------------------------------- packets

def build_packets():
    from explain.dataset import load_all
    from explain.analyze import load_analysis
    from explain.consequence import load_rollouts
    from explain.attribution import after, recover_with_units
    eng = Engine()
    decisions, _ = load_all()
    analysis = {a["gidx"]: a for a in load_analysis()}
    roll = load_rollouts()
    voc = vocabulary()
    e0 = out_path("narration", "packets_e0.json")
    if os.path.exists(e0):      # round 2: the same 30 decisions as E0, for a like-for-like comparison
        with open(e0) as f:
            gids = [p["gidx"] for p in json.load(f)][:N_PACKETS]
    else:
        gids = sorted(roll.keys())
        rng = random.Random(5)
        rng.shuffle(gids)
        gids = gids[:N_PACKETS]
    packets = []
    for gi in gids:
        a, d = analysis[gi], decisions[gi]
        you = d["mover"]
        bA, bB = after(d, a["played_idx"]), after(d, a["best_idx"])
        pA, pB = Pos.from_board(bA, you), Pos.from_board(bB, you)
        ctx = Ctx(np.stack([pA.to_row(), pB.to_row()]))
        facts = []
        pk = {"id": f"D{len(packets) + 1:02d}", "gidx": gi, "lang": "en", "roll": f"{max(d['roll'])}{min(d['roll'])}",
              "played": a["played"], "best": a["best"],
              "position_before": Pos.from_row(np.array(d["pos_before"], np.int8)).render(),
              "gap": {"id": "G1", "pp": round(a["gap2"] * 100, 1), "depth": 2, "static_pp": round(a["gap_static"] * 100, 1)}}
        # move segments
        segs = []
        for k, s in enumerate(sorted(a["segments"].get("segments", []), key=lambda s: -abs(s["pp"]))[:3]):
            segs.append({"id": f"S{k + 1}", "move": s["who"], "part": s["path"], "pp": round(s["pp"], 1)})
        pk["segments"] = segs
        # reasons: top attributed units; named ones become reasons, the rest "other factors"
        attr = a["attr"]
        order = np.argsort(-np.abs(attr))
        reasons, other = [], 0.0
        for u in order[:6]:
            u = int(u)
            pp = float(attr[u] * 100)
            if u in voc and len(reasons) < 3 and abs(pp) >= 0.3:
                h = voc[u]
                vals = run_scalar(h["program"], ctx)
                if abs(float(vals[0]) - float(vals[1])) < 1e-6:
                    other += pp      # the concept does not tell the two positions apart: not narratable
                    continue
                reasons.append({"id": f"R{len(reasons) + 1}", "concept": f"C{u}", "name": h["name"],
                                "summary": h.get("summary", ""), "played": round(float(vals[0]), 2),
                                "best": round(float(vals[1]), 2), "pp": round(pp, 1),
                                "favours": "best" if pp > 0 else "played"})
            elif u not in voc:
                other += pp
        pk["reasons"] = reasons
        pk["unnamed_factors_pp"] = round(other, 1)
        top3 = [int(u) for u in order[:3]]
        suf, nec = recover_with_units(eng, a["hA"], a["hB"], top3)
        named = [int(r["concept"][1:]) for r in reasons]
        nsuf, nnec = recover_with_units(eng, a["hA"], a["hB"], named) if named else (0.0, 0.0)
        pk["faithfulness"] = {"top3_units_sufficiency": suf, "top3_units_necessity": nec,
                              "named_sufficiency": nsuf, "named_necessity": nnec,
                              "named_share_of_attr": float(sum(attr[u] for u in named) / max(a["gap_static"], 1e-9)) if named else 0.0}
        # opponent-roll channel
        rolls = []
        g = a["rolls"]["groups"]
        txt = {"pins_your_checker_on": "rolls on which the opponent pins one of your checkers",
               "hits_your_checker_on": "rolls on which the opponent hits one of your checkers",
               "opp_blocks_you": "rolls on which the opponent traps more of your checkers behind a block of 4+ points",
               "opp_passes": "rolls on which the opponent cannot move",
               "opp_makes_point": "rolls on which the opponent makes a new point",
               "opp_wins": "rolls on which the opponent wins at once"}
        for key, v in g.items():
            if v["played"] != v["best"]:
                rolls.append({"id": f"K{len(rolls) + 1}", "what": txt[key], "played_of_36": v["played"], "best_of_36": v["best"]})
        for p, v in sorted(a["rolls"].get("pins_by_point", {}).items(), key=lambda t: -abs(t[1]["played"] - t[1]["best"]))[:2]:
            if v["played"] != v["best"]:
                rolls.append({"id": f"K{len(rolls) + 1}", "what": f"rolls on which the opponent {'hits' if V.PORTES else 'pins'} your checker on your {p}-point",
                              "played_of_36": v["played"], "best_of_36": v["best"]})
        pk["rolls"] = rolls
        # consequences
        ev = [s for s in roll[gi]["shifts"] if s["sig"] and abs(s["shift"]) >= 0.05]
        ev.sort(key=lambda s: -abs(s["shift"]))
        seen, evs = set(), []
        for s in ev:
            base = s["event"].split("@")[0]
            if base in seen:
                continue
            seen.add(base)
            evs.append({"id": f"E{len(evs) + 1}", "what": event_phrase(s["event"]), "played": round(s["played"], 2),
                        "best": round(s["best"], 2), "ci95_shift": [round(x, 2) for x in s["ci95"]]})
            if len(evs) >= 3:
                break
        pk["events"] = evs
        e = a["edits"]["best"]
        pk["edit"] = ({"id": "X1", "text": f"your checker on {e['to']} instead of {e['from']}", "recovers": round(e["recovers"], 2)}
                      if e else None)
        packets.append(pk)
    with open(out_path("narration", "packets.json"), "w") as f:
        json.dump(packets, f, indent=1)
    print(f"{len(packets)} packets; with >=1 named reason: {sum(1 for p in packets if p['reasons'])}")


def packet_facts(pk) -> Dict[str, dict]:
    F = {"G1": pk["gap"]}
    for k in ("segments", "reasons", "rolls", "events"):
        for f in pk[k]:
            F[f["id"]] = f
    if pk.get("edit"):
        F["X1"] = pk["edit"]
    return F


def packet_for_llm(pk) -> dict:
    p = {k: pk[k] for k in ("id", "roll", "played", "best", "gap", "segments", "reasons", "rolls", "events", "edit")}
    p["notes"] = ("pp = percentage points of YOUR win chance. played/best = values after your move / after the best move. "
                  "Segments: 'played' parts are pieces of your move (pp = what undoing that piece would gain); 'best' parts "
                  "are pieces of the best move (pp = what adding it would gain). Reasons: concepts the network uses; "
                  "pp > 0 favours the best move. Rolls: out of 36 opponent rolls. Events: probability within the horizon "
                  "in short simulations (played vs best).")
    return p


# --------------------------------------------------------------------------- checker

NUM = re.compile(r"(?<![A-Za-z])\d+(?:\.\d+)?")
COMPARATIVES = re.compile(r"\b(more|fewer|less|higher|lower|greater|smaller|increase[sd]?|decrease[sd]?|reduce[sd]?|raise[sd]?|cut[s]?|better|worse)\b", re.I)
EN_STOP = {"the", "you", "your", "is", "a", "of", "to", "and", "on", "in", "move", "best"}


def allowed_numbers(facts: List[dict]) -> set:
    out = set()

    def add(v):
        if isinstance(v, bool):
            return
        if isinstance(v, (int, float)):
            for x in (v, abs(v)):
                out.add(round(float(x), 1))
                out.add(float(round(x)))
                if 0 <= abs(x) <= 1:
                    out.add(round(abs(x) * 100, 1))
                    out.add(float(round(abs(x) * 100)))
        elif isinstance(v, str):
            for m in NUM.findall(v):
                out.add(round(float(m), 1))
        elif isinstance(v, dict):
            for vv in v.values():
                add(vv)
        elif isinstance(v, list):
            for vv in v:
                add(vv)
    for f in facts:
        add(f)
        # differences between played and best are fair game too
        for a, b in (("played", "best"), ("played_of_36", "best_of_36")):
            if isinstance(f.get(a), (int, float)) and isinstance(f.get(b), (int, float)):
                add(round(f[b] - f[a], 2))
    out |= {0.0, 1.0, 2.0, 3.0, 36.0}
    return out


def _nums(text):
    return [round(float(m), 1) for m in NUM.findall(text)]


def check(narr: dict, pk: dict, glossary: List[str]) -> dict:
    facts = packet_facts(pk)
    all_allowed = allowed_numbers(list(facts.values()) + [{"played": pk["played"], "best": pk["best"], "roll": pk["roll"]}])
    errors, claim_results = [], []
    if not isinstance(narr, dict) or "claims" not in narr:
        return {"ok": False, "errors": ["no claims"], "claims": []}
    for c in narr.get("claims", []):
        errs = []
        text = str(c.get("text", ""))
        refs = c.get("refs") or []
        if not refs:
            errs.append("no refs")
        missing = [r for r in refs if r not in facts]
        if missing:
            errs.append(f"unknown refs {missing}")
        ref_facts = [facts[r] for r in refs if r in facts] + [{"played": pk["played"], "best": pk["best"], "roll": pk["roll"]}]
        allowed = allowed_numbers(ref_facts)
        bad = [n for n in _nums(text) if n not in allowed]
        if bad:
            errs.append(f"numbers not in referenced facts: {bad}")
        if COMPARATIVES.search(text):
            diff = any(isinstance(f.get("played"), (int, float)) and f.get("played") != f.get("best") for f in ref_facts[:-1]) or \
                any(f.get("played_of_36") != f.get("best_of_36") for f in ref_facts[:-1] if "played_of_36" in f) or \
                any("pp" in f and f.get("pp") for f in ref_facts[:-1])
            if not diff:
                errs.append("comparative without a differing fact")
        for name in glossary:
            if name.lower() in text.lower() and not any(f.get("name", "").lower() == name.lower() for f in ref_facts):
                errs.append(f"concept '{name}' not in referenced facts")
        if re.search(r"\b(unit|neuron|L2|activation)\b", text, re.I):
            errs.append("internal jargon")
        words = set(re.findall(r"[a-z]+", text.lower()))
        if len(words) > 4 and not (words & EN_STOP):
            errs.append("not English")
        claim_results.append({"text": text, "refs": refs, "ok": not errs, "errors": errs})
    for part in ("headline", "body"):
        bad = [n for n in _nums(str(narr.get(part, ""))) if n not in all_allowed]
        if bad:
            errors.append(f"{part}: numbers not in packet {bad}")
    n_ok = sum(c["ok"] for c in claim_results)
    return {"ok": not errors and n_ok == len(claim_results) and len(claim_results) > 0, "errors": errors,
            "claims": claim_results, "n_claims": len(claim_results), "n_ok": n_ok,
            "words": len(str(narr.get("body", "")).split())}


# --------------------------------------------------------------------------- narrators

NARR_GAME = ("Portes (backgammon without the doubling cube: landing on a lone enemy checker, a blot, hits it to the "
             "bar, and it must re-enter in the opponent's home before anything else moves; bearing off all 15 wins "
             "1 point, 2 (a double game) if the opponent has borne off none; values are in points of equity)" if V.PORTES else
             "Fevga (Greek long backgammon: both sides run the same way round; one checker holds a point "
             "and nothing is hit or pinned; blocking with primes and timing decide; bearing off all 15 wins, "
             "a double game if the opponent has borne off none)" if V.FEVGA else
             "standard Plakoto (a Greek backgammon variant: no hitting; landing on a lone enemy checker pins it; "
             "pinning the opponent's last checker on its start, the mother, wins 2 points once your own start is "
             "empty, both mothers pinned is a draw; bearing off all 15 wins 1 point, 2 if the opponent has none off; "
             "values are in points of equity)" if V.STD else
             "house-rules Plakoto (a Greek backgammon variant: no hitting; landing on a lone enemy checker pins it; "
             "a player wins at once by pinning the opponent's last checker on its start point, or by bearing off all 15)")
NARR_SYSTEM = """You explain one decision in """ + NARR_GAME + """ to a strong player, from a packet of
computed facts. Rules:
- Use ONLY facts from the packet; cite their IDs in every claim. Introduce no new numbers or points.
- "you" is the player who made the move. Write in English, at most 80 words in the body.
- Lead with the main reason; mention the main counter-argument only if a reason favours the played move.
- Never mention units, neurons or the network's internals; concepts are named ideas.
Answer with JSON only: {"headline": "...", "body": "...", "claims": [{"text": "one sentence from the body", "refs": ["R1", "E2"]}]}
Every sentence of the body must appear as a claim."""


def template_narration(pk) -> dict:
    claims = []
    g = pk["gap"]
    claims.append({"text": f"The best move {pk['best']} wins {g['pp']} percentage points more than {pk['played']}.", "refs": ["G1"]})
    if pk["segments"]:
        s = pk["segments"][0]
        if s["move"] == "played":
            claims.append({"text": f"The costly part of your move is {s['part']} ({s['pp']} points).", "refs": [s["id"]]})
        else:
            claims.append({"text": f"The key part of the best move is {s['part']} ({s['pp']} points).", "refs": [s["id"]]})
    for r in pk["reasons"][:2]:
        claims.append({"text": f"{r['name']}: {r['played']} after your move vs {r['best']} after the best move ({r['pp']} points).",
                       "refs": [r["id"]]})
    if pk["rolls"]:
        k = pk["rolls"][0]
        claims.append({"text": f"There are {k['played_of_36']} {k['what']} after your move, {k['best_of_36']} after the best move.", "refs": [k["id"]]})
    if pk["events"]:
        e = pk["events"][0]
        claims.append({"text": f"In simulations, {e['what']}: {round(e['played'] * 100)}% after your move vs {round(e['best'] * 100)}% after the best move.",
                       "refs": [e["id"]]})
    body = " ".join(c["text"] for c in claims)
    return {"headline": f"{pk['best']} is better by {g['pp']} points", "body": body, "claims": claims}


def trivial_explanation(pk, a, coef) -> str:
    """Trivial explainer: smart-feature differences weighted by a linear model."""
    if V.FEVGA:   # fevga_v1 smart block, from the side on roll (= the opponent)
        names = ["their pips", "your pips", "their pips minus yours", "their checkers on their start",
                 "your checkers on your start", "their start unlocked", "your start unlocked", "their held points",
                 "your held points", "their longest prime", "your longest prime",
                 "their prime in front of your last checker", "your prime in front of their last checker",
                 "your points within 6 in front of their last checker", "your points within 12 in front of their last checker",
                 "their points within 6 in front of your last checker", "their points within 12 in front of your last checker",
                 "their checkers home", "your checkers home", "pure race"]
        scale = np.array([360, 360, 720, 15, 15, 1, 1, 15, 15, 6, 6, 6, 6, 6, 12, 6, 12, 15, 15, 1], np.float32)
        dA, dB = a["smartA"], a["smartB"]
        contrib = coef * (dB - dA)
        parts = [f"{names[k]} changes by {round(float((dB[k] - dA[k]) * scale[k]), 1)} "
                 f"({round(float(contrib[k]) * 100, 1)} points)" for k in np.argsort(-np.abs(contrib))[:3]]
        return f"The best move {pk['best']} is better than {pk['played']} by {pk['gap']['pp']} points. Main differences: " + "; ".join(parts) + "."
    if V.PORTES:   # portes_v1 smart block, from the side on roll (= the opponent): own/opp pairs
        names = ["their pips", "your pips", "your pips minus theirs", "their blots", "your blots",
                 "their made points", "your made points", "their longest prime", "your longest prime",
                 "their home-board points", "your home-board points", "their back checkers", "your back checkers",
                 "their checkers on the bar", "your checkers on the bar", "no contact left",
                 "their directly exposed blots", "your directly exposed blots"]
        scale = np.array([375, 375, 750, 15, 15, 7, 7, 7, 7, 6, 6, 15, 15, 15, 15, 1, 15, 15], np.float32)
        dA, dB = a["smartA"], a["smartB"]
        contrib = coef * (dB - dA)
        parts = [f"{names[k]} changes by {round(float((dB[k] - dA[k]) * scale[k]), 1)} "
                 f"({round(float(contrib[k]) * 100, 1)} points)" for k in np.argsort(-np.abs(contrib))[:3]]
        return f"The best move {pk['best']} is better than {pk['played']} by {pk['gap']['pp']} points. Main differences: " + "; ".join(parts) + "."
    names = ["your pips", "their pips", "your blots", "their blots", "your held points", "their held points",
             "your checkers pinned", "their checkers pinned", "your checkers in your home", "their checkers in their home",
             "your checkers in their home", "their checkers in your home", "your borne off", "their borne off",
             "your longest prime", "their longest prime", "their pips minus yours", "their borne-off minus yours"]
    # perspective: the encoding is from the opponent's side (on roll); our/their swap
    swap = [1, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14, 16, 17]
    scale = np.array([360, 360] + [15] * 12 + [6, 6, 360, 15], np.float32)   # undo the encoder's normalisation
    if V.STD:   # plakoto_std_v1 adds 8 mother/bear-off features (our = the side on roll)
        names += ["your mother on your start", "their mother on their start", "your mother pinned",
                  "their mother pinned", "your checkers on your start", "their checkers on their start",
                  "you have borne off", "they have borne off"]
        swap += [19, 18, 21, 20, 23, 22, 25, 24]
        scale = np.concatenate([scale, np.array([1, 1, 1, 1, 15, 15, 1, 1], np.float32)])
    dA, dB = a["smartA"], a["smartB"]
    contrib = coef * (dB - dA)
    order = np.argsort(-np.abs(contrib))[:3]
    parts = []
    for k in order:
        nm = names[swap[k]]
        parts.append(f"{nm} changes by {round(float((dB[k] - dA[k]) * scale[k]), 1)} "
                     f"({round(float(contrib[k]) * 100, 1)} points)")
    return f"The best move {pk['best']} is better than {pk['played']} by {pk['gap']['pp']} points. Main differences: " + "; ".join(parts) + "."


def narrate(backend: str, workers: int = 1, tag: str = ""):
    import threading
    from concurrent.futures import ThreadPoolExecutor
    be = get_backend(backend)
    with open(out_path("narration", "packets.json")) as f:
        packets = json.load(f)
    glossary = sorted({r["name"] for p in packets for r in p["reasons"]})
    path = out_path("narration", f"narr_{tag or backend}.json")
    res = json.load(open(path)) if os.path.exists(path) else {}
    lock = threading.Lock()
    pending = []

    def one(pk):
        if pk["id"] in res and res[pk["id"]].get("final") is not None:
            return
        with lock:
            r = res.setdefault(pk["id"], {"attempts": []})
        while len(r["attempts"]) < 2:
            user = "PACKET:\n" + json.dumps(packet_for_llm(pk), indent=None)
            if r["attempts"]:
                user += "\n\nYOUR PREVIOUS ANSWER FAILED THE FACT CHECKER:\n" + json.dumps(r["attempts"][-1]["check"]) + \
                        "\nRewrite it so every claim passes."
            try:
                text, meta = be.complete(NARR_SYSTEM, user, key=f"narr_{pk['id']}_a{len(r['attempts'])}",
                                         max_tokens=1500 if backend != "deepseek" else 32000)
            except Pending:
                pending.append(pk["id"])
                break
            except Exception as e:  # noqa: BLE001
                text, meta = None, {"error": str(e)[:200], "seconds": 0, "cost_usd": 0.0}
            try:
                narr = extract_json(text)
            except Exception:  # noqa: BLE001
                narr = {"raw": (text or "")[:1000]}
            chk = check(narr, pk, glossary)
            r["attempts"].append({"narration": narr, "check": chk, "meta": meta})
            if chk["ok"]:
                break
        if r["attempts"] and (r["attempts"][-1]["check"]["ok"] or len(r["attempts"]) == 2):
            last = r["attempts"][-1]
            r["final"] = last["narration"] if last["check"]["ok"] else template_narration(pk)
            r["fell_back_to_template"] = not last["check"]["ok"]
        with lock:
            json.dump(res, open(path, "w"), indent=1)
        print(f"[{backend}] {pk['id']} attempts={len(r['attempts'])} ok={r['attempts'][-1]['check']['ok'] if r['attempts'] else None}", flush=True)

    if workers > 1:
        with ThreadPoolExecutor(workers) as ex:
            list(ex.map(one, packets))
    else:
        for pk in packets:
            one(pk)
    json.dump(res, open(path, "w"), indent=1)
    print(f"pending={len(pending)}")


# --------------------------------------------------------------------------- A5 judge

_JUDGE_GAME = "Portes" if V.PORTES else "Fevga" if V.FEVGA else ("standard Plakoto" if V.STD else "Plakoto")
JUDGE_SYSTEM = """You are a careful """ + _JUDGE_GAME + """ expert acting as a judge. You are given an explanation of a """ + _JUDGE_GAME + """ move decision (the moves themselves are hidden as
[MOVE]) and five candidate decisions (position before the move, roll, the move played and the
best move). Which candidate does the explanation describe? Answer JSON only: {"choice": "A".."E"}"""


def redact(text, pk):
    for m in (pk["played"], pk["best"]):
        text = text.replace(m, "[MOVE]")
    return text


def hard_candidates(pk, analysis, decisions, k: int = 4):
    """Round 2: the k analysed mistakes most similar to pk's decision (same roll first,
    then nearest smart features of the played afterstate) as judge distractors."""
    a0 = analysis[pk["gidx"]]
    roll = sorted(decisions[pk["gidx"]]["roll"])
    pool = [a for g, a in analysis.items() if g != pk["gidx"]]
    def dist(a):
        same = sorted(decisions[a["gidx"]]["roll"]) == roll
        return (0 if same else 1, float(np.abs(a["smartA"] - a0["smartA"]).sum()))
    out = []
    for a in sorted(pool, key=dist)[:k]:
        d = decisions[a["gidx"]]
        out.append({"id": f"g{a['gidx']}", "roll": f"{max(d['roll'])}{min(d['roll'])}", "played": a["played"], "best": a["best"],
                    "position_before": Pos.from_row(np.array(d["pos_before"], np.int8)).render()})
    return out


def judge(n_distractors: int = 4, backend: str = "claude", hard: bool = False):
    from explain.analyze import load_analysis
    be = get_backend(backend)
    with open(out_path("narration", "packets.json")) as f:
        packets = json.load(f)
    analysis = {a["gidx"]: a for a in load_analysis()}
    # linear smart-feature model of static sibling gaps (trivial explainer)
    A = list(analysis.values())
    dS = np.stack([a["smartB"] - a["smartA"] for a in A])
    gap = np.array([a["gap_static"] for a in A])
    coef, *_ = np.linalg.lstsq(dS, gap, rcond=None)
    sources = {"template": {pk["id"]: template_narration(pk)["body"] for pk in packets},
               "trivial": {pk["id"]: trivial_explanation(pk, analysis[pk["gidx"]], coef) for pk in packets}}
    base = os.path.dirname(out_path("narration", "x"))
    for fn in sorted(os.listdir(base)):
        if fn.startswith("narr_") and fn.endswith(".json"):
            res = json.load(open(os.path.join(base, fn)))
            sources[fn[5:-5]] = {k: v["final"].get("body", "") for k, v in res.items() if v.get("final")}
    if hard:   # round 2 compares E0's and round 2's Claude narrations, templates, trivial
        sources = {k: v for k, v in sources.items() if k in ("template", "trivial", "e0_claude", "claude_r2")}
        from explain.dataset import load_all
        decisions = load_all()[0]
    path = out_path("narration", "judge_hard.json" if hard else "judge.json")
    out = json.load(open(path)) if os.path.exists(path) else {}
    rng = random.Random(17)
    byid = {pk["id"]: pk for pk in packets}
    jobs = []
    for src, texts in sources.items():
        for pid, text in sorted(texts.items()):
            pk = byid[pid]
            others = [p for p in packets if p["id"] != pid]
            cands = (hard_candidates(pk, analysis, decisions, n_distractors) if hard
                     else rng.sample(others, n_distractors)) + [pk]
            rng.shuffle(cands)
            jobs.append((f"{src}:{pid}", text, pk, cands))
    import threading
    from concurrent.futures import ThreadPoolExecutor
    lock = threading.Lock()
    letters = "ABCDE"

    def one(job):
        key, text, pk, cands = job
        if key in out:
            return
        desc = "\n\n".join(f"{letters[i]}) roll {c['roll']}; played {c['played']}; best {c['best']}\n{c['position_before']}"
                           for i, c in enumerate(cands))
        user = f"EXPLANATION:\n{redact(text, pk)}\n\nCANDIDATES:\n{desc}"
        try:
            t, meta = be.complete(JUDGE_SYSTEM, user, key=("judgehard_" if hard else "judge_") + key.replace(":", "_"), max_tokens=32000)
            ch = str(extract_json(t).get("choice", "?")).strip()[:1]
        except Pending:
            return
        except Exception as e:  # noqa: BLE001
            ch, meta = "?", {"error": str(e)[:100]}
        with lock:
            out[key] = {"correct": letters[cands.index(pk)], "choice": ch, "hit": ch == letters[cands.index(pk)],
                        "cost_usd": meta.get("cost_usd", 0), "error": meta.get("error")}
            json.dump(out, open(path, "w"), indent=1)

    with ThreadPoolExecutor(3) as ex:
        list(ex.map(one, jobs))
    for src in sources:
        hits = [v["hit"] for k, v in out.items() if k.startswith(src + ":")]
        print(f"judge {src}: {np.mean(hits) if hits else float('nan'):.2f} over {len(hits)}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["packets", "narrate", "judge"])
    ap.add_argument("--backend", default="deepseek")
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--tag", default="", help="narration file name suffix (default: the backend)")
    ap.add_argument("--hard", action="store_true", help="judge with similar-decision distractors (round 2)")
    a = ap.parse_args()
    if a.cmd == "packets":
        build_packets()
    elif a.cmd == "narrate":
        narrate(a.backend, a.workers, a.tag)
    else:
        judge(backend=a.backend if a.backend != "deepseek" else "claude", hard=a.hard)
