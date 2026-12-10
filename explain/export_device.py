"""Export the explainer for the iOS app (on-device explanations, no cloud):

- `ExplainerNet.bin`: gold_v11's MLP weights, float32 little-endian
  ("TXN1", n_layers, then per layer: out, in, W[out*in] row-major, b[out]).
- `ExplainerVocabulary.json`: the validated concept vocabulary (best ACCEPTED hypothesis
  per L2 unit over all E0 backends) with names/summaries in en/de/nl/el/fa
  (translations: `explain/vocab_i18n.json`), plus model metadata.
- `explain_fixtures.json` (Swift test fixtures): net activations/gradients, board-language
  program values, per-decision attribution / roll breakdown / edits / segments, rollout
  event vectors under fixed dice. Generated WITHOUT the bear-off DB, because the device
  explainer values every position with the net.

    .venv/bin/python -m explain.export_device

Never hand-edit the outputs; re-run this script.
"""
from __future__ import annotations

import hashlib
import json
import os
import random
import struct

import numpy as np
import torch

from explain.core import Engine, Pos, ROOT, DEFAULT_MODEL, board_from_state, out_path
from explain.boardlang import Ctx, run_scalar, bank_programs
from domain.constants import WHITE, BLACK
from explain import variant as V

RES_DIR = os.path.join(ROOT, "ios", "TavliEngine", "Sources", "TavliEngine", "ExplainResources")
FIX_DIR = os.path.join(ROOT, "ios", "TavliEngine", "Tests", "TavliEngineTests", "ExplainFixtures")
# plakoto v2: round 2 (#336); fevga v1: #333; standard Plakoto v1: #335
VOCAB_VERSION = "portes-v1" if V.PORTES else "fevga-v1" if V.FEVGA else ("plakoto-std-v1" if V.STD else "plakoto-house-v2")
# house Plakoto keeps the plain names; other variants get a suffix (ExplainerNet_fevga.bin, _std, ...)
SUFFIX = V.SUFFIX
ENCODER = "portes_v1" if V.PORTES else "fevga_v1" if V.FEVGA else ("plakoto_std_v1" if V.STD else "unary_v3")
I18N = os.path.join(ROOT, "explain", f"vocab_i18n{SUFFIX}.json")
LANGS = ("en", "de", "nl", "el", "fa")


def stacks(b) -> list:
    """Swift `GameBoard` stacks (bottom -> top) for points 0..25 as "W"/"B" strings."""
    out = []
    if V.PORTES:   # PortesVariant: slot 0 = [Black off..., White bar...], 25 = [White off..., Black bar...]
        for i in range(26):
            if i == 0:
                out.append(["B"] * b.borne_off[BLACK] + ["W"] * b.bar(WHITE))
            elif i == 25:
                out.append(["W"] * b.borne_off[WHITE] + ["B"] * b.bar(BLACK))
            else:
                out.append(["W" if b.p[i] > 0 else "B"] * abs(b.p[i]))
        return out
    for i in range(26):
        if i in (0, 25):   # bear-off trays: Black's off on 0, White's on 25 (Board keeps the count in borne_off)
            out.append(["B" if i == 0 else "W"] * b.borne_off[BLACK if i == 0 else WHITE])
            continue
        n, c, p = b.n[i], b.color[i], b.pinned[i]
        if n == 0:
            out.append([])
            continue
        col = "W" if c == WHITE else "B"
        opp = "B" if c == WHITE else "W"
        out.append(([opp] if p else []) + [col] * n)
    return out


def export_weights(eng: Engine):
    os.makedirs(RES_DIR, exist_ok=True)
    path = os.path.join(RES_DIR, f"ExplainerNet{SUFFIX}.bin")
    with open(path, "wb") as f:
        f.write(b"TXN1")
        f.write(struct.pack("<I", len(eng.layers)))
        for layer in eng.layers:
            W = layer.weight.detach().numpy().astype("<f4")
            bias = layer.bias.detach().numpy().astype("<f4")
            f.write(struct.pack("<II", W.shape[0], W.shape[1]))
            f.write(W.tobytes(order="C"))
            f.write(bias.tobytes())
    return path


def _inline_aliases(prog):
    """Replace feature-bank aliases (accepted by the Python evaluator) by their programs:
    the device interpreter only knows the primitive ops."""
    bank = dict(bank_programs())
    if isinstance(prog, str) and prog in bank:
        return bank[prog]
    if isinstance(prog, dict):
        if prog.get("op") in bank and bank[prog["op"]].get("op") != prog["op"]:
            return bank[prog["op"]]
        out = dict(prog)
        if "args" in out:
            a = out["args"] if isinstance(out["args"], list) else [out["args"]]
            out["args"] = [_inline_aliases(x) for x in a]
        return out
    return prog


def export_vocabulary():
    from explain.narrate import vocabulary
    with open(I18N) as f:
        i18n = json.load(f)
    voc = vocabulary()
    concepts = []
    for u, h in sorted(voc.items()):
        tr = i18n.get(str(u))
        if tr is None:
            raise SystemExit(f"missing translation for unit {u} in {os.path.basename(I18N)}")
        missing = [l for l in LANGS for k in ("name", "summary", "plain", "example") if not tr.get(l, {}).get(k)]
        if missing:
            raise SystemExit(f"vocab_i18n.json: unit {u} lacks {missing[:4]}")
        if tr["en"]["name"] != h["name"]:
            raise SystemExit(f"vocab_i18n.json is stale for unit {u}: {tr['en']['name']!r} != {h['name']!r}")
        s = h["score"]
        concepts.append({
            "id": f"C{u}", "unit": u, "program": _inline_aliases(h["program"]), "polarity": h.get("polarity", "+"),
            "fidelity": round(s["a2_score"], 3), "contrast_sign": round(s["contrast_sign"], 3), "proposed_by": h["backend"],
            "names": {l: tr[l]["name"] for l in LANGS}, "summaries": {l: tr[l]["summary"] for l in LANGS},
            # round 2: beginner-friendly name + one-line example for the drill's plain layer
            "plain_names": {l: tr[l]["plain"] for l in LANGS}, "examples": {l: tr[l]["example"] for l in LANGS},
        })
    with open(os.path.join(DEFAULT_MODEL), "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    doc = {"version": VOCAB_VERSION, "variant": V.NAME, "model": V.MODEL_TAG, "model_sha256": sha,
           "encoder": ENCODER, "layer": 2, "generated_by": "explain/export_device.py", "concepts": concepts}
    path = os.path.join(RES_DIR, f"ExplainerVocabulary{SUFFIX}.json")
    with open(path, "w") as f:
        json.dump(doc, f, indent=1, ensure_ascii=False)
    return doc


def _program_suite(vocab):
    """Vocabulary programs + a slice of the bank that covers every op."""
    progs = [(c["id"], c["program"]) for c in vocab["concepts"]]
    bank = dict(bank_programs())
    if V.FEVGA:
        pick = [n for n, _ in bank_programs() if "@" not in n] + [
            "you.held@opp_start_table", "opp.singles@your_home", "you.reach_open@pts10-12",
            "opp.spares@your_start_table", "opp.checkers@opp_home", "you.held@pts22-24"]
        extra = {f"zone_{k}": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "zone", "name": k}, {"op": "checkers", "side": "opp"}]}]}
                 for k in ("your_home", "opp_start_table", "opp_home", "your_start_table")}
        extra.update({
            "ahead_behind": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "ahead", "side": "opp", "args": [{"op": "held", "side": "you"}]},
                                                                        {"op": "behind", "side": "you", "args": [{"op": "checkers", "side": "opp"}]}]}]},
            "prime_window": {"op": "add", "args": [{"op": "max_prime", "side": "opp", "from": 13, "to": 24}, {"op": "max_prime", "side": "you", "from": 1, "to": 12}]},
            "reach_single": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "reach", "side": "opp"}, {"op": "single", "side": "you"}]}]},
            "spares_wall_gap": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "spares", "side": "opp"}, {"op": "add", "args": [
                {"op": "wall", "side": "opp"}, {"op": "gap", "side": "opp"}]}]}]},
            "spares_you_gap_wall": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "spares", "side": "you"}, {"op": "sub", "args": [
                {"op": "gap", "side": "you"}, {"op": "wall", "side": "you"}]}]}]},
            "mobile_opp": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "mobile", "side": "opp"}, {"op": "point"}]}]},
            "locked_start": {"op": "add", "args": [{"op": "mul", "args": [{"op": "locked", "side": "you"}, {"op": "on_start", "side": "you"}]},
                                                  {"op": "locked", "side": "opp"}]},
        })
        return progs + [(n, bank[n]) for n in pick] + list(extra.items())
    if V.PORTES:
        pick = [n for n, _ in bank_programs() if "@" not in n] + [
            "you.blot_shots@your_outer", "opp.blot_shots@your_home", "you.held@your_home", "opp.held@opp_home",
            "you.blots@pts19-21", "opp.checkers@opp_outer"]
        extra = {
            "shift_window": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "window", "lo": 1, "hi": 6, "args": [{"op": "checkers", "side": "you"}]},
                                                                        {"op": "blot", "side": "opp"}]}]},
            "ahead_behind": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "ahead", "side": "you", "args": [{"op": "checkers", "side": "opp"}]},
                                                                        {"op": "behind", "side": "opp", "args": [{"op": "mobile", "side": "you"}]}]}]},
            "first_last": {"op": "sub", "args": [{"op": "last", "args": [{"op": "checkers", "side": "opp"}]}, {"op": "first", "args": [{"op": "checkers", "side": "you"}]}]},
            "bar_logic": {"op": "if", "args": [{"op": "gt", "args": [{"op": "bar", "side": "opp"}, 0]},
                                               {"op": "sub", "args": [6, {"op": "entry_open", "side": "opp"}]},
                                               {"op": "neg", "args": [{"op": "entry_open", "side": "you"}]}]},
            "mobile_point": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "mobile", "side": "opp"}, {"op": "point"}]}]},
            "rolls_hitting_home": {"op": "rolls_hitting", "side": "you", "args": [{"op": "mul", "args": [
                {"op": "blot", "side": "you"}, {"op": "zone", "name": "your_home"}]}]},
        }
        return progs + [(n, bank[n]) for n in pick] + list(extra.items())
    pick = ["you.pips", "opp.pips", "you.on_start", "opp.on_start", "you.max_prime", "opp.max_prime", "you.rear", "opp.rear",
            "you.rolls_hitting_blots", "opp.rolls_hitting_blots", "you.last_start_checker", "you.stacks3plus",
            "you.spare_checkers", "you.blot_shots", "opp.blot_shots@your_home", "you.trapped@opp_home",
            "opp.pinning@pts4-6", "you.held@your_outer", "you.held_in_front_of_opp_rear", "contact", "pip_diff",
            "you.borne_off", "opp.borne_off",
            # round 2 primitives: mobile, blocked_rolls, ahead/behind
            "you.blocked_rolls", "opp.blocked_rolls", "you.mobility", "opp.mobility", "you.immobile_checkers",
            "opp.immobile_checkers", "you.pins_with_enemy_behind", "opp.pins_with_enemy_behind",
            "you.blots_facing_enemy", "opp.blots_facing_enemy"]
    if V.STD:   # mother rules + larger-die bear-off (mobile / blocked_rolls near the end)
        pick += ["you.mother_pinned", "opp.mother_pinned", "you.pins_mother_start_left", "opp.pins_mother_start_left",
                 "you.mother_shots", "opp.mother_shots", "you.has_borne_off", "opp.has_borne_off"]
    progs += [(n, bank[n]) for n in pick]
    extra = {
        "shift_window": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "window", "lo": 1, "hi": 6, "args": [{"op": "checkers", "side": "you"}]},
                                                                    {"op": "blot", "side": "opp"}]}]},
        "shift_neg": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "shift", "k": -2, "args": [{"op": "held", "side": "opp"}]}, {"op": "held", "side": "you"}]}]},
        "first_last": {"op": "sub", "args": [{"op": "last", "args": [{"op": "checkers", "side": "opp"}]}, {"op": "first", "args": [{"op": "checkers", "side": "you"}]}]},
        "ahead_behind": {"op": "sum", "args": [{"op": "mul", "args": [{"op": "ahead", "side": "you", "args": [{"op": "checkers", "side": "opp"}]},
                                                                    {"op": "behind", "side": "opp", "args": [{"op": "mobile", "side": "you"}]}]}]},
        "minmax": {"op": "add", "args": [{"op": "max", "args": [{"op": "checkers", "side": "you"}]}, {"op": "min", "args": [{"op": "open", "side": "opp"}]}]},
        "logic": {"op": "if", "args": [{"op": "and", "args": [{"op": "gt", "args": [{"op": "pips", "side": "you"}, 100]}, {"op": "not", "args": [{"op": "contact"}]}]},
                                       {"op": "clip", "lo": 0, "hi": 3, "args": [{"op": "abs", "args": [{"op": "neg", "args": [{"op": "borne_off", "side": "you"}]}]}]},
                                       {"op": "div", "args": [{"op": "max_prime", "side": "you", "from": 7, "to": 18}, {"op": "min2", "args": [2, {"op": "max2", "args": [0, 1]}]}]}]},
        "cmp": {"op": "add", "args": [{"op": "ge", "args": [{"op": "on_start", "side": "opp"}, 3]}, {"op": "le", "args": [1, 2]},
                                      {"op": "lt", "args": [{"op": "start_trapped", "side": "you"}, 1]}, {"op": "eq", "args": [{"op": "count", "args": [{"op": "blot", "side": "you"}]}, 2]},
                                      {"op": "or", "args": [0, {"op": "start_trapped", "side": "opp"}]}]},
    }
    progs += list(extra.items())
    return progs


def fixtures(eng: Engine, vocab, n_positions: int = 160, n_decisions: int = 12):
    from explain.dataset import load_all
    from explain.analyze import load_analysis
    from explain.attribution import (after, l2_attribution, roll_breakdown, edits, segments)
    from explain.play import rollout, event_vector, snapshot
    eng.agent.bearoff = None
    rng = random.Random(3)
    decisions, arrays = load_all()
    fx = {"vocab_version": VOCAB_VERSION, "net": [], "programs": {}, "program_positions": [], "decisions": []}
    # --- net: values, L2 activations, gradient of YOUR value wrt L2, on afterstates
    rows = arrays["sib_rows"]
    sel = rng.sample(range(len(rows)), n_positions)
    progs = _program_suite(vocab)
    ctx_rows = []
    for k, i in enumerate(sel):
        mover = WHITE if k % 2 == 0 else BLACK
        b = Pos.from_row(rows[i]).to_board(mover)
        if b.has_won(mover) or b.has_won(-mover) or V.terminal(b):
            continue
        x = eng.encode_after(b, mover)
        t = torch.from_numpy(x).float()
        h2 = eng.acts(t, 2).detach().requires_grad_(True)
        v = eng.value_from(2, h2)
        (g,) = torch.autograd.grad(v, h2)
        if len(fx["net"]) < 40:
            fx["net"].append({"stacks": stacks(b), "mover": "W" if mover == WHITE else "B", "value": float(v),
                              "l2": h2.detach().numpy().round(6).tolist(), "grad_l2": g.numpy().round(8).tolist()})
        fx["program_positions"].append({"stacks": stacks(b), "mover": "W" if mover == WHITE else "B"})
        ctx_rows.append(Pos.from_board(b, mover).to_row())
    ctx = Ctx(np.stack(ctx_rows))
    for name, p in progs:
        fx["programs"][name] = {"program": p, "values": [float(x) for x in run_scalar(p, ctx)]}
    # --- decisions: the first packets' decisions (net positions, contact)
    analysis = {a["gidx"]: a for a in load_analysis()}
    with open(out_path("narration", "packets.json")) as f:
        packets = json.load(f)
    for pk in packets[:n_decisions]:
        d = decisions[pk["gidx"]]
        a = analysis[pk["gidx"]]
        you = d["mover"]
        bA, bB = after(d, a["played_idx"]), after(d, a["best_idx"])
        xA, xB = eng.encode_after(bA, you), eng.encode_after(bB, you)
        att = l2_attribution(eng, xA, xB)
        rb = roll_breakdown(eng, bA, bB, you)
        ed = edits(eng, bA, you, att["vA"], att["vB"])
        sg = segments(eng, d, a["played_idx"], a["best_idx"])
        cA = Ctx(np.stack([Pos.from_board(bA, you).to_row(), Pos.from_board(bB, you).to_row()]))
        concept_vals = {c["id"]: [float(x) for x in run_scalar(c["program"], cA)] for c in vocab["concepts"]}
        drng = random.Random(pk["gidx"])
        rolls = []
        for _ in range(3):
            dice = [(drng.randint(1, 6), drng.randint(1, 6)) for _ in range(16)]
            s0 = {you: snapshot(bA, you), -you: snapshot(bA, -you)}
            ev = event_vector(rollout(eng, bA, you, dice, 16), you, s0)
            rolls.append({"dice": dice, "events": [int(x) for x in ev]})
        b0 = board_from_state(d["state"])
        fx["decisions"].append({
            "id": pk["id"], "stacks_before": stacks(b0), "mover": "W" if you == WHITE else "B", "roll": d["roll"],
            "played": d["moves"][a["played_idx"]], "best": d["moves"][a["best_idx"]],
            "played_notation": a["played"], "best_notation": a["best"],
            "vA": att["vA"], "vB": att["vB"], "attr": att["attr"].round(7).tolist(), "k70": att["k70"],
            "recovered": {str(k): v for k, v in att["recovered"].items()},
            "roll_groups": rb["groups"], "pins_by_point": {str(k): v for k, v in rb["pins_by_point"].items()},
            "variant": V.NAME,
            "roll_values": [[r["vA"], r["vB"]] for r in rb["rows"]],
            "edit_best": ed["best"], "edit_top": ed["top"][:3], "segments": sg.get("segments", []),
            "concepts": concept_vals, "rollouts": rolls,
        })
    os.makedirs(FIX_DIR, exist_ok=True)
    with open(os.path.join(FIX_DIR, f"explain_fixtures{SUFFIX}.json"), "w") as f:
        json.dump(fx, f, separators=(",", ":"))
    return fx


def main():
    eng = Engine()
    export_weights(eng)
    vocab = export_vocabulary()
    fx = fixtures(eng, vocab)
    print(f"exported {len(vocab['concepts'])} concepts; fixtures: {len(fx['net'])} net, {len(fx['programs'])} programs on "
          f"{len(fx['program_positions'])} positions, {len(fx['decisions'])} decisions")


if __name__ == "__main__":
    main()
