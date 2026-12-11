# explain/ — Research: automatic expert-level move explanations (E0 + round 2)

Offline research package for `docs/explainer-research-design.md` (experiment E0, §8.1).
Explains why gold_v11 prefers one move over another, with concepts discovered automatically
and named by language models. **Full detail (data flow, file formats, metrics, pitfalls) is
in [`REFERENCE.md`](./REFERENCE.md).** Results: `docs/explainer-e0-report.md` (round 2, #336: its last section); Fevga (#333): `docs/explainer-fevga-report.md`; standard Plakoto (#335): `docs/explainer-std-report.md`; Portes (#334): `docs/explainer-portes-report.md`.

| Module | What it is |
|---|---|
| `variant.py` | Which game (`$EXPLAIN_VARIANT` = `plakoto` default / `plakoto_standard`, #335 / `fevga`, #333 / `portes`, #334): model, coordinates, per-side path order, Fevga snapshot/race, the Portes board wrapper (bars). |
| `core.py` | `Engine` (gold_v11 with layer access, IG), `Pos` (side-relative snapshot in YOUR path coords, renderer), move notation. |
| `boardlang.py` | Executable board language: JSON programs over rules-level primitives, vectorised; `GRAMMAR` (text shown to LLMs); feature bank (~190 programs). Round 2 added `mobile`, `ahead`/`behind`, `blocked_rolls`. |
| `play.py` | Ply bookkeeping (forced breaks/blots, snapshots), event grammar (35 events × 4 horizons), paired common-dice rollouts, BH-corrected event shifts. |
| `dataset.py` | Decision dataset: self-play vs older golds, 1-ply all moves + 2-ply top candidates, mistakes (3–15pp), siblings, forecast events. |
| `attribution.py` | Per decision: L2 integrated gradients + k70, opponent-roll breakdown, single-checker edits, Shapley over move segments. |
| `analyze.py` / `consequence.py` | Drivers: per-decision analyses over the mistake set; rollouts for 60 decisions. |
| `units.py` | Unit relevance, regimes (L3 patterns), naming dataset, evidence files, `UnitScorer` (held-out fidelity, contrast sign). |
| `llm.py` | Backends behind one switch: `deepseek` (API), `apple` (on-device, `apple_fm/fmcli.swift`), `claude` (file exchange answered by Claude Code subagents — subscription, not API). |
| `naming.py` | Naming loop (≤3 rounds, counterexample feedback), resumable per backend. |
| `round2.py` | Round 2 driver (#336): unit selection by unnamed share, richer evidence (contrast pairs, single-checker interventions, 3 framings A/B/C), ≤6-round naming loop shared by Claude + DeepSeek, `measure` → `docs/explainer-e0/results_r2.json` (Fevga: `results_fevga.json`, standard Plakoto: `results_plakoto_standard.json`, Portes: `results_portes.json`). |
| `narrate.py` | Packets, template narrator, LLM narration + claim checker, trivial explainer, specificity judge (A5). |
| `report.py` | A1–A5 + backend comparison → `docs/explainer-e0/results.json`, `explanations.md`. |
| `export_device.py` | Exports the on-device explainer: `ExplainerNet.bin` (weights), `ExplainerVocabulary.json` (accepted concepts, 5 languages from `vocab_i18n.json`) into `ios/TavliEngine/Sources/TavliEngine/ExplainResources/`, plus Swift parity fixtures (bear-off DB off, as on device). Re-run after any vocabulary/model change. |

## Conventions / gotchas

- **Values are YOUR win probability after your move** (`1 − net(opponent on roll)`), exactly what `Agent` scores. "You" = the side that just moved; points are in YOUR path coordinates (24→1, opponent starts on your 1).
- **Fevga** (#333): `EXPLAIN_VARIANT=fevga EXPLAIN_OUT=training_runs/explain_fevga` runs the same pipeline on
  fevga_gold_v4 (own grammar/events/bank; see REFERENCE "Fevga"); `EXPLAIN_VARIANT=plakoto_standard EXPLAIN_OUT=training_runs/explain_std`
  on plakoto_standard_gold_v7 (mother rule, draws, 2-point wins; REFERENCE "Standard Plakoto"); `EXPLAIN_VARIANT=portes EXPLAIN_OUT=training_runs/explain_portes`
  on portes_gold_v5 (hits, the bar, entering, double games; REFERENCE "Portes"). Unset = house Plakoto, bit-identical.
- Outputs go to `training_runs/explain_e0/` (round 2: `EXPLAIN_OUT=training_runs/explain_r2`) (gitignored; `$EXPLAIN_OUT` overrides). Only the report and its JSON are committed.
- **Never touch the training loop or `.loop_paused`.** Everything here is read-only on models.
- CPU: drivers take `--workers` (default 2). The bear-off DB is used for exact races; attribution skips decisions whose afterstates are terminal or exact races.
- The DeepSeek key lives in `~/.config/tavli/deepseek_key`; never print or commit it. `claude -p` headless was not usable (expired OAuth), hence the file exchange.
- The Swift port (`ios/TavliEngine/Sources/TavliEngine/Explain/`) must stay in parity with `core.py`, `boardlang.py`, `play.py` and `attribution.py`: change both, re-run `export_device`, then `swift test --filter Explain`.
- Programs are validated only by execution; an LLM never reads facts off a board (positions are lists + computed facts).
