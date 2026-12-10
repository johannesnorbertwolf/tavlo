"""E0 steps 4-5 (engine side): unit selection, regimes, the naming dataset, evidence
files and hypothesis scoring.

- Decision-relevant L2 units: how often a unit is among a decision's top-3 |IG|
  attributions over the analysed mistake set.
- Naming dataset: sibling afterstates (all legal moves of a decision) from the
  self-play decisions, split by game into a discovery half (evidence) and a held-out
  half (scoring). Activations of L2 / L3 are computed once and cached.
- Regimes: the 8 most frequent L3 on/off patterns (+ "other").
- Evidence file per unit (4.1): strongest examples by regime, minimal contrast pairs,
  non-firing look-alikes, per-point profile, feature-bank correlates (raw and after
  removing the 18 smart features), forecast profile (M4), value role.
- `score_hypothesis`: rank correlation / AUROC on held-out positions (overall and in
  the unit's primary regime) + contrast sign agreement on held-out sibling pairs.
"""
from __future__ import annotations

import json
import os
import pickle
from collections import Counter
from typing import Dict, List, Optional

import numpy as np


def rankdata(a):
    """Average ranks (1-based), ties averaged -- numpy-only stand-in for scipy's."""
    a = np.asarray(a, dtype=np.float64)
    order = np.argsort(a, kind="mergesort")
    s = a[order]
    ranks = np.empty(len(a), np.float64)
    bounds = np.flatnonzero(np.diff(s)) + 1
    starts = np.r_[0, bounds]
    ends = np.r_[bounds, len(a)]
    for st, en in zip(starts, ends):
        ranks[order[st:en]] = (st + en + 1) / 2.0
    return ranks

from domain.constants import WHITE
from explain.core import Engine, Pos, out_path, board_from_state
from explain import variant as V
from explain.boardlang import Ctx, run_scalar, bank_matrix, ProgramError, to_text

N_UNITS = 20
MAX_POS = int(os.environ.get("EXPLAIN_MAX_POS", 60000))   # E0: 60k; round 2: 720k


# --------------------------------------------------------------------------- data

def layer_data(eng: Engine, rows: np.ndarray, movers: np.ndarray, chunk: int = 50000):
    """(l2, l3 on/off bits, value, smart features) for many rows, encoded in chunks."""
    l2s, l3s, vals, smart = [], [], [], []
    for i in range(0, len(rows), chunk):
        X = encode_rows(eng, rows[i:i + chunk], movers[i:i + chunk])
        l2s.append(eng.layer_acts(X, 2).astype(np.float32))
        l3s.append((eng.layer_acts(X, 3) > 0).astype(np.uint8))
        vals.append(eng.values(X).astype(np.float32))
        smart.append(X[:, -V.SMART_N:].astype(np.float32))
    return np.concatenate(l2s), np.concatenate(l3s), np.concatenate(vals), np.concatenate(smart)


def encode_rows(eng: Engine, rows: np.ndarray, movers: np.ndarray) -> np.ndarray:
    X = np.zeros((len(rows), eng.enc.input_size), np.float32)
    for k, (r, c) in enumerate(zip(rows, movers)):
        X[k] = eng.encode_after(Pos.from_row(r).to_board(int(c)), int(c))
    return X


def build_naming_data(eng: Engine, decisions, arrays, seed: int = 3):
    """Sibling afterstates, split by game. Cached to naming_data.npz."""
    path = out_path("naming", "naming_data.npz")
    if os.path.exists(path):
        z = np.load(path, allow_pickle=True)
        return {k: z[k] for k in z}
    rng = np.random.default_rng(seed)
    sib_dec = arrays["sib_dec"]
    dec_ids = np.unique(sib_dec)
    rng.shuffle(dec_ids)
    # cap the number of rows by sampling whole decisions (keeps sibling contrast pairs)
    keep, n = [], 0
    counts = Counter(sib_dec.tolist())
    for d in dec_ids:
        keep.append(d)
        n += counts[d]
        if n >= MAX_POS:
            break
    mask = np.isin(sib_dec, np.array(keep))
    rows = arrays["sib_rows"][mask]
    dec = sib_dec[mask]
    mv = arrays["sib_move"][mask]
    movers = np.array([decisions[d]["mover"] for d in dec], np.int8)
    game_key = np.array([hash((decisions[d]["part"], decisions[d]["game"])) % 2 for d in dec], np.int8)
    # drop terminal positions (win already) -- the net never sees them
    ctx = Ctx(rows)
    ok = (ctx.me_off < 15) & (ctx.op_trap[:, 23] == 0) & (ctx.me_trap[:, 23] == 0)
    ok &= ~((ctx.op_trap[:, 0] > 0))   # you pinned their start checker = you won
    rows, dec, mv, movers, game_key = rows[ok], dec[ok], mv[ok], movers[ok], game_key[ok]
    l2, l3, val, smart = layer_data(eng, rows, movers)
    data = {"rows": rows, "dec": dec, "move": mv, "mover": movers, "heldout": game_key,
            "l2": l2, "l3": l3, "value": val, "smart": smart}
    np.savez_compressed(path, **data)
    return data


def regimes(l3_bits: np.ndarray, k: int = 8):
    """Top-k L3 on/off patterns -> regime id per position (k = other)."""
    keys = [bytes(r) for r in l3_bits]
    top = [p for p, _ in Counter(keys).most_common(k)]
    lut = {p: i for i, p in enumerate(top)}
    return np.array([lut.get(kk, k) for kk in keys], np.int16), top


def unit_relevance(analysis) -> List[dict]:
    top3 = Counter()
    mass = np.zeros(128)
    for a in analysis:
        att = a["attr"]
        o = np.argsort(-np.abs(att))[:3]
        for u in o:
            top3[int(u)] += 1
        mass += np.abs(att) / max(abs(a["gap_static"]), 1e-6)
    ranked = sorted(range(128), key=lambda u: -top3[u])
    n = len(analysis)
    return [{"unit": u, "top3_share": top3[u] / n, "rel_mass": float(mass[u] / n)} for u in ranked if top3[u] > 0]


# --------------------------------------------------------------------------- metrics

def auroc(y: np.ndarray, s: np.ndarray) -> float:
    y = y.astype(bool)
    n1, n0 = y.sum(), (~y).sum()
    if n1 == 0 or n0 == 0:
        return 0.5
    r = rankdata(s)
    return float((r[y].sum() - n1 * (n1 + 1) / 2) / (n1 * n0))


def _rho(a, b):
    if np.std(a) < 1e-9 or np.std(b) < 1e-9:
        return 0.0
    r = np.corrcoef(rankdata(a), rankdata(b))[0, 1]
    return 0.0 if np.isnan(r) else float(r)


class UnitScorer:
    """Scores programs against one L2 unit on held-out positions."""

    def __init__(self, data, unit: int, regime_ids: np.ndarray, primary_regime: int, ctx_cache: dict,
                 split: int = 1):
        """split 1 = the held-out games (acceptance); 0 = the discovery games (the dev split an
        agent may test against, see `round2 try`)."""
        self.unit = unit
        ho = data["heldout"] == split
        self.idx = np.where(ho)[0]
        self.act = data["l2"][self.idx, unit]
        self.reg = regime_ids[self.idx]
        self.primary = primary_regime
        self.dec = data["dec"][self.idx]
        self.rows = data["rows"][self.idx]
        ck = "ctx" if split == 1 else f"ctx_{split}"
        if ck not in ctx_cache:
            ctx_cache[ck] = Ctx(self.rows)
        self.ctx = ctx_cache[ck]
        # contrast pairs: siblings of one decision, max and min activation (if they differ)
        pairs = []
        order = np.argsort(self.dec, kind="stable")
        dsorted = self.dec[order]
        bounds = np.flatnonzero(np.diff(dsorted)) + 1
        for grp in np.split(order, bounds):
            if len(grp) < 2:
                continue
            a = self.act[grp]
            hi, lo = grp[int(np.argmax(a))], grp[int(np.argmin(a))]
            if a.max() - a.min() > 0.05 * (self.act.max() + 1e-9):
                pairs.append((hi, lo, a.max() - a.min()))
        pairs.sort(key=lambda t: -t[2])
        self.pairs = pairs[: max(200, len(pairs) // 3)]

    def score(self, program, polarity: str = "+") -> dict:
        try:
            v = run_scalar(program, self.ctx)
        except ProgramError as e:
            return {"error": str(e)}
        except Exception as e:  # malformed params etc.
            return {"error": f"{type(e).__name__}: {e}"}
        sgn = -1.0 if str(polarity).strip().startswith("-") else 1.0
        vs = sgn * v
        fire = self.act > 1e-6
        rho_all = _rho(vs, self.act)
        m = self.reg == self.primary
        rho_reg = _rho(vs[m], self.act[m]) if m.sum() > 50 else 0.0
        au_all = auroc(fire, vs)
        au_reg = auroc(fire[m], vs[m]) if m.sum() > 50 else 0.5
        agree = []
        for hi, lo, _ in self.pairs:
            d = vs[hi] - vs[lo]
            agree.append(1.0 if d > 1e-9 else 0.0)
        contrast = float(np.mean(agree)) if agree else 0.0
        fid = max(rho_all, rho_reg)
        accepted = (max(rho_all, rho_reg) >= 0.7 or max(au_all, au_reg) >= 0.85) and contrast >= 0.8
        return {"rho_all": rho_all, "rho_regime": rho_reg, "auroc_all": au_all, "auroc_regime": au_reg,
                "contrast_sign": contrast, "fidelity": fid, "accepted": bool(accepted),
                "a2_score": max(rho_all, rho_reg), "n_heldout": int(len(self.act)), "n_regime": int(m.sum()),
                "n_pairs": len(self.pairs), "_values": vs}

    def counterexamples(self, values: np.ndarray, k: int = 4) -> List[dict]:
        ra = rankdata(self.act) / len(self.act)
        rv = rankdata(values) / len(values)
        diff = ra - rv
        out = []
        for kind, idxs in (("unit HIGH but program LOW", np.argsort(-diff)[:k]),
                           ("program HIGH but unit LOW", np.argsort(diff)[:k])):
            for i in idxs:
                out.append({"kind": kind, "activation": float(self.act[i]), "program": float(values[i]),
                            "position": Pos.from_row(self.rows[i]).render()})
        return out


# --------------------------------------------------------------------------- evidence

def _fmt_pos(row) -> str:
    return Pos.from_row(row).render()


def build_evidence(eng: Engine, data, decisions, arrays, analysis, unit: int, reg_ids, reg_desc,
                   bank_names, bank_disc, rel: dict, forecast: dict) -> dict:
    disc = np.where(data["heldout"] == 0)[0]
    act = data["l2"][disc, unit]
    rows = data["rows"][disc]
    reg = reg_ids[disc]
    fire = act > 1e-6
    ev = {"unit": unit, "fires_on": float(fire.mean()), "act_max": float(act.max()),
          "act_p90_when_firing": float(np.percentile(act[fire], 90)) if fire.any() else 0.0}
    # regime mass
    mass = {int(r): float(act[reg == r].sum()) for r in np.unique(reg)}
    tot = sum(mass.values()) + 1e-9
    ev["regimes"] = sorted([{"regime": r, "share_of_activation": m / tot, "fires_in_regime": float(fire[reg == r].mean()),
                             "regime_desc": reg_desc.get(r, "other")} for r, m in mass.items()],
                           key=lambda x: -x["share_of_activation"])[:4]
    ev["primary_regime"] = ev["regimes"][0]["regime"]
    # strongest examples, diversified across decisions, grouped by regime
    order = np.argsort(-act)
    seen, top = set(), []
    for i in order:
        dd = int(data["dec"][disc[i]])
        if dd in seen:
            continue
        seen.add(dd)
        top.append(i)
        if len(top) >= 12:
            break
    ev["top_examples"] = [{"activation": round(float(act[i]), 3), "regime": int(reg[i]), "position": _fmt_pos(rows[i])}
                          for i in sorted(top, key=lambda i: reg[i])]
    # minimal contrast pairs: siblings with a big activation change and a small board change
    dec = data["dec"][disc]
    pairs = []
    o2 = np.argsort(dec, kind="stable")
    bounds = np.flatnonzero(np.diff(dec[o2])) + 1
    for grp in np.split(o2, bounds):
        if len(grp) < 2:
            continue
        a = act[grp]
        if a.max() - a.min() < 0.1 * (act.max() + 1e-9):
            continue
        R = rows[grp].astype(np.int16)
        for x in range(len(grp)):
            for y in range(len(grp)):
                if a[x] - a[y] < 0.1 * act.max():
                    continue
                bd = int(np.abs(R[x, :96] - R[y, :96]).sum())
                pairs.append(((a[x] - a[y]) / max(bd, 1), grp[x], grp[y], bd))
    pairs.sort(key=lambda t: -t[0])
    cps, used = [], set()
    for sc, x, y, bd in pairs:
        dd = int(dec[x])
        if dd in used:
            continue
        used.add(dd)
        D = decisions[int(data["dec"][disc[x]])]
        cps.append({"before_move": Pos.from_row(np.array(D["pos_before"], np.int8)).render(),
                    "roll": f"{max(D['roll'])}{min(D['roll'])}",
                    "move_HIGH": D["notation"][int(data["move"][disc[x]])], "act_HIGH": round(float(act[x]), 3),
                    "move_LOW": D["notation"][int(data["move"][disc[y]])], "act_LOW": round(float(act[y]), 3)})
        if len(cps) >= 8:
            break
    ev["contrast_pairs"] = cps
    # look-alikes that do not fire: nearest (bank space) non-firing positions to the top examples
    B = bank_disc
    Bz = (B - B.mean(0)) / (B.std(0) + 1e-6)
    nf = np.where(~fire)[0]
    looks = []
    if len(nf):
        for i in top[:6]:
            dist = np.abs(Bz[nf] - Bz[i]).sum(1)
            j = nf[int(np.argmin(dist))]
            looks.append({"activation": 0.0, "position": _fmt_pos(rows[j])})
    ev["non_firing_lookalikes"] = looks
    # per-point profile: correlation of activation with your / opp checkers on each point
    C = Ctx(rows)
    prof = []
    for name, F in (("your checkers", C.me_n + C.me_trap), ("opp checkers", C.op_n + C.op_trap)):
        cors = [(_rho(F[:, p], act) if F[:, p].std() > 0 else 0.0) for p in range(24)]
        prof.append(name + ": " + " ".join(f"{p + 1}:{c:+.2f}" for p, c in enumerate(cors) if abs(c) >= 0.15))
    ev["point_profile"] = prof
    # bank correlates, raw and after removing the smart features (linear)
    S = data["smart"][disc]
    S1 = np.c_[S, np.ones(len(S))]
    coef, *_ = np.linalg.lstsq(S1, act, rcond=None)
    resid = act - S1 @ coef
    ev["smart_feature_r2"] = float(1 - resid.var() / (act.var() + 1e-12))
    raw = [(n, _rho(B[:, k], act)) for k, n in enumerate(bank_names)]
    res = [(n, _rho(B[:, k], resid)) for k, n in enumerate(bank_names)]
    ev["bank_correlates"] = [f"{n} {r:+.2f}" for n, r in sorted(raw, key=lambda t: -abs(t[1]))[:10]]
    ev["bank_correlates_beyond_smart"] = [f"{n} {r:+.2f}" for n, r in sorted(res, key=lambda t: -abs(t[1]))[:8]]
    ev["forecast"] = forecast.get(unit, [])
    ev["value_role"] = rel
    return ev


def forecast_profiles(eng: Engine, decisions, arrays, units: List[int]) -> Dict[int, List[str]]:
    """M4 light: partial correlation of unit activation with future events (self-play
    futures of the played afterstates), controlling for the position value."""
    from explain.play import EVENT_NAMES
    rows, dec, ev = arrays["traj_rows"], arrays["traj_dec"], arrays["traj_events"]
    if len(rows) > 30000:
        sel = np.random.default_rng(0).choice(len(rows), 30000, replace=False)
        rows, dec, ev = rows[sel], dec[sel], ev[sel]
    movers = np.array([decisions[d]["mover"] for d in dec])
    X = encode_rows(eng, rows, movers)
    l2 = eng.layer_acts(X, 2)
    val = eng.values(X)
    out = {}
    V = np.c_[val, np.ones(len(val))]
    evf = ev.astype(np.float32)
    ev_res = evf - V @ np.linalg.lstsq(V, evf, rcond=None)[0]
    for u in units:
        a = l2[:, u]
        a_res = a - V @ np.linalg.lstsq(V, a, rcond=None)[0]
        if a_res.std() < 1e-9:
            out[u] = []
            continue
        cors = []
        for e in range(ev.shape[1]):
            if ev_res[:, e].std() < 1e-6:
                continue
            c = float(np.corrcoef(a_res, ev_res[:, e])[0, 1])
            base = float(evf[:, e].mean())
            hi = float(evf[a > np.percentile(a, 90), e].mean()) if (a > np.percentile(a, 90)).any() else base
            cors.append((abs(c), f"{EVENT_NAMES[e]}: partial r={c:+.2f}, base rate {base:.2f}, in top-10% activation {hi:.2f}"))
        out[u] = [s for _, s in sorted(cors, reverse=True)[:8]]
    return out


def evidence_text(ev: dict, compact: bool = False) -> str:
    """Render an evidence file for a language model."""
    L = [f"L2 UNIT {ev['unit']}: fires on {ev['fires_on']:.0%} of positions; max activation {ev['act_max']:.2f}.",
         f"Value role: {json.dumps(ev['value_role'])}",
         "Regimes where it is active (share of its total activation): " +
         "; ".join(f"R{r['regime']} {r['share_of_activation']:.0%} (fires in {r['fires_in_regime']:.0%} of R{r['regime']}: {r['regime_desc']})" for r in ev["regimes"]),
         f"Linear R^2 from the {V.SMART_N} standard features of the encoder (pips, held points, prime, ...): {ev['smart_feature_r2']:.2f}",
         "Strongest correlates in the feature bank: " + ", ".join(ev["bank_correlates"][:8 if not compact else 5]),
         "Correlates AFTER removing the standard features: " + ", ".join(ev["bank_correlates_beyond_smart"][:6 if not compact else 4]),
         "Per-point profile (rank correlation with checker counts on each point, |r|>=0.15):"] + ["  " + p for p in ev["point_profile"]]
    if ev["forecast"]:
        L.append("Forecast profile (what high activation predicts in the next 2-16 plies of self-play, value held fixed):")
        L += ["  " + f for f in ev["forecast"][: (8 if not compact else 4)]]
    n_top = 8 if not compact else 3
    L.append(f"STRONGEST EXAMPLES (position right after YOUR move; opponent to roll):")
    for e in ev["top_examples"][:n_top]:
        L.append(f"- act {e['activation']} [R{e['regime']}]\n{e['position']}")
    n_cp = 6 if not compact else 2
    L.append("MINIMAL CONTRAST PAIRS (same position and roll, two different moves by YOU):")
    for c in ev["contrast_pairs"][:n_cp]:
        L.append(f"- before your move:\n{c['before_move']}\n  roll {c['roll']}: move {c['move_HIGH']} -> act {c['act_HIGH']}; "
                 f"move {c['move_LOW']} -> act {c['act_LOW']}")
    if not compact:
        L.append("SIMILAR POSITIONS WHERE IT DOES NOT FIRE:")
        for e in ev["non_firing_lookalikes"][:4]:
            L.append(f"- {e['position']}")
    return "\n".join(L)
