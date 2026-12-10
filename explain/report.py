"""E0 go/no-go (A1-A5) and per-backend comparison -> docs/explainer-e0/results.json and
docs/explainer-e0/explanations.md (the 30 example explanations per backend).

    python -m explain.report rescore   # re-score every stored hypothesis with the final evaluator
    python -m explain.report           # compute everything and write the files
"""
from __future__ import annotations

import json
import os
import sys

import numpy as np

from explain.core import out_path, ROOT

DOCS = os.path.join(ROOT, "docs", "explainer-e0")
BACKENDS = ("claude", "deepseek", "apple")


def rescore(backends=None):
    from explain.naming import load_state, save_state, scorer
    from explain.boardlang import size
    from explain.llm import extract_json
    from explain.narrate import state_names
    for b in (backends or state_names()):
        st = load_state(b)
        for u, v in st.items():
            sc = scorer(int(u))
            best = None
            for rd in v["rounds"]:
                if rd.get("parse_error") and rd.get("raw") and not rd["hypotheses"]:
                    # re-parse with the final (string-aware) JSON extractor
                    try:
                        obj = extract_json(rd["raw"])
                        hyps = obj.get("hypotheses", []) if isinstance(obj, dict) else obj
                        if not hyps and isinstance(obj, dict) and "program" in obj:
                            hyps = [obj]
                        hyps = [h for h in (hyps if isinstance(hyps, list) else [hyps]) if isinstance(h, dict)]
                        if hyps:
                            rd["hypotheses"] = hyps[:3]
                            rd["reparsed"] = True
                            rd.pop("parse_error", None)
                    except Exception:  # noqa: BLE001
                        pass
                for h in rd["hypotheses"]:
                    s = sc.score(h.get("program"), h.get("polarity", "+"))
                    s.pop("_values", None)
                    if "error" not in s:
                        s["program_size"] = size(h["program"])
                    h["score"] = s
                    if "error" not in s:
                        k = (s["accepted"], s["a2_score"])
                        if best is None or k > best[0]:
                            best = (k, h)
            v["best"] = best[1] if best else None
        save_state(b, st)
        print("rescored", b)


def naming_summary():
    from explain.naming import load_state
    with open(out_path("naming", "meta.json")) as f:
        units = json.load(f)["units"]
    out = {}
    for b in BACKENDS:
        st = load_state(b)
        if not st:
            continue
        rows = []
        calls = []
        n_hyp = n_err = n_parse = 0
        for u in units:
            v = st.get(str(u))
            if not v:
                continue
            calls += v.get("calls", [])
            for rd in v["rounds"]:
                if rd.get("parse_error"):
                    n_parse += 1
                for h in rd["hypotheses"]:
                    n_hyp += 1
                    n_err += "error" in h.get("score", {})
            h = v.get("best")
            s = h["score"] if h else {}
            rows.append({"unit": u, "name": h.get("name") if h else None, "summary": h.get("summary") if h else None,
                         "accepted": bool(s.get("accepted")), "a2_score": s.get("a2_score", 0.0),
                         "rho_all": s.get("rho_all"), "rho_regime": s.get("rho_regime"), "auroc_all": s.get("auroc_all"),
                         "contrast_sign": s.get("contrast_sign"), "rounds": len(v["rounds"]),
                         "accepted_in_round": next((i + 1 for i, rd in enumerate(v["rounds"])
                                                    if any(hh.get("score", {}).get("accepted") for hh in rd["hypotheses"])), None),
                         "program": h.get("program") if h else None})
        secs = [c.get("seconds") for c in calls if c.get("seconds")]
        out[b] = {"units": rows, "n_units": len(rows),
                  "accepted": sum(r["accepted"] for r in rows),
                  "a2_units_ge_0.7": sum((r["a2_score"] or 0) >= 0.7 for r in rows),
                  "mean_best_fidelity": float(np.mean([r["a2_score"] or 0 for r in rows])) if rows else 0,
                  "median_contrast": float(np.median([r["contrast_sign"] or 0 for r in rows])) if rows else 0,
                  "n_calls": len(calls), "n_hypotheses": n_hyp, "program_errors": n_err, "parse_failures": n_parse,
                  "tokens_in": int(sum(c.get("tokens_in", 0) or 0 for c in calls)),
                  "tokens_out": int(sum(c.get("tokens_out", 0) or 0 for c in calls)),
                  "cost_usd": float(sum(c.get("cost_usd", 0) or 0 for c in calls)),
                  "seconds_total": float(sum(secs)) if secs else None,
                  "seconds_per_call": float(np.mean(secs)) if secs else None}
    return out


def main():
    from explain.analyze import load_analysis
    from explain.consequence import load_rollouts
    res = {}
    A = load_analysis()
    k70 = np.array([a["k70"] if a["k70"] is not None else 99 for a in A])
    same_sign = np.mean([np.sign(a["gap_static"]) == np.sign(a["gap2"]) for a in A])
    res["dataset"] = {"analysed_mistakes": len(A), "static_gap_same_sign_as_2ply": float(same_sign),
                      "median_gap2_pp": float(np.median([a["gap2"] for a in A]) * 100),
                      "sources": {s: sum(1 for a in A if a["source"].startswith(s)) for s in ("played", "v11_1ply", "near_miss")}}
    res["A1"] = {"value": float(np.mean(k70 <= 3)), "target": 0.65, "pass": bool(np.mean(k70 <= 3) >= 0.65),
                 "median_k70": float(np.median(k70)), "top3_recovered_median": float(np.median([a["recovered"][3] for a in A])),
                 "gross_over_net_median": float(np.median([a["gross_over_net"] for a in A]))}
    conf = [a for a in A if a["gap_static"] >= 0.02 and np.sign(a["gap_static"]) == np.sign(a["gap2"])]
    res["A1"]["subset_static_gap_ge_2pp_same_sign"] = {
        "n": len(conf), "value": float(np.mean([(a["k70"] or 99) <= 3 for a in conf])) if conf else 0.0}
    for lo, hi in ((0.03, 0.05), (0.05, 0.10), (0.10, 0.16)):
        sub = [a for a in A if lo <= a["gap2"] < hi]
        res["A1"][f"by_gap2_{int(lo * 100)}_{int(hi * 100)}pp"] = float(np.mean([(a["k70"] or 99) <= 3 for a in sub])) if sub else None
    # other channels (descriptive)
    seg_ok = [a for a in A if a["segments"].get("segments")]
    res["channels"] = {
        "edits_closing_70pct": float(np.mean([a["edits"]["best"] is not None for a in A])),
        "segments_available": len(seg_ok) / len(A),
        "segments_single_part_explains_70pct": float(np.mean([max(abs(s["pp"]) for s in a["segments"]["segments"]) / 100 >= 0.7 * abs(a["vB"] - a["vA"])
                                                              for a in seg_ok])) if seg_ok else 0,
        "roll_channel_share_ge_30pct": float(np.mean([abs(a["gap2"] - a["gap_static"]) >= 0.3 * abs(a["gap2"]) for a in A])),
        "rolls_with_pin_difference": float(np.mean([a["rolls"]["groups"]["pins_your_checker_on"]["played"] != a["rolls"]["groups"]["pins_your_checker_on"]["best"] for a in A])),
    }
    R = load_rollouts()
    hits, stab, nsig = [], [], []
    for gi, r in R.items():
        sig = [s for s in r["shifts"] if s["sig"] and abs(s["shift"]) >= 0.10]
        hits.append(bool(sig))
        nsig.append(sum(1 for s in r["shifts"] if s["sig"]))
        tops = []
        for half in r["half"]:
            hs = sorted(half, key=lambda s: s["p"])
            tops.append(hs[0]["event"] if hs else None)
        full_top = sorted(r["shifts"], key=lambda s: s["p"])[0]["event"]
        stab.append(tops[0] == tops[1])
    res["A3"] = {"value": float(np.mean(hits)), "target": 0.6, "pass": bool(np.mean(hits) >= 0.6), "n_decisions": len(R),
                 "median_significant_events": float(np.median(nsig)), "top_event_same_on_both_halves": float(np.mean(stab))}
    nam = naming_summary()
    res["naming"] = nam
    best_any = {}
    for b, v in nam.items():
        for r in v["units"]:
            best_any[r["unit"]] = max(best_any.get(r["unit"], 0), r["a2_score"] or 0)
    res["A2"] = {"per_backend_units_ge_0.7": {b: v["a2_units_ge_0.7"] for b, v in nam.items()},
                 "per_backend_accepted": {b: v["accepted"] for b, v in nam.items()},
                 "pooled_units_ge_0.7": sum(1 for x in best_any.values() if x >= 0.7), "target": 8}
    res["A2"]["pass"] = res["A2"]["pooled_units_ge_0.7"] >= 8
    # narration
    pk_path = out_path("narration", "packets.json")
    if os.path.exists(pk_path):
        packets = json.load(open(pk_path))
        from explain.narrate import check, template_narration
        glossary = sorted({r["name"] for p in packets for r in p["reasons"]})
        tchk = [check(template_narration(p), p, glossary) for p in packets]
        narr = {"template": {"claims": sum(c["n_claims"] for c in tchk), "claims_ok": sum(c["n_ok"] for c in tchk),
                             "packets_ok": sum(c["ok"] for c in tchk)}}
        for b in BACKENDS:
            p = out_path("narration", f"narr_{b}.json")
            if not os.path.exists(p):
                continue
            d = json.load(open(p))
            first = [v["attempts"][0] for v in d.values() if v.get("attempts")]
            final = [v["attempts"][-1] for v in d.values() if v.get("attempts")]
            def rate(xs):
                n = sum(x["check"].get("n_claims", 0) for x in xs)
                ok = sum(x["check"].get("n_ok", 0) for x in xs)
                return ok / n if n else 0.0
            meta = [a["meta"] for v in d.values() for a in v.get("attempts", [])]
            secs = [m.get("seconds") for m in meta if m.get("seconds")]
            narr[b] = {"packets": len(d), "claim_pass_first": rate(first), "claim_pass_after_regen": rate(final),
                       "packets_ok_first": sum(x["check"]["ok"] for x in first), "packets_ok_final": sum(x["check"]["ok"] for x in final),
                       "fell_back_to_template": sum(1 for v in d.values() if v.get("fell_back_to_template")),
                       "cost_usd": float(sum(m.get("cost_usd", 0) or 0 for m in meta)),
                       "seconds_per_call": float(np.mean(secs)) if secs else None,
                       "median_words": float(np.median([x["check"].get("words", 0) for x in final])) if final else 0}
        res["narration"] = narr
        llm_rates = {b: v["claim_pass_after_regen"] for b, v in narr.items() if b in BACKENDS}
        res["A4"] = {"per_backend_claim_pass_after_regen": llm_rates,
                     "template_claim_pass": narr["template"]["claims_ok"] / max(narr["template"]["claims"], 1),
                     "target": 0.95, "pass_any_llm": any(v >= 0.95 for v in llm_rates.values())}
        res["faithfulness"] = {
            "named_reasons_per_packet": float(np.mean([len(p["reasons"]) for p in packets])),
            "packets_with_named_reason": sum(1 for p in packets if p["reasons"]),
            "top3_units_sufficiency_median": float(np.median([p["faithfulness"]["top3_units_sufficiency"] for p in packets])),
            "top3_units_necessity_median": float(np.median([p["faithfulness"]["top3_units_necessity"] for p in packets])),
            "named_sufficiency_median": float(np.median([p["faithfulness"]["named_sufficiency"] for p in packets])),
            "named_share_of_attr_median": float(np.median([p["faithfulness"]["named_share_of_attr"] for p in packets])),
        }
        jp = out_path("narration", "judge.json")
        if os.path.exists(jp):
            J = json.load(open(jp))
            rates = {}
            for k, v in J.items():
                src = k.split(":")[0]
                rates.setdefault(src, []).append(v["hit"])
            jr = {s: float(np.mean(v)) for s, v in rates.items()}
            ours = {s: r for s, r in jr.items() if s != "trivial"}
            res["A5"] = {"judge": "Claude (subscription, file exchange), 1 of 5 candidates (chance 0.20), moves redacted",
                         "specificity": jr, "n": {s: len(v) for s, v in rates.items()},
                         "judge_cost_usd": float(sum(v.get("cost_usd", 0) or 0 for v in J.values())),
                         "pass": bool(ours and max(ours.values()) > jr.get("trivial", 1.0))}
    # mechanical A5 companion: does a linear smart-feature model reproduce the static gap (70-130%)?
    A = [a for a in A if abs(a["gap_static"]) > 1e-6]
    dS = np.stack([a["smartB"] - a["smartA"] for a in A])
    gap = np.array([a["gap_static"] for a in A])
    coef, *_ = np.linalg.lstsq(dS, gap, rcond=None)
    pred = dS @ coef
    res["A5_mechanical"] = {"trivial_linear_within_70_130": float(np.mean((pred / gap >= 0.7) & (pred / gap <= 1.3))),
                            "trivial_top3_within_70_130": float(np.mean([
                                0.7 <= (c := coef * d)[np.argsort(-np.abs(c))[:3]].sum() / g <= 1.3
                                for d, g in zip(dS, gap)])),
                            "ours_top3_units_within_70_130": float(np.mean([0.7 <= a["recovered"][3] <= 1.3 for a in A]))}
    os.makedirs(DOCS, exist_ok=True)
    with open(os.path.join(DOCS, "results.json"), "w") as f:
        json.dump(res, f, indent=1, default=float)
    write_examples()
    print(json.dumps({k: v for k, v in res.items() if k != "naming"}, indent=1, default=float))
    for b, v in nam.items():
        print(b, {k: v[k] for k in v if k != "units"})


def write_examples():
    pk_path = out_path("narration", "packets.json")
    if not os.path.exists(pk_path):
        return
    from explain.narrate import template_narration
    packets = json.load(open(pk_path))
    narrs = {}
    for b in BACKENDS:
        p = out_path("narration", f"narr_{b}.json")
        if os.path.exists(p):
            narrs[b] = json.load(open(p))
    L = ["# E0: the 30 example explanations", "",
         "Generated by `python -m explain.report`. Each decision: the computed packet summary, then the",
         "template narration and each backend's narration (after at most one regeneration; a narration that",
         "still fails the claim checker is replaced by the template and marked).", ""]
    for pk in packets:
        L.append(f"## {pk['id']}: roll {pk['roll']}, played `{pk['played']}`, best `{pk['best']}` "
                 f"(−{pk['gap']['pp']}pp at 2-ply, static {pk['gap']['static_pp']}pp)")
        L.append("")
        L.append("```")
        L.append(pk["position_before"])
        L.append("```")
        facts = []
        for r in pk["reasons"]:
            facts.append(f"{r['id']} {r['name']}: played {r['played']} vs best {r['best']} ({r['pp']:+}pp)")
        for k in pk["rolls"][:3]:
            facts.append(f"{k['id']} {k['what']}: {k['played_of_36']}/36 vs {k['best_of_36']}/36")
        for e in pk["events"]:
            facts.append(f"{e['id']} {e['what']}: {e['played']:.2f} vs {e['best']:.2f}")
        if pk.get("edit"):
            facts.append(f"X1 {pk['edit']['text']} recovers {pk['edit']['recovers']:.0%}")
        if facts:
            L.append("Facts: " + " · ".join(facts))
            L.append("")
        L.append(f"- **Template:** {template_narration(pk)['body']}")
        for b, d in narrs.items():
            v = d.get(pk["id"], {})
            if not v.get("final"):
                continue
            mark = " _(fell back to template)_" if v.get("fell_back_to_template") else ""
            first = v["attempts"][0]["check"]
            L.append(f"- **{b}**{mark} ({first.get('n_ok', 0)}/{first.get('n_claims', 0)} claims passed first time): "
                     f"{v['final'].get('body', '')}")
        L.append("")
    with open(os.path.join(DOCS, "explanations.md"), "w") as f:
        f.write("\n".join(L))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "rescore":
        rescore()
    else:
        main()
