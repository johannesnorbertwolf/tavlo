"""Explainer round 2 (#336): retry E0's rejected units with richer evidence, name units
21-40 (picked by their share of the unnamed "other factors" in real mistakes), with
three independent Claude framings per unit and round and up to 6 rounds.

    EXPLAIN_OUT=training_runs/explain_r2 EXPLAIN_MAX_POS=720000 \\
        python -m explain.round2 prepare      # naming data, unit selection, evidence (engine only)
    EXPLAIN_OUT=training_runs/explain_r2 python -m explain.round2 step [--framings ABC]
    EXPLAIN_OUT=training_runs/explain_r2 python -m explain.round2 status

Evidence per unit (shared header + one focus section per framing):
- A "positions":     strongest examples, non-firing look-alikes, per-point and forecast profiles.
- B "contrasts":     sibling pairs (same position and roll, two moves) with the computed
                     features that changed, and the features whose change agrees in sign
                     with the unit's change over all discovery pairs ("contrast correlates").
- C "interventions": single-checker edits of strongly firing positions (one checker of
                     either side moved up to 6 points, pins made/released by the rules),
                     the activation change per edit kind, examples, and the features whose
                     change tracks the activation change ("intervention correlates").
The scorer and the acceptance rule are E0's (`units.UnitScorer`), on 12x more held-out data.
State: `naming/state_claude_r2.json`; prompts via the file exchange (`llm.ClaudeFiles`).
"""
from __future__ import annotations

import argparse
import json
import os
from collections import defaultdict

import numpy as np

from explain.core import Engine, Pos, out_path
from explain import variant as V
from explain.boardlang import grammar, Ctx, bank_matrix, to_text, size, run_scalar, ProgramError
from explain.llm import get_backend, Pending, extract_json
from explain import units as U
from explain import naming as NM

MAX_ROUNDS = 6
E0_TOP20 = [12, 106, 95, 25, 31, 84, 23, 53, 34, 102, 118, 124, 112, 116, 108, 27, 19, 85, 86, 20]
E0_ACCEPTED = [12, 25, 31, 23, 34, 102, 108, 27]
if V.FEVGA or V.STD or V.PORTES:   # no earlier round: all 20 units are new (picked by attribution share)
    E0_TOP20, E0_ACCEPTED = [], []
RETRY = [u for u in E0_TOP20 if u not in E0_ACCEPTED]
E0_SPLIT = 13488   # decisions before this gidx are E0's games (round 2 added the rest)
E0_STATES = ("state_claude.json", "state_deepseek.json")   # copied into naming_e0/
STATE = "state_claude_r2.json"
R2_BACKENDS = ("claude_r2", "deepseek_r2", "claude_opus_r2")   # state files naming/state_<b>.json
FRAMING_NAMES = {"A": "strongest positions", "B": "minimal contrast pairs", "C": "single-checker interventions"}
EVID = lambda *p: out_path("naming", "evidence_r2", *p)


# --------------------------------------------------------------------------- unit selection

def unnamed_share(analysis, named, window: int = 6):
    """Per unit: share of the unnamed attribution mass (|IG| of unnamed units among a
    mistake's top-`window`, the packet's "other factors") it carries, averaged over mistakes."""
    share = np.zeros(128)
    for a in analysis:
        att = np.abs(a["attr"])
        top = np.argsort(-att)[:window]
        un = [int(u) for u in top if int(u) not in named]
        tot = att[un].sum()
        if tot <= 0:
            continue
        for u in un:
            share[u] += att[u] / tot
    return share / max(len(analysis), 1)


def select_new_units(analysis, n: int = 20):
    share = unnamed_share(analysis, set(E0_ACCEPTED))
    ranked = [int(u) for u in np.argsort(-share) if int(u) not in E0_TOP20]
    return ranked[:n], share


# --------------------------------------------------------------------------- interventions

def _edit_fevga(row: np.ndarray, side: str, p: int, q: int):
    """Fevga: move one checker of `side` from index p to q; q must not hold an enemy checker."""
    r = row.astype(np.int16).copy()
    n, on = (slice(0, 24), slice(24, 48)) if side == "you" else (slice(24, 48), slice(0, 24))
    N, ON = r[n], r[on]
    if N[p] <= 0 or ON[q] > 0:
        return None
    tags = ["leaves a point" if N[p] == 1 else "takes a spare"]
    N[p] -= 1
    tags.append("makes a point" if N[q] == 0 else "stacks")
    N[q] += 1
    return r.astype(np.int8), tags


def _edit_portes(row: np.ndarray, side: str, p: int, q: int):
    """Portes: move one checker of `side` from index p to q (0-based, YOUR coordinates); a
    lone enemy checker on q is hit to its bar (row columns 98 = your bar, 99 = opp's)."""
    r = row.astype(np.int16).copy()
    n, on, obar = (slice(0, 24), slice(24, 48), 99) if side == "you" else (slice(24, 48), slice(0, 24), 98)
    N, ON = r[n], r[on]
    if N[p] <= 0 or ON[q] >= 2:
        return None
    tags = ["breaks a point, leaves a blot" if N[p] == 2 else "moves a blot" if N[p] == 1 else "takes a spare"]
    N[p] -= 1
    if ON[q] == 1:
        ON[q] = 0
        r[obar] += 1
        N[q] += 1
        tags.append("hits")
    elif N[q] == 0:
        N[q] = 1
        tags.append("new blot")
    elif N[q] == 1:
        N[q] = 2
        tags.append("makes a point")
    else:
        N[q] += 1
        tags.append("stacks")
    return r.astype(np.int8), tags


def _edit(row: np.ndarray, side: str, p: int, q: int):
    """Move one free checker of `side` from index p to q (0-based, YOUR coordinates) under
    the pin rules. Returns (new_row, tags) or None if q is blocked."""
    r = row.astype(np.int16).copy()
    if side == "you":
        n, on, trap, otrap = slice(0, 24), slice(24, 48), slice(48, 72), slice(72, 96)
    else:
        n, on, trap, otrap = slice(24, 48), slice(0, 24), slice(72, 96), slice(48, 72)
    N, ON, TR, OTR = r[n], r[on], r[trap], r[otrap]     # views: own free, other free, own trapped, other trapped
    if N[p] <= 0:
        return None
    if ON[q] >= 2 or (ON[q] == 1 and TR[q] == 1):        # held by the other side
        return None
    tags = []
    before = N[p]
    N[p] -= 1
    if N[p] == 0 and OTR[p]:
        OTR[p] = 0
        ON[p] = 1
        tags.append("releases a pin")
    elif before == 2 and not OTR[p]:
        tags.append("breaks a point, leaves a blot")
    elif before == 1:
        tags.append("moves a blot")
    else:
        tags.append("takes a spare")
    if ON[q] == 1:
        ON[q] = 0
        OTR[q] = 1
        N[q] += 1
        tags.append("pins")
    elif N[q] == 0:
        N[q] = 1
        tags.append("new blot")
    elif N[q] == 1 and not OTR[q]:
        N[q] = 2
        tags.append("makes a point")
    else:
        N[q] += 1
        tags.append("stacks")
    if r[72] or r[48 + 23]:   # opp start checker pinned (you won) / yours pinned (you lost)
        return None
    return r.astype(np.int8), tags


def _zone(p):  # p 1-based, your coordinates
    return ("your home", "your outer", "opp outer", "opp home")[(p - 1) // 6]


def interventions(eng, data, idx, unit_list):
    """All single-checker edits (|p-q| <= 6, either direction, either side) of positions `idx`.
    Returns dict with base act [n_pos, units], edit records and edited rows / acts."""
    rows = data["rows"][idx]
    movers = data["mover"][idx]
    recs, erows, emov = [], [], []
    for k, row in enumerate(rows):
        for side in ("you", "opp"):
            free = row[0:24] if side == "you" else row[24:48]
            for p in np.flatnonzero(free > 0):
                for dq in range(-6, 7):
                    q = p + dq
                    if dq == 0 or q < 0 or q > 23:
                        continue
                    res = (_edit_fevga if V.FEVGA else _edit_portes if V.PORTES else _edit)(row, side, int(p), int(q))
                    if res is None:
                        continue
                    nr, tags = res
                    if V.FEVGA and side == "opp":   # forward = along the opponent's path
                        path = V.opp_path_points()
                        fwd = path.index(int(q) + 1) > path.index(int(p) + 1)
                    else:
                        fwd = (dq < 0) if side == "you" else (dq > 0)
                    recs.append({"pos": k, "side": side, "from": int(p) + 1, "to": int(q) + 1, "tags": tags,
                                 "forward": bool(fwd)})
                    erows.append(nr)
                    emov.append(movers[k])
    erows = np.stack(erows)
    l2e, _l3, _v, _s = U.layer_data(eng, erows, np.array(emov, np.int8))
    return {"rows": rows, "base": data["l2"][idx][:, unit_list], "recs": recs, "erows": erows,
            "eact": l2e[:, unit_list]}


# --------------------------------------------------------------------------- evidence

def contrast_pairs_all(act, dec, thresh_frac=0.05):
    """(hi, lo) sibling index pairs per decision (max vs min activation), as the scorer."""
    order = np.argsort(dec, kind="stable")
    bounds = np.flatnonzero(np.diff(dec[order])) + 1
    pairs = []
    amax = act.max() + 1e-9
    for grp in np.split(order, bounds):
        if len(grp) < 2:
            continue
        a = act[grp]
        if a.max() - a.min() > thresh_frac * amax:
            pairs.append((grp[int(np.argmax(a))], grp[int(np.argmin(a))], float(a.max() - a.min())))
    pairs.sort(key=lambda t: -t[2])
    return pairs[: max(200, len(pairs) // 3)]


def sign_agreement(B, pairs):
    """Per bank column: share of pairs where the feature rises with the unit (ties = wrong),
    share where it falls, tie rate."""
    hi = np.array([p[0] for p in pairs])
    lo = np.array([p[1] for p in pairs])
    d = B[hi] - B[lo]
    up = (d > 1e-9).mean(0)
    down = (d < -1e-9).mean(0)
    return up, down, 1 - up - down


def build_evidence_r2(eng, data, decisions, unit, reg_ids, reg_desc, bank_names, Bd, Bz_std, role, forecast, iv):
    disc = np.where(data["heldout"] == 0)[0]
    act = data["l2"][disc, unit]
    rows = data["rows"][disc]
    reg = reg_ids[disc]
    dec = data["dec"][disc]
    fire = act > 1e-6
    ev = {"unit": unit, "fires_on": float(fire.mean()), "act_max": float(act.max()), "n_discovery": int(len(disc)),
          "act_p90_when_firing": float(np.percentile(act[fire], 90)) if fire.any() else 0.0}
    mass = {int(r): float(act[reg == r].sum()) for r in np.unique(reg)}
    tot = sum(mass.values()) + 1e-9
    ev["regimes"] = sorted([{"regime": r, "share_of_activation": m / tot, "fires_in_regime": float(fire[reg == r].mean()),
                             "regime_desc": reg_desc.get(r, "other")} for r, m in mass.items()],
                           key=lambda x: -x["share_of_activation"])[:4]
    ev["primary_regime"] = ev["regimes"][0]["regime"]
    # correlates (raw, beyond smart features)
    S = data["smart"][disc]
    S1 = np.c_[S, np.ones(len(S))]
    coef, *_ = np.linalg.lstsq(S1, act, rcond=None)
    resid = act - S1 @ coef
    ev["smart_feature_r2"] = float(1 - resid.var() / (act.var() + 1e-12))
    sub = np.random.default_rng(unit).choice(len(disc), min(len(disc), 60000), replace=False)
    raw = [(n, U._rho(Bd[sub, k], act[sub])) for k, n in enumerate(bank_names)]
    res = [(n, U._rho(Bd[sub, k], resid[sub])) for k, n in enumerate(bank_names)]
    ev["bank_correlates"] = [f"{n} {r:+.2f}" for n, r in sorted(raw, key=lambda t: -abs(t[1]))[:12]]
    ev["bank_correlates_beyond_smart"] = [f"{n} {r:+.2f}" for n, r in sorted(res, key=lambda t: -abs(t[1]))[:10]]
    ev["value_role"] = role
    ev["forecast"] = forecast.get(unit, [])
    # ---- A: positions
    order = np.argsort(-act)
    seen, top = set(), []
    for i in order:
        if int(dec[i]) in seen:
            continue
        seen.add(int(dec[i]))
        top.append(i)
        if len(top) >= 14:
            break
    ev["top_examples"] = [{"activation": round(float(act[i]), 3), "regime": int(reg[i]), "position": Pos.from_row(rows[i]).render()}
                          for i in top]
    # quantile table of the top correlates: mean feature value by activation band
    bands = [("not firing", ~fire)]
    if fire.any():
        q = np.percentile(act[fire], [50, 90])
        bands += [("firing, below median", fire & (act <= q[0])), ("firing, median-p90", fire & (act > q[0]) & (act <= q[1])),
                  ("top 10% of firing", fire & (act > q[1]))]
    topf = [n.rsplit(" ", 1)[0] for n in ev["bank_correlates"][:6]]
    ev["band_table"] = [{"band": b, "n": int(m.sum()), **{f: round(float(Bd[m, bank_names.index(f)].mean()), 2) for f in topf}}
                        for b, m in bands if m.any()]
    nf = np.where(~fire)[0]
    looks = []
    if len(nf):
        nf_s = nf if len(nf) <= 40000 else np.random.default_rng(1).choice(nf, 40000, replace=False)
        Z = Bd / Bz_std
        for i in top[:6]:
            j = nf_s[int(np.argmin(np.abs(Z[nf_s] - Z[i]).sum(1)))]
            looks.append({"position": Pos.from_row(rows[j]).render()})
    ev["non_firing_lookalikes"] = looks
    C = Ctx(rows[sub[:30000]])
    prof = []
    for name, Fm in (("your checkers", C.me_n + C.me_trap), ("opp checkers", C.op_n + C.op_trap)):
        cors = [(U._rho(Fm[:, p], act[sub[:30000]]) if Fm[:, p].std() > 0 else 0.0) for p in range(24)]
        prof.append(name + ": " + " ".join(f"{p + 1}:{c:+.2f}" for p, c in enumerate(cors) if abs(c) >= 0.12))
    ev["point_profile"] = prof
    # ---- B: contrasts
    pairs = contrast_pairs_all(act, dec)
    up, down, tie = sign_agreement(Bd, pairs)
    cc = []
    for k, n in enumerate(bank_names):
        if up[k] >= down[k]:
            cc.append((up[k], f"{n} rises: {up[k]:.2f} (falls {down[k]:.2f}, unchanged {tie[k]:.2f})"))
        else:
            cc.append((down[k], f"{n} FALLS: {down[k]:.2f} (rises {up[k]:.2f}, unchanged {tie[k]:.2f})"))
    ev["n_contrast_pairs"] = len(pairs)
    ev["contrast_correlates"] = [t for _, t in sorted(cc, key=lambda t: -t[0])[:14]]
    # examples: big activation change per board change, one per decision, with changed features
    cps, used = [], set()
    scored = []
    for hi, lo, da in pairs[:4000]:
        bd = int(np.abs(rows[hi, :96].astype(np.int16) - rows[lo, :96]).sum())
        scored.append((da / max(bd, 1), hi, lo))
    scored.sort(key=lambda t: -t[0])
    for _sc, hi, lo in scored:
        dd = int(dec[hi])
        if dd in used:
            continue
        used.add(dd)
        D = decisions[int(dd)]
        dz = (Bd[hi] - Bd[lo]) / Bz_std
        ch = [k for k in np.argsort(-np.abs(dz))[:6] if abs(dz[k]) > 1e-6]
        cps.append({"before_move": Pos.from_row(np.array(D["pos_before"], np.int8)).render(),
                    "roll": f"{max(D['roll'])}{min(D['roll'])}",
                    "move_HIGH": D["notation"][int(data["move"][disc[hi]])], "act_HIGH": round(float(act[hi]), 3),
                    "move_LOW": D["notation"][int(data["move"][disc[lo]])], "act_LOW": round(float(act[lo]), 3),
                    "changed": [f"{bank_names[k]} {Bd[hi, k]:g} vs {Bd[lo, k]:g}" for k in ch]})
        if len(cps) >= 22:
            break
    ev["contrast_pairs"] = cps
    # ---- C: interventions
    if iv is not None:
        ui = iv["units"].index(unit)
        base = iv["base"][:, ui]
        recs = iv["recs"]
        pos_of = np.array([r["pos"] for r in recs])
        da = iv["eact"][:, ui] - base[pos_of]
        ev["iv_n_positions"] = int(len(base))
        ev["iv_n_edits"] = int(len(recs))
        groups = defaultdict(list)
        for r, d in zip(recs, da):
            who = "your" if r["side"] == "you" else "opp's"
            groups[f"{who} checker: {r['tags'][0]}"].append(d)
            groups[f"{who} checker: {r['tags'][1]}"].append(d)
            groups[f"{who} checker {'forward' if r['forward'] else 'BACK'}: {_zone(r['from'])} -> {_zone(r['to'])}"].append(d)
        tab = []
        scale = float(np.abs(da).mean() + 1e-9)
        for g, v in groups.items():
            v = np.array(v)
            if len(v) >= 30:
                tab.append((abs(v.mean()) / scale, f"{g}: mean change {v.mean():+.3f}, rises in {np.mean(v > 1e-6):.0%}, falls in {np.mean(v < -1e-6):.0%} (n={len(v)})"))
        ev["iv_table"] = [t for _, t in sorted(tab, key=lambda t: -t[0])[:16]]
        ev["iv_mean_abs_change"] = scale
        # correlates: change of a bank feature vs change of the activation over all edits
        Bi = iv["B_edit"] - iv["B_base"][pos_of]
        ic = []
        for k, n in enumerate(bank_names):
            if Bi[:, k].std() < 1e-9:
                continue
            ic.append((abs(U._rho(Bi[:, k], da)), f"{n} {U._rho(Bi[:, k], da):+.2f}"))
        ev["iv_correlates"] = [t for _, t in sorted(ic, key=lambda t: -t[0])[:14]]
        # examples: largest |change|, at most 2 per position
        ex, per = [], defaultdict(int)
        for j in np.argsort(-np.abs(da)):
            r = recs[j]
            if per[r["pos"]] >= 2:
                continue
            per[r["pos"]] += 1
            who = "your" if r["side"] == "you" else "opp's"
            ex.append({"position": Pos.from_row(iv["rows"][r["pos"]]).render(), "act": round(float(base[r["pos"]]), 3),
                       "edit": f"move {who} checker {r['from']}->{r['to']} ({', '.join(r['tags'])})",
                       "act_after": round(float(base[r['pos']] + da[j]), 3)})
            if len(ex) >= 16:
                break
        ev["iv_examples"] = ex
    return ev


def header_text(ev: dict) -> str:
    L = [f"L2 UNIT {ev['unit']}: fires on {ev['fires_on']:.0%} of {ev['n_discovery']} positions; max activation {ev['act_max']:.2f}.",
         f"Value role: {json.dumps(ev['value_role'])}",
         "Regimes where it is active (share of its total activation): " +
         "; ".join(f"R{r['regime']} {r['share_of_activation']:.0%} (fires in {r['fires_in_regime']:.0%} of R{r['regime']}: {r['regime_desc']})" for r in ev["regimes"]),
         f"Linear R^2 from the {V.SMART_N} standard features of the encoder (pips, held points, prime, ...): {ev['smart_feature_r2']:.2f}",
         "Strongest correlates in the feature bank (rank corr with activation): " + ", ".join(ev["bank_correlates"]),
         "Correlates AFTER removing the standard features: " + ", ".join(ev["bank_correlates_beyond_smart"])]
    return "\n".join(L)


def focus_text(ev: dict, framing: str) -> str:
    L = []
    if framing == "A":
        L.append("MEAN FEATURE VALUES BY ACTIVATION BAND:")
        L += ["  " + json.dumps(b) for b in ev["band_table"]]
        L.append("Per-point profile (rank correlation with checker counts on each point, |r|>=0.12):")
        L += ["  " + p for p in ev["point_profile"]]
        if ev["forecast"]:
            L.append("Forecast profile (what high activation predicts in the next 2-16 plies of self-play, value held fixed):")
            L += ["  " + f for f in ev["forecast"][:8]]
        L.append("STRONGEST EXAMPLES (position right after YOUR move; opponent to roll):")
        for e in ev["top_examples"]:
            L.append(f"- act {e['activation']} [R{e['regime']}]\n{e['position']}")
        L.append("SIMILAR POSITIONS WHERE IT DOES NOT FIRE (activation 0):")
        L += [f"- {e['position']}" for e in ev["non_firing_lookalikes"]]
    elif framing == "B":
        L.append(f"CONTRAST CORRELATES: over {ev['n_contrast_pairs']} sibling pairs (same position and roll, the move with the "
                 "highest vs the lowest activation), how often each computed feature changes in the same direction. "
                 "This is exactly the engine's contrast test (it needs >= 0.80, unchanged counts as wrong):")
        L += ["  " + t for t in ev["contrast_correlates"]]
        L.append("MINIMAL CONTRAST PAIRS (same position and roll, two different moves by YOU; 'changed' = features that "
                 "differ most, HIGH-move value vs LOW-move value):")
        for c in ev["contrast_pairs"]:
            L.append(f"- before your move:\n{c['before_move']}\n  roll {c['roll']}: move {c['move_HIGH']} -> act {c['act_HIGH']}; "
                     f"move {c['move_LOW']} -> act {c['act_LOW']}\n  changed: " + "; ".join(c["changed"]))
    elif framing == "C":
        L.append(f"SINGLE-CHECKER INTERVENTIONS: {ev.get('iv_n_edits', 0)} edits of {ev.get('iv_n_positions', 0)} positions where "
                 "the unit fires strongly; each edit moves ONE checker (yours or the opponent's) up to 6 points, forward or "
                 "BACK, with the normal " + ("rules (no landing on an enemy point)" if V.FEVGA else "hit rules (a lone enemy checker goes to the bar)" if V.PORTES else "pin rules") + ". Mean |activation change| per edit: "
                 f"{ev.get('iv_mean_abs_change', 0):.3f}.")
        L.append("Activation change by edit kind (sorted by size):")
        L += ["  " + t for t in ev.get("iv_table", [])]
        L.append("INTERVENTION CORRELATES (rank corr of a feature's change with the activation change over all edits):")
        L.append("  " + ", ".join(ev.get("iv_correlates", [])))
        L.append("LARGEST SINGLE EDITS:")
        for e in ev.get("iv_examples", []):
            L.append(f"- act {e['act']} -> {e['act_after']} after: {e['edit']}\n{e['position']}")
    return "\n".join(L)


# --------------------------------------------------------------------------- prepare

def prepare():
    import torch
    from explain.dataset import load_all
    from explain.analyze import load_analysis
    eng = Engine()
    decisions, arrays = load_all()
    analysis = load_analysis()
    print(f"decisions {len(decisions)}, analysed mistakes {len(analysis)}", flush=True)
    data = U.build_naming_data(eng, decisions, arrays)
    print(f"naming data: {len(data['rows'])} positions, held-out {int((data['heldout'] == 1).sum())}", flush=True)
    reg_ids, _ = U.regimes(data["l3"])
    reg_desc = NM.regime_descriptions(data, reg_ids)
    new_units, share = select_new_units(analysis)
    units = E0_TOP20 + new_units
    print("new units (21-40):", new_units, flush=True)
    fc = U.forecast_profiles(eng, decisions, arrays, units)
    disc = np.where(data["heldout"] == 0)[0]
    names, Bd = bank_matrix(Ctx(data["rows"][disc]))
    Bz_std = Bd.std(0) + 1e-6
    rel = {r["unit"]: r for r in U.unit_relevance(analysis)}
    X_l2 = torch.from_numpy(data["l2"][disc][:8000]).requires_grad_(True)
    (g,) = torch.autograd.grad(eng.value_from(2, X_l2).sum(), X_l2)
    g = g.numpy()
    # interventions: 50 strongest (one per decision) + 20 random firing positions per unit
    rng = np.random.default_rng(4)
    idx_all, owner = [], []
    for u in units:
        act = data["l2"][disc, u]
        seen, pick = set(), []
        for i in np.argsort(-act):
            d = int(data["dec"][disc[i]])
            if d in seen:
                continue
            seen.add(d)
            pick.append(int(disc[i]))
            if len(pick) >= 50:
                break
        firing = disc[act > 1e-6]
        if len(firing):
            pick += [int(x) for x in rng.choice(firing, min(20, len(firing)), replace=False)]
        idx_all.append(pick)
    os.makedirs(EVID(), exist_ok=True)
    meta = {"units": units, "retry": RETRY, "new": new_units, "e0_accepted": E0_ACCEPTED,
            "unnamed_share": {int(u): round(float(share[u]), 4) for u in np.argsort(-share)[:60]},
            "regimes": {int(k): v for k, v in reg_desc.items()}, "n_positions": int(len(data["rows"])),
            "n_heldout": int((data["heldout"] == 1).sum()), "n_analysed_mistakes": len(analysis)}
    for u, pick in zip(units, idx_all):
        iv = interventions(eng, data, np.array(pick), [u])
        iv["units"] = [u]
        iv["B_base"] = bank_matrix(Ctx(iv["rows"]))[1]
        iv["B_edit"] = bank_matrix(Ctx(iv["erows"]))[1]
        r = rel.get(u, {"top3_share": 0.0})
        firing = data["l2"][disc][:8000, u] > 0
        role = {"top3_share_of_mistakes": round(r["top3_share"], 3),
                "share_of_unnamed_factors_in_mistakes": round(float(share[u]), 3),
                "pp_of_your_win_chance_per_unit_activation": round(float(g[firing, u].mean() * 100), 2) if firing.any() else 0.0}
        ev = build_evidence_r2(eng, data, decisions, u, reg_ids, reg_desc, names, Bd, Bz_std, role, fc, iv)
        with open(EVID(f"unit_{u:03d}.json"), "w") as f:
            json.dump(ev, f, indent=1)
        for F in "ABC":
            with open(EVID(f"unit_{u:03d}_{F}.md"), "w") as f:
                f.write(header_text(ev) + "\n\n" + focus_text(ev, F))
        print("evidence", u, f"{len(iv['recs'])} edits", flush=True)
    with open(out_path("naming", "meta_r2.json"), "w") as f:
        json.dump(meta, f, indent=1)
    # the E0 scorer reads naming/meta.json + evidence/unit_NNN.json (primary regime)
    os.makedirs(os.path.dirname(out_path("naming", "evidence", "x")), exist_ok=True)
    for u in units:
        with open(EVID(f"unit_{u:03d}.json")) as f:
            ev = json.load(f)
        with open(out_path("naming", "evidence", f"unit_{u:03d}.json"), "w") as f:
            json.dump({"primary_regime": ev["primary_regime"], "unit": u}, f)
    with open(out_path("naming", "meta.json"), "w") as f:
        json.dump({"units": units}, f)


# --------------------------------------------------------------------------- loop

SYSTEM_R2 = """You are a backgammon/{game} expert and an interpretability scientist. You name an
internal feature (a hidden unit) of a neural network that evaluates {game_long} positions.

{rules}

{grammar}

TASK: read the evidence about one unit and propose 3 hypotheses for what it detects.
Each hypothesis needs a PROGRAM in the board language above that should rank positions
like the unit's activation does. The engine scores it on unseen positions:
  - fidelity: rank correlation >= 0.70 with the activation (overall, or within the unit's
    main regime), or AUROC >= 0.85 for "fires vs does not fire";
  - contrast: over sibling moves of the same position and roll (the move where the unit is
    highest vs lowest), the program must move in the same direction in >= 80% of pairs;
    an unchanged program value counts as WRONG. A program that only describes the context
    (things YOUR move cannot change) fails this test even with high correlation: combine
    context with what the move changes (e.g. multiply a context gate by a movable quantity).
Both are needed. Prefer expert-level, specific concepts ({concepts}) over generic ones,
but the score decides.
This evidence focuses on: {focus}.

Answer with JSON only:
{{"hypotheses": [{{"name": "short expert name (<= 6 words)", "summary": "one line",
  "description": "2-3 sentences", "program": <program JSON>, "polarity": "+" or "-",
  "why_it_matters": "phrased via what it predicts for the next turns"}}]}}
"""


def system_r2(framing: str) -> str:
    return SYSTEM_R2.format(rules=NM._rules_text(False), grammar=grammar(), focus=FRAMING_NAMES[framing], **NM.GAME_WORDS)


def _decisions():
    if "dec" not in _CACHE:
        from explain.dataset import load_all
        _CACHE["dec"] = load_all()[0]
    return _CACHE["dec"]


_CACHE = {}


def contrast_failures(sc, values, k=3):
    """Held-out sibling pairs where the program does not move with the unit (largest unit change first)."""
    data = NM._SCORERS["data"]
    out = []
    for hi, lo, da in sc.pairs:
        if values[hi] - values[lo] > 1e-9:
            continue
        D = _decisions()[int(sc.dec[hi])]
        gi_hi, gi_lo = sc.idx[hi], sc.idx[lo]
        out.append(f"- before your move:\n{Pos.from_row(np.array(D['pos_before'], np.int8)).render()}\n  roll "
                   f"{max(D['roll'])}{min(D['roll'])}: move {D['notation'][int(data['move'][gi_hi])]} -> act {sc.act[hi]:.2f}, "
                   f"program {values[hi]:.2f}; move {D['notation'][int(data['move'][gi_lo])]} -> act {sc.act[lo]:.2f}, program {values[lo]:.2f}")
        if len(out) >= k:
            break
    return out


def _fmt_attempt(tag, h, n=350):
    s = h.get("score", {})
    if "error" in s:
        return f"- {tag} '{h.get('name')}': PROGRAM ERROR {s['error']}"
    return (f"- {tag} '{h.get('name')}': rank corr overall {s['rho_all']:+.2f}, in main regime {s['rho_regime']:+.2f}, "
            f"AUROC {s['auroc_all']:.2f}, contrast sign {s['contrast_sign']:.2f}; program {to_text(h.get('program'))[:n]}")


def e0_attempts(unit, sc, k=6):
    """E0's best attempts for a retried unit, re-scored on the round-2 held-out data."""
    hs = []
    for fn in E0_STATES:
        p = out_path("naming_e0", fn)
        if not os.path.exists(p):
            continue
        with open(p) as f:
            st = json.load(f)
        for rd in st.get(str(unit), {}).get("rounds", []):
            hs += rd.get("hypotheses", [])
    for h in hs:
        s = sc.score(h.get("program"), h.get("polarity", "+"))
        s.pop("_values", None)
        h["score"] = s
    hs = [h for h in hs if "error" not in h["score"]]
    hs.sort(key=lambda h: -(h["score"]["a2_score"] + h["score"]["contrast_sign"]))
    return hs[:k]


def feedback_r2(unit, rounds, sc):
    L = []
    prior = e0_attempts(unit, sc) if unit in RETRY else []
    if prior:
        L.append("EARLIER ATTEMPTS FROM A PREVIOUS STUDY (none accepted; re-scored on the current unseen positions):")
        L += [_fmt_attempt("earlier", h) for h in prior]
    best = None
    for h in prior:
        if best is None or h["score"]["a2_score"] + h["score"]["contrast_sign"] > best[0]:
            best = (h["score"]["a2_score"] + h["score"]["contrast_sign"], h)
    if rounds:
        L.append("YOUR TEAM'S ATTEMPTS IN THIS STUDY (several analysts, scored on unseen positions):")
        for r, rd in sorted(enumerate(rounds), key=lambda t: t[0]):
            for h in rd["hypotheses"]:
                L.append(_fmt_attempt(f"round {r + 1}", h))
                s = h.get("score", {})
                if "error" not in s:
                    k = s["a2_score"] + s["contrast_sign"]
                    if best is None or k > best[0]:
                        best = (k, h)
    if best is not None:
        vals = NM.scorer_values(sc, best[1])
        if vals is not None:
            L.append(f"COUNTEREXAMPLES for the best so far ('{best[1].get('name')}'), positions:")
            for c in sc.counterexamples(vals, k=2):
                L.append(f"- {c['kind']}: activation {c['activation']:.2f}, program {c['program']:.2f}\n{c['position']}")
            cf = contrast_failures(sc, vals)
            if cf:
                L.append("CONTRAST FAILURES for it (sibling moves where the unit changes but the program does not follow):")
                L += cf
    if L:
        L.append("Propose improved hypotheses (refine the best, add conditions, or try a new idea; do not repeat a scored program).")
    return "\n".join(L)


def state_load(name="claude_r2"):
    p = out_path("naming", f"state_{name}.json")
    if os.path.exists(p):
        with open(p) as f:
            return json.load(f)
    return {}


def state_save(st, name="claude_r2"):
    with open(out_path("naming", f"state_{name}.json"), "w") as f:
        json.dump(st, f, indent=1)


def team_rounds(unit, states):
    """All round-2 rounds for `unit` over the backends' states, merged per round index
    (the namers see one another's scored attempts from earlier rounds)."""
    merged = []
    for st in states:
        for r, rd in enumerate(st.get(str(unit), {}).get("rounds", [])):
            while len(merged) <= r:
                merged.append({"hypotheses": []})
            merged[r]["hypotheses"] += rd["hypotheses"]
    return merged


def _parse(text):
    obj = extract_json(text)
    hyps = obj.get("hypotheses", obj.get("hypothesis", [])) if isinstance(obj, dict) else obj
    if isinstance(hyps, dict):
        hyps = [hyps]
    if not hyps and isinstance(obj, dict) and "program" in obj:
        hyps = [obj]
    hyps = [h for h in hyps if isinstance(h, dict)]
    if not hyps:
        raise ValueError("no hypotheses in the answer")
    return hyps[:3]


def team_accepted(unit, states):
    return any(h.get("score", {}).get("accepted") for rd in team_rounds(unit, states) for h in rd["hypotheses"])


def _good_enough(h, refine):
    s = h.get("score", {})
    return bool(s.get("accepted")) and (refine is None or s.get("a2_score", -1) >= refine)


def run_unit(be, unit, st, framings, others=(), max_rounds=MAX_ROUNDS, refine=None):
    """One backend's naming rounds for `unit`; stops when any backend has accepted it.
    `others` = the other backends' states (their attempts go into the feedback).
    `refine` (a ρ target): also work on units another backend already named, and stop only at
    an own accepted hypothesis with ρ >= refine (the vocabulary keeps the best accepted one)."""
    us = st.setdefault(str(unit), {"rounds": [], "done": False, "calls": []})
    sc = NM.scorer(unit)
    while not us["done"] and len(us["rounds"]) < max_rounds:
        if refine is None and team_accepted(unit, [st, *others]):
            break
        r = len(us["rounds"])
        prev = us["rounds"][:r] + team_rounds(unit, list(others))   # own rounds + everything the other namer scored
        fb = feedback_r2(unit, prev, sc)
        if refine is not None:
            acc = [h for rd in team_rounds(unit, list(others)) for h in rd["hypotheses"] if h.get("score", {}).get("accepted")]
            if acc:
                b = max(acc, key=lambda h: h["score"]["a2_score"])
                fb += (f"\n\nGOAL OF THIS ROUND: the unit already has an accepted name ('{b.get('name')}', rho "
                       f"{b['score']['a2_score']:.2f}, AUROC {b['score']['auroc_all']:.2f}, contrast {b['score']['contrast_sign']:.2f}), "
                       f"but it is a weak graded measure. Find a SIMPLER, crisper program that tracks the activation as a "
                       f"graded quantity: rho >= {refine:.2f} with contrast >= 0.8. Prefer one plain board quantity "
                       f"(or a quantity gated by one condition) over a sum of several terms; the name must say exactly what "
                       f"the program measures.")
            else:
                fb += (f"\n\nGOAL OF THIS ROUND: no hypothesis has been accepted for this unit yet. Most earlier attempts "
                       f"describe the context well but fail the contrast test: make the program change with what the move "
                       f"changes (points made or broken, checkers moved between zones, reach gained or lost).")
        answers, pending = {}, False
        if framings.startswith("rotate"):                              # rotate[:LETTERS]: one framing per round
            order = framings.split(":", 1)[1] if ":" in framings else "BCA"
            fr = order[r % len(order)]
        else:
            fr = framings
        for F in fr:
            with open(EVID(f"unit_{unit:03d}_{F}.md")) as f:
                user = f.read()
            if fb:
                user += "\n\n" + fb
            key = f"r2_u{unit:03d}_r{r}_{F}" if be.name == "claude" else f"r2{be.name}_u{unit:03d}_r{r}_{F}"
            try:
                answers[F] = be.complete(system_r2(F), user, key=key,
                                         **({"max_tokens": 48000} if be.name == "deepseek" else {}))
            except Pending:
                pending = True
            except Exception as e:  # noqa: BLE001  (API error: record as an unparseable answer)
                answers[F] = (None, {"error": f"{type(e).__name__}: {str(e)[:200]}", "seconds": 0, "cost_usd": 0.0})
        if pending:
            return "pending"
        rd = {"hypotheses": [], "framings": {}}
        for F, (text, meta) in answers.items():
            us["calls"].append(dict(meta, framing=F, round=r + 1))
            try:
                for h in _parse(text):
                    s = sc.score(h.get("program"), h.get("polarity", "+"))
                    s.pop("_values", None)
                    if "error" not in s:
                        s["program_size"] = size(h["program"])
                    h["score"] = s
                    h["framing"] = F
                    rd["hypotheses"].append(h)
                rd["framings"][F] = {"ok": True}
            except Exception as e:  # noqa: BLE001
                rd["framings"][F] = {"parse_error": f"{type(e).__name__}: {str(e)[:120]}", "raw": (text or "")[:2000]}
        us["rounds"].append(rd)
        if any(_good_enough(h, refine) for h in rd["hypotheses"]):
            us["done"] = True
    us["done"] = us["done"] or len(us["rounds"]) >= max(MAX_ROUNDS, max_rounds) or (refine is None and team_accepted(unit, [st, *others]))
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


def step(framings="ABC", only=None, backend="claude", max_rounds=MAX_ROUNDS, workers=1, refine=None):
    be = get_backend(backend)
    name = f"{backend}_r2"
    with open(out_path("naming", "meta_r2.json")) as f:
        meta = json.load(f)
    units = meta["retry"] + meta["new"]
    if only:
        units = [u for u in units if u in only]
    st = state_load(name)
    others = [state_load(b) for b in R2_BACKENDS if b != name]
    res = {}
    NM.scorer(units[0])
    if workers > 1:
        import threading
        from concurrent.futures import ThreadPoolExecutor
        lock = threading.Lock()

        def one(u):
            r = run_unit(be, u, st, framings, others, max_rounds, refine)
            with lock:
                state_save(st, name)
            print(f"[{name}] unit {u}: {r}", flush=True)
            return u, r
        with ThreadPoolExecutor(workers) as ex:
            res = dict(ex.map(one, units))
    else:
        for u in units:
            res[u] = run_unit(be, u, st, framings, others, max_rounds, refine)
            state_save(st, name)
    pend = [u for u, v in res.items() if v == "pending"]
    print(f"pending {len(pend)}: {pend}")
    status()


def status():
    for b in R2_BACKENDS:
        st = state_load(b)
        if st:
            print(f"== {b}")
            _status(st)


def _status(st):
    acc = [u for u, v in st.items() if v.get("best") and v["best"]["score"].get("accepted")]
    for u, v in st.items():
        b = v.get("best")
        if b:
            s = b["score"]
            print(f"unit {u}: rounds {len(v['rounds'])} {'ACCEPTED' if s.get('accepted') else '':8s} "
                  f"rho {s['rho_all']:+.2f}/{s['rho_regime']:+.2f} au {s['auroc_all']:.2f} c {s['contrast_sign']:.2f}  {b['name']}")
        else:
            print(f"unit {u}: rounds {len(v['rounds'])} (no scored hypothesis)")
    print(f"accepted {len(acc)}: {acc}")


# --------------------------------------------------------------------------- measure (E0 vs round 2)

def vocab_from(states):
    """Best accepted hypothesis per unit over the given naming states (re-scored)."""
    voc, pref = {}, NM.preferred_backends()
    for b in states:
        st = NM.load_state(b)
        for u, v in st.items():
            h = v.get("best")
            if h and h.get("score", {}).get("accepted"):
                if pref.get(int(u)) == b:
                    voc[int(u)] = dict(h, backend=b, preferred=True)
                elif not voc.get(int(u), {}).get("preferred") and (
                        int(u) not in voc or h["score"]["a2_score"] > voc[int(u)]["score"]["a2_score"]):
                    voc[int(u)] = dict(h, backend=b)
    return voc


def packet_stats(eng, A, decisions, voc, window=6):
    """Per analysed mistake, the packet's mechanism channel under vocabulary `voc`:
    named reasons (top-`window` units with a name, |pp| >= 0.3, program differs, <= 3),
    unnamed share of the top-window |attribution|, named sufficiency."""
    from explain.attribution import after, recover_with_units
    rowsA, rowsB = [], []
    for a in A:
        d = decisions[a["gidx"]]
        rowsA.append(Pos.from_board(after(d, a["played_idx"]), d["mover"]).to_row())
        rowsB.append(Pos.from_board(after(d, a["best_idx"]), d["mover"]).to_row())
    cA, cB = Ctx(np.stack(rowsA)), Ctx(np.stack(rowsB))
    vals = {u: (run_scalar(h["program"], cA), run_scalar(h["program"], cB)) for u, h in voc.items()}
    out = []
    for k, a in enumerate(A):
        att = a["attr"]
        order = np.argsort(-np.abs(att))[:window]
        named, unnamed_abs, tot = [], 0.0, 0.0
        for u in order:
            u = int(u)
            pp = float(att[u] * 100)
            tot += abs(pp)
            if u in voc and len(named) < 3 and abs(pp) >= 0.3 and abs(vals[u][0][k] - vals[u][1][k]) > 1e-6:
                named.append(u)
            elif u not in voc or abs(vals[u][0][k] - vals[u][1][k]) <= 1e-6:
                unnamed_abs += abs(pp)
        suf = recover_with_units(eng, a["hA"], a["hB"], named)[0] if named else 0.0
        out.append({"n_named": len(named), "unnamed_share": unnamed_abs / tot if tot > 0 else 0.0,
                    "named_suf": suf, "named_share_attr": float(sum(att[u] for u in named) / max(a["gap_static"], 1e-9)) if named else 0.0})
    return out


def _summ(st):
    suf = np.array([s["named_suf"] for s in st])
    return {"n": len(st), "mean_unnamed_share": float(np.mean([s["unnamed_share"] for s in st])),
            "median_unnamed_share": float(np.median([s["unnamed_share"] for s in st])),
            "with_named_reason": float(np.mean([s["n_named"] > 0 for s in st])),
            "named_reasons_mean": float(np.mean([s["n_named"] for s in st])),
            "named_sufficiency_median": float(np.median(suf)),
            "named_within_70_130": float(np.mean((suf >= 0.7) & (suf <= 1.3))),
            "named_share_of_attr_median": float(np.median([s["named_share_attr"] for s in st]))}


def measure():
    from explain.dataset import load_all
    from explain.analyze import load_analysis
    from explain.consequence import load_rollouts
    from explain.report import naming_summary
    eng = Engine()
    decisions, _ = load_all()
    A = load_analysis()
    split = 0 if (V.FEVGA or V.STD or V.PORTES) else E0_SPLIT   # no E0 sample: everything is "new"
    A_e0 = [a for a in A if a["gidx"] < split]
    res = {"n_analysed": len(A), "n_analysed_e0_sample": len(A_e0)}
    v_e0 = vocab_from(["e0_claude", "e0_deepseek"])
    v_r2 = vocab_from(["e0_claude", "e0_deepseek", *R2_BACKENDS])
    res["vocab"] = {"e0_rescored": sorted(v_e0), "round2": sorted(v_r2),
                    "winning_backend": {u: h["backend"] for u, h in sorted(v_r2.items())}}
    sts = {b: NM.load_state(b) for b in R2_BACKENDS}
    with open(out_path("naming", "meta_r2.json")) as f:
        meta = json.load(f)
    def accepted_by(b, u):
        h = sts[b].get(str(u), {}).get("best")
        return bool(h and h["score"].get("accepted"))
    def acc(units, bs=R2_BACKENDS):
        return [u for u in units if any(accepted_by(b, u) for b in bs)]
    def unit_info(b, u):
        v = sts[b][u]
        h = v.get("best")
        return ({k: (h["score"].get(k) if h else None) for k in ("rho_all", "rho_regime", "auroc_all", "contrast_sign", "accepted")}
                | {"name": h["name"] if h else None, "rounds": len(v["rounds"]),
                   "accepted_in_round": next((i + 1 for i, rd in enumerate(v["rounds"])
                                              if any(x.get("score", {}).get("accepted") for x in rd["hypotheses"])), None),
                   "accepted_framings": sorted({x["framing"] for rd in v["rounds"] for x in rd["hypotheses"]
                                                if x.get("score", {}).get("accepted")})})
    units = meta["retry"] + meta["new"]
    res["naming"] = {"retry_accepted": acc(meta["retry"]), "new_accepted": acc(meta["new"]),
                     "accepted_by_backend": {b: acc(units, (b,)) for b in R2_BACKENDS},
                     "accepted_only_by": {b: [u for u in acc(units, (b,)) if not any(accepted_by(o, u) for o in R2_BACKENDS if o != b)]
                                          for b in R2_BACKENDS},
                     "e0_accepted_still_accepted_on_r2_data": sorted(u for u in E0_ACCEPTED if u in v_e0),
                     "per_unit": {b: {u: unit_info(b, u) for u in sts[b]} for b in R2_BACKENDS},
                     "calls": {b: sum(len(v.get("calls", [])) for v in sts[b].values()) for b in R2_BACKENDS},
                     "deepseek_cost_usd_upper_bound": sum(c.get("cost_usd", 0) or 0 for v in sts["deepseek_r2"].values()
                                                          for c in v.get("calls", []))}
    best_any = {}
    for b in ("e0_claude", "e0_deepseek", *R2_BACKENDS):
        for u, v in NM.load_state(b).items():
            if v.get("best") and "error" not in v["best"]["score"]:
                best_any[int(u)] = max(best_any.get(int(u), 0), v["best"]["score"]["a2_score"])
    res["A2"] = {"top20_units_rho_ge_0.7": sum(1 for u in E0_TOP20 if best_any.get(u, 0) >= 0.7),
                 "units21_40_rho_ge_0.7": sum(1 for u in meta["new"] if best_any.get(u, 0) >= 0.7),
                 "top20_accepted": sum(1 for u in E0_TOP20 if u in v_r2), "units21_40_accepted": sum(1 for u in meta["new"] if u in v_r2)}
    k70 = np.array([a["k70"] if a["k70"] is not None else 99 for a in A])
    k70e = np.array([a["k70"] if a["k70"] is not None else 99 for a in A_e0])
    res["A1"] = {"all": float(np.mean(k70 <= 3)), "e0_sample": float(np.mean(k70e <= 3)), "target": 0.65}
    # A5 faithfulness, as in report.py: top-3 units vs a linear smart-feature model (70-130% of the gap)
    Ag = [a for a in A if abs(a["gap_static"]) > 1e-6]
    dS = np.stack([a["smartB"] - a["smartA"] for a in Ag])
    gap = np.array([a["gap_static"] for a in Ag])
    coef, *_ = np.linalg.lstsq(dS, gap, rcond=None)
    res["A5_mechanical"] = {"trivial_linear_within_70_130": float(np.mean(((dS @ coef) / gap >= 0.7) & ((dS @ coef) / gap <= 1.3))),
                            "ours_top3_units_within_70_130": float(np.mean([0.7 <= a["recovered"][3] <= 1.3 for a in Ag]))}
    res["packets_all_mistakes"] = {"e0_vocab": _summ(packet_stats(eng, A, decisions, v_e0)),
                                   "r2_vocab": _summ(packet_stats(eng, A, decisions, v_r2))}
    R = load_rollouts()
    new = {g: r for g, r in R.items() if g >= split}
    def a3(RR):
        hits, stab = [], []
        for r in RR.values():
            hits.append(any(s["sig"] and abs(s["shift"]) >= 0.10 for s in r["shifts"]))
            tops = [sorted(h, key=lambda s: s["p"])[0]["event"] if h else None for h in r["half"]]
            stab.append(tops[0] == tops[1])
        return {"n": len(RR), "value": float(np.mean(hits)) if hits else None, "top_event_stable": float(np.mean(stab)) if stab else None}
    res["A3"] = {"e0_decisions": a3({g: r for g, r in R.items() if g < split}), "new_decisions": a3(new)}
    # narration on the E0 packets (same 30 decisions)
    pk_path = out_path("narration", "packets.json")
    if os.path.exists(pk_path):
        from explain.narrate import check, template_narration
        packets = json.load(open(pk_path))
        glossary = sorted({r["name"] for p in packets for r in p["reasons"]})
        tchk = [check(template_narration(p), p, glossary) for p in packets]
        res["narration"] = {"template_claims_ok": sum(c["n_ok"] for c in tchk) / max(sum(c["n_claims"] for c in tchk), 1)}
        for b in ("claude_r2",):
            p = out_path("narration", f"narr_{b}.json")
            if os.path.exists(p):
                d = json.load(open(p))
                first = [v["attempts"][0] for v in d.values() if v.get("attempts")]
                final = [v["attempts"][-1] for v in d.values() if v.get("attempts")]
                rate = lambda xs: sum(x["check"].get("n_ok", 0) for x in xs) / max(sum(x["check"].get("n_claims", 0) for x in xs), 1)
                res["narration"][b] = {"claim_pass_first": rate(first), "claim_pass_after_regen": rate(final),
                                       "packets_ok_final": sum(x["check"]["ok"] for x in final), "n": len(d),
                                       "fell_back": sum(1 for v in d.values() if v.get("fell_back_to_template"))}
        res["packets_30"] = {"with_named_reason": sum(1 for p in packets if p["reasons"]),
                             "named_reasons_mean": float(np.mean([len(p["reasons"]) for p in packets])),
                             "named_sufficiency_median": float(np.median([p["faithfulness"]["named_sufficiency"] for p in packets])),
                             "unnamed_pp_median_abs": float(np.median([abs(p["unnamed_factors_pp"]) for p in packets]))}
        for jn in ("judge_hard.json",):
            jp = out_path("narration", jn)
            if os.path.exists(jp):
                J = json.load(open(jp))
                rates = defaultdict(list)
                for k, v in J.items():
                    rates[k.split(":")[0]].append(v["hit"])
                res[jn[:-5]] = {s: {"rate": float(np.mean(v)), "n": len(v)} for s, v in rates.items()}
    res["naming_summary_r2"] = {k: v for k, v in naming_summary_states(list(R2_BACKENDS)).items()}
    res["variant"] = V.NAME
    os.makedirs(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "docs", "explainer-e0"), exist_ok=True)
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "docs", "explainer-e0",
                        f"results{V.SUFFIX}.json" if V.SUFFIX else "results_r2.json")
    with open(path, "w") as f:
        json.dump(res, f, indent=1, default=float)
    print(json.dumps({k: v for k, v in res.items() if k not in ("naming",)}, indent=1, default=float))


def naming_summary_states(states):
    out = {}
    for b in states:
        st = NM.load_state(b)
        calls = [c for v in st.values() for c in v.get("calls", [])]
        hyps = [h for v in st.values() for rd in v["rounds"] for h in rd["hypotheses"]]
        out[b] = {"units": len(st), "calls": len(calls), "hypotheses": len(hyps),
                  "program_errors": sum(1 for h in hyps if "error" in h.get("score", {})),
                  "parse_failures": sum(1 for v in st.values() for rd in v["rounds"] for F in rd.get("framings", {}).values() if "parse_error" in F),
                  "tokens_in_est": int(sum(c.get("tokens_in", 0) or 0 for c in calls)),
                  "tokens_out_est": int(sum(c.get("tokens_out", 0) or 0 for c in calls))}
    return out


def try_program(unit, path):
    """Score one hypothesis on the DEV split (discovery games, never the held-out games that
    decide acceptance): what an agent may iterate against. `path` holds a JSON hypothesis
    ({"program":…, "polarity":…}) or a bare program."""
    with open(path) as f:
        h = json.load(f)
    if not (isinstance(h, dict) and "program" in h):
        h = {"program": h, "polarity": "+"}
    sc = NM.scorer(unit, split=0)
    s = sc.score(h["program"], h.get("polarity", "+"))
    if "error" in s:
        print(f"PROGRAM ERROR: {s['error']}")
        return
    vals = s.pop("_values")
    ok = (max(s["rho_all"], s["rho_regime"]) >= 0.7 or max(s["auroc_all"], s["auroc_regime"]) >= 0.85) and s["contrast_sign"] >= 0.8
    print(f"DEV SPLIT ({s['n_heldout']} positions, {s['n_pairs']} contrast pairs): rho overall {s['rho_all']:+.3f}, "
          f"in main regime {s['rho_regime']:+.3f}; AUROC {s['auroc_all']:.3f} (regime {s['auroc_regime']:.3f}); "
          f"contrast {s['contrast_sign']:.3f}; would pass: {ok}")
    cf = contrast_failures(sc, vals)
    if cf:
        print("CONTRAST FAILURES (unit higher on the first move; the program did not follow):")
        print("\n".join(cf[:3]))
    for c in sc.counterexamples(vals, k=1):
        print(f"- {c['kind']}: activation {c['activation']:.2f}, program {c['program']:.2f}\n{c['position']}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["prepare", "step", "status", "measure", "try"])
    ap.add_argument("--unit", type=int, default=0)
    ap.add_argument("--file", default="", help="try: JSON hypothesis or program to score on the dev split")
    ap.add_argument("--framings", default="ABC")
    ap.add_argument("--only", default="")
    ap.add_argument("--backend", default="claude")
    ap.add_argument("--max-rounds", type=int, default=MAX_ROUNDS)
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--refine", type=float, default=None, help="rho target: also re-name accepted units (Opus round)")
    a = ap.parse_args()
    if a.cmd == "prepare":
        prepare()
    elif a.cmd == "step":
        step(a.framings, [int(x) for x in a.only.split(",") if x], a.backend, a.max_rounds, a.workers, a.refine)
    elif a.cmd == "measure":
        measure()
    elif a.cmd == "try":
        try_program(a.unit, a.file)
    else:
        status()
