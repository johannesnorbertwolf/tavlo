# E0 report: automatically discovered move explanations, three LLM backends compared

**Status:** experiment E0 from `docs/explainer-research-design.md` §8.1, run 2026-12-05/06 on
house Plakoto, `models/gold_v11.pth`. Code: `explain/` (see `explain/CLAUDE.md`,
`explain/REFERENCE.md`). Data: `docs/explainer-e0/results.json`. The 30 example explanations
from every narrator: `docs/explainer-e0/explanations.md`.

**Round 2 (#336, 2026-12-09/10):** retried the rejected units with richer evidence, named units
21–40, added beginner names, and re-measured. Results are in §9 (data: `docs/explainer-e0/results_r2.json`).

## 1. Verdict

| Gate | Target | Result | |
|---|---|---|---|
| **A1** sparsity | ≤ 3 L2 units reproduce 70–130% of the gap in ≥ 65% of mistakes | **62.9%** (1,515 mistakes); 68.3% where the static gap is ≥ 2pp and agrees with 2-ply | narrow miss |
| **A2** nameability | ≥ 8 of 20 units get a program with rank corr ≥ 0.7 | **9** pooled (Claude 7, DeepSeek 6, Apple 0); 8 accepted pooled, which also requires contrast sign ≥ 0.8 | pass |
| **A3** consequences | ≥ 60% of mistakes show an event shift ≥ 10pp at q = 0.05 | **98%** (59 of 60) | clear pass |
| **A4** integrity | ≥ 95% of claims pass the checker | Claude **100%**, DeepSeek **100%**, Apple 89% (after one regeneration); templates 100% | pass (Claude, DeepSeek) |
| **A5** beats trivial explainer | — | faithfulness: **51% vs 14%** (3 reasons reproduce 70–130% of the gap); specificity judge: 100% vs 100%, a ceiling, so inconclusive (round 2 hard judge: 97% vs 77%, §9) | pass on faithfulness only |

**Reading under §8.1:** this is the "all pass" branch with one caveat: A1 misses by 2 points.
Recommendation:
- Pursue both tracks.
- Ship **consequence-first**: rolls, events, edits and move parts are strong and cheap.
- Treat the **mechanism** track (named network concepts) as research that needs §3.2 M2
  dictionaries before it carries explanations on its own. Today the named concepts cover only
  about a third of a decision's gap (§4).

**Backend recommendation:**
- **Claude** for naming and narration: as good as or better than DeepSeek on every naming metric, clearly better at narration, and fastest in wall time.
- **DeepSeek** as a second, paid proposer for naming at scale. It is nearly as good and finds
  different units.
- **Apple's on-device model** for neither naming nor narration in its current form (§5).

## 2. What was run

| Step | What | Size / cost |
|---|---|---|
| Decisions | Self-play, gold_v11 vs itself and gold_v5/7/9/10 (1-ply, 6% exploration). gold_v11 1-ply on every move, 2-ply on the top 5 plus the played move | 160 games, 13,738 decisions, 4,230 mistakes (3–15pp at 2-ply); ~25 min on 2 cores |
| Per-decision analysis | L2 integrated gradients plus k70; opponent-roll breakdown (21 rolls, best reply); single-checker edits; Shapley over differing checker paths | 1,515 mistakes (terminal and exact-race afterstates excluded); ~1 min |
| Rollouts | 300 common-dice pairs, 16 plies, both sides gold_v11 1-ply plus bear-off DB. Event grammar: 35 events × 4 horizons = 140, Benjamini–Hochberg q = 0.05 | 60 decisions; ~8 min on 2 cores |
| Units | Top 20 L2 units by top-3 attribution share; they hold **90%** of all top-3 slots | — |
| Evidence and scoring | 60k sibling afterstates split by game: discovery half for evidence, held-out half (29k) for scoring | — |
| Naming | ≤ 3 rounds per unit and backend, counterexample feedback | 20 units × 3 backends |
| Narration | 30 packets (subset of the 60) → each backend, claim checker, one regeneration, template fallback | 30 × 3 |
| A5 judge | Explanation with moves redacted; pick its decision among 5 (chance 20%) | 150 judgements |

The first board language holds only rules-level primitives: counts, held points, blots, pins,
trapped checkers, direct shots, union of hitting rolls, primes, pips, start checkers, contact,
plus shift/window/zone combinators. The feature bank has 179 mechanical programs.

## 3. Findings per channel

**Sparsity (A1).**
- Median k70 is 3. The top 3 units recover a median 79% of the static gap.
- Gross (pros + cons) over net is 1.7, the same as the design probe.
- Sparsity drops a little for larger mistakes: 64% at 3–5pp, 63% at 5–10pp, 56% at 10–15pp.
- The probe's 72% was measured on 1-ply near-misses; on 2-ply-defined mistakes it is 63%.
- In 8.5% of the mistakes the static gap even has the opposite sign to the 2-ply gap. Those are
  the lookahead-decided ones. The roll channel is ≥ 30% of the gap in 46% of mistakes.

**Consequences (A3): the strongest lens.**
- 59 of 60 decisions have at least one significant event shift of ≥ 10pp.
- 58 have one at 8 or 16 plies, so "it pays off later" is measurable.
- The most common decisive events:
  - the opponent pins a checker within 2–4 plies (top event in 19 of 60);
  - you get stuck with ≥ 3 blots;
  - you are forced to break a point or leave a blot (timing pressure);
  - you clear your start point by 8–16 plies.
- Weakness: the top event is the same on both halves of the pairs in only **73%** of decisions
  (design target 80%). Many events are near-duplicates (pins made by the opponent = pins
  suffered by you), so the top-1 choice flips between correlated events. Grouping events into
  families should fix most of this.

**Other channels (descriptive).**
- A single-checker edit closes ≥ 70% of the gap in **90%** of mistakes, for example "your
  checker on 18 instead of 19".
- One differing move part carries ≥ 70% of the gap in **74%**.
- The number of opponent rolls that pin you differs between the two moves in **78%**.

These three are cheap, exact and already narratable.

**Faithfulness of the packets (30 decisions).**
- Top-3 units: sufficiency 0.87, necessity 0.85.
- **Named** reasons only: sufficiency 0.35. Named concepts carry 37% of the attribution
  (median); 26 of 30 packets have at least one named reason (1.9 on average).
- The vocabulary is therefore real but thin: it explains part of most decisions, not most of
  any.

## 4. Naming: what the network's units are

**The vocabulary is pin-centric.** The 20 most decision-relevant units are mostly about pins.
Accepted names (best per unit, pooled over backends; this is the vocabulary shipped to the
app, `ExplainerVocabulary.json`):
- Opponent pin mass edge (the opponent's weight on its pins minus yours).
- Net pin advantage.
- Safe pinning with few own blots.
- Pinning dominance, own pins penalty.
- Home-board pins held.
- Opponent pin pressure, shot-weighted.
- Home pin backed by stack.
- Pin stack margin over free opponents.

Before the correction in §7, "Exposed while already pinned" and "Pinned straggler blocks the
opponent's bear-off" were also accepted; they now score just below the bar.

Some read as expert-level, for example "Pinned straggler blocks the opponent's bear-off" and
"Exposed while already pinned". Others are close to the standard features: the units' linear
R² from the 18 smart features ranges 0.06–0.72 (median 0.42).

**Regimes.** The L3 "regimes" on these positions collapse to two main patterns, 55% and 43%:
roughly "you are behind or level" vs "you lead with pins". Six rare ones make up the rest, so
splitting by regime helped little.

**Failure modes.**
- **Contrast.** Several units have programs with rank correlation 0.8 that still fail the
  contrast test (unit 84, "Pinned in opponent's home": ρ 0.82, contrast 0.00). The program
  describes the context, which your own move cannot change. The unit, however, changes with your
  move, through interactions the program does not capture.
- **Residual units.** Units 85, 112, 20 and 19 stay far from any program (best ρ 0.27–0.64).
  These are the candidates for M2 dictionaries.

## 5. Backend comparison

### Naming (20 units, ≤ 3 rounds)

| | Claude | DeepSeek | Apple on-device |
|---|---|---|---|
| How | Claude Code subagents read prompt files and wrote answer files: subscription, not API. `claude -p` was not usable (expired CLI login) | `deepseek-v4-pro` API, JSON mode | `FoundationModels` via `explain/apple_fm/fmcli`, compact prompt (~4k context) |
| Accepted | **6 / 20** | 6 / 20 | 0 / 20 |
| Units with ρ ≥ 0.7 | **7** | 6 | 0 |
| Mean best fidelity (ρ) | **0.64** | 0.62 | 0 |
| Median contrast sign | 0.73 | 0.73 | — |
| Accepted in round 1 / 2 / 3 | 3 / 3 / 0 | 2 / 1 / 3 | — |
| Program errors / unparseable answers | 0 / 0 | 0 / 0 | 18 of 18 programs invalid; 44 of 60 answers unparseable |
| Calls | 48 | 54 | 60 |
| Time per answer | **~29 s** (subagent wall time, 4 in parallel) | ~193 s (reasoning-heavy: 1.37M output tokens) | ~31 s |
| Cost | subscription: ~1.1M subagent tokens; one 5-hour usage limit was hit during the run | **$5.58** at peak list price (≈ $2.8 off-peak) | 0 |

The two capable backends are **complementary**:
- Only Claude reaches ρ ≥ 0.7 on units 31, 34 and 102.
- Only DeepSeek does on 124 and 116.
- Pooled they give the 9 that pass A2.

Apple's model cannot follow a formal grammar in its context. It invents operators
(`rank_positions`, `rank_by_pin_horizon`), mixes prose into JSON and nests brackets wrongly.

### Narration (30 packets) and specificity

| | Claude | DeepSeek | Apple | Templates |
|---|---|---|---|---|
| Claims passing first time | **99.2%** | 90.8% | 93.8% | 100% |
| Packets passing after one regeneration | **30 / 30** | 30 / 30 | 27 / 30 (3 fall back to the template) | 30 / 30 |
| Median body length | 68 words | 65 words | 28 words | — |
| Time per narration | ~7 s | ~36 s | ~7 s | 0 |
| Cost | subscription (~0.27M subagent tokens) | $0.79 at peak | 0 | 0 |
| Specificity: judge finds the decision among 5 | **97%** | 83% | 57% | 100% |

**How the narrators differ.**
- **Claude** writes the clearest prose. It leads with the reason, then the rolls, then the
  later consequence, for example: "Your 14/8 leaves a checker the opponent pins on your
  14-point with 15 of 36 rolls, against none after 10/4 16/15…".
- **DeepSeek** is correct but sometimes reads out raw concept scores ("Exposed while already
  pinned is 44.0"), which mean nothing to a player.
- **Apple** passes the checker mostly by saying little: "Strategic Pinning Advantage — I choose
  the best move because it avoids immediate exposure…". Its 57% specificity shows that.
- The deterministic templates are the most specific, because they carry every fact. They are
  also the most mechanical to read.

**Why the A5 judge is at a ceiling.** The trivial explainer also reached 100%. With 4 random
distractors, any text that quotes pip or blot differences identifies the position. A
meaningful specificity test needs hard distractors: same roll, similar positions. This is
recorded as inconclusive, not as a pass.

## 6. Recommendation for the next phase

1. **Naming at scale (P2): Claude first, DeepSeek second.**
   - Claude named slightly more units (7 vs 6 at ρ ≥ 0.7), never broke the grammar and was 6–7× faster per
     answer. Its limit is the subscription quota: one 5-hour limit hit during E0. P2's ~1–2k
     hypotheses need batching over days.
   - DeepSeek is a good, cheap (~$0.10 per call at peak) and complementary second proposer.
     The pooled vocabulary was better than either alone.
   - Run both on every unit or dictionary entry and keep the best-scoring program.
   - **Note:** the DeepSeek account balance is now exhausted (−$0.37). It needs a top-up before
     further use.
2. **Narration in the product: templates by default; Claude via the Worker for "explain in
   more detail".** DeepSeek is an acceptable cheaper fallback.
3. **Apple's on-device model: not for naming, and not as a narrator either.** Even as a
   paraphraser of templates it would need a fact-preserving check stricter than ours, because
   it drops facts. Revisit with guided generation (`@Generable`) over a fixed sentence schema,
   where it only picks phrasing.
4. **Mechanism track: M2 dictionaries on decision contrasts next.** Named concepts explain only
   ~35% of a gap today. Train the delta dictionary (§3.2 M2b) on the residual units (85, 112,
   20, 19, 84, 118) and re-run naming. Scoring needs a contrast-aware fidelity measure, because
   rank correlation over all positions rewards context descriptors.
5. **Consequence track: ready to productise.**
   - Group events into families before picking the top event (stability 73% → target 80%).
   - Add hard-distractor specificity and the "counterfactual simulatability" test (§7).
6. **Format test (P0 checkpoint) not yet done.** Narrators only saw computed facts, never asked
   to read a board, so E0 did not depend on it.

## 7. Caveats

- **Correction, 2026-12-06 (found by the on-device parity tests).** `Pos.to_board` left the
  bear-off trays empty, so naming-data positions with borne-off checkers were encoded
  without them. After the fix, the naming data was rebuilt and every stored hypothesis
  re-scored (`explain.report rescore`). A2 rose from 8 to 9 pooled units; accepted names
  went from Claude 8 / DeepSeek 7 to 6 / 6. All naming numbers in this report are the
  corrected ones. The 30 narration packets, narrations and the judge (§5) were produced
  before the fix with the earlier vocabulary; their pass rates are unaffected as
  measurements of narration, but their concept lists differ slightly from the shipped
  vocabulary. A1, A3 and the channel statistics did not use this function.

- **Claude's single-shot condition.** "Claude" was Claude Code subagents answering prompt
  files. They were told to use only the prompt, run no code and test nothing: the same
  condition as the API backends. One subagent skimmed the shared header of two prompts; this
  is noted, not corrected.
- **The judge was Claude too** (DeepSeek ran out of credit mid-judging; its partial run is
  discarded). Judging is a blinded matching task, but self-preference cannot be ruled out.
- **DeepSeek costs** use peak list prices from api-docs.deepseek.com; the run was mostly
  off-peak (weekend).
- **Engine bug fixed mid-run.** A JSON-extraction bug and a recursion bug in a lenient alias
  were fixed during the run. All hypotheses were **re-scored with the final evaluator** before
  reporting (`explain.report rescore`). The loop's feedback to DeepSeek and Apple in early
  rounds used the older extractor: Apple's unparsed answers were re-parsed afterwards, and
  every Apple program was still invalid.
- **What a named reason's pp means.** A named reason's pp is the IG attribution of its *unit*,
  not of the program. The program only approximates the unit (ρ ≥ 0.7).
- **Contrast metric.** It counts ties as failures. This is strict for context concepts, by
  design.
- **Shots are direct reach.** `shots` uses one die, both dice through an open stop, or doubles.
  It ignores the must-use-both-dice subtleties of the real move generator.
- **Sample.** Mistakes come from gold_v11's own judgement at 2-ply. The 3-ply referee (§5.0)
  was not run.

## 8. Reproduce

```bash
.venv/bin/python -m explain.dataset --games 160 --games-per-part 10 --workers 2
.venv/bin/python -m explain.analyze --n 2000 --workers 2
.venv/bin/python -m explain.consequence --n 60 --pairs 300 --workers 2
.venv/bin/python -m explain.naming prepare
.venv/bin/python -m explain.naming step --backend deepseek --workers 5   # and apple; claude via files
.venv/bin/python -m explain.narrate packets
.venv/bin/python -m explain.narrate narrate --backend deepseek --workers 6   # and apple, claude
.venv/bin/python -m explain.narrate judge --backend claude
.venv/bin/python -m explain.report rescore && .venv/bin/python -m explain.report
```

## 9. Round 2 (#336): richer evidence, units 21–40, beginner names

**Summary.** The vocabulary grew from **8 to 22 accepted concepts** (E0's 8 all still pass on 12×
more held-out data; 9 of E0's 12 rejected units are now named; 5 of the 20 new units). On the
same 4,588 analysed mistakes, the **unnamed share of a decision's top-6 attribution fell from
79% to 53%** (mean; median 85% → 53%), and a mistake now has at least one named reason in 92% of
cases instead of 66%.

### What changed

| | E0 | Round 2 |
|---|---|---|
| Decisions / analysed mistakes | 13,738 / 1,515 | 41,186 / 4,588 (+320 games, seed 2) |
| Naming data (held-out positions) | 60k (29k) | 720k (356k) |
| Evidence per unit | 1 prompt: 8 strongest examples, ≤ 8 contrast pairs | 3 framings: **A** strongest + look-alikes, **B** up to 30 contrast pairs + correlates of sibling *differences*, **C** single-checker interventions + correlates of their deltas; shared header with each bank program's contrast sign |
| Rounds | ≤ 3, own attempts as feedback | ≤ 6, attempts of **both** backends (and E0's, re-scored) as feedback |
| Board language | rules-level counts, pins, shots | + `mobile` (playable die values per point), `ahead`/`behind` (checkers before/after a point along a side's path), `blocked_rolls` (rolls of 36 with no legal play; matches the move generator exactly); ported to Swift, parity green |
| Acceptance rule | (ρ ≥ 0.7 or AUROC ≥ 0.85) and contrast ≥ 0.8 | unchanged |

### Naming results

| | Retried (E0's 12 rejected) | New units 21–40 | Total named of 40 |
|---|---|---|---|
| Accepted | **9 / 12**: 106, 95, 84, 53, 116, 19, 85, 86, 20 | **5 / 20**: 28, 75, 37, 55, 120 | **22** (E0: 8 of 20) |
| Still open | 118, 124, 112 | 15 | 18 |

Units 21–40 were chosen by their share of the unnamed remainder in real mistakes: 8, 28, 48,
75, 10, 37, 17, 76, 115, 45, 54, 13, 44, 9, 14, 55, 71, 111, 89, 120.

New concepts (best accepted name; beginner name in brackets):
- Pinned, exposed and stripped (pinned and exposed); Opponent smothered, your bear-off running;
  Trapped deep vs free attackers; Last stragglers held prisoner; Gated home-pin mass with tempo;
  Deep pin with loose outfield; Stacks jammed under your wall; High pins keep timing; Deep pin
  stack times pin count — from Claude.
- Early slot exposure with back checkers; Opponent pin/point advantage; Loss of your pin-held
  blockade; Cut-off pins behind opponent block; Last start checker direct pin — from DeepSeek.

**What the richer evidence did.** A hypothesis written from the single-checker interventions
(framing C) was accepted for 6 of Claude's 10 units, among them E0's contrast failure 84
("trapped deep": contrast 0.00 in E0, 0.92 now) and 116; one from the contrast pairs (B) for 4. E0's diagnosis holds:
the missing ingredient was what *your move* changes, and showing interventions fixes it.
Unit 19, a "residual" unit in E0 (best ρ 0.64), passed in round 1 with all three framings.

**Still unnamed.** 118, 124, 112 (retries) and most new units reach AUROC 0.85–0.96 or ρ up to
0.81 (unit 71: ρ 0.81, AUROC 0.96) but fail the contrast test (0.6–0.77). They describe the
context well and the move's effect poorly; they remain M2 dictionary candidates.

### Backends

| | Claude (main namer) | DeepSeek (second proposer) |
|---|---|---|
| Accepted (of 32 units) | **10** | 9 |
| Accepted only by this backend | 95, 84, 116, 85, 37 | **53, 28, 75, 55** (4 of the 22 shipped names) |
| Winning name in the shipped vocabulary | 9 | 5 |
| Calls that produced an answer | 90 (rounds 1–4; one rotating framing per round after round 1) | 106 (rounds 1–2) |
| Program errors | 0 | 0 |
| Cost | subscription: ≈ 2.3M subagent tokens for naming (≈ 25k per prompt), ≈ 0.2M for narration, ≈ 0.5M for the hard judge | **$9.80** at peak list price (upper bound); the balance ran out during round 2 (−$0.28): its rounds 3–6 never ran (260 calls failed with an HTTP error and were removed from the state; `state_deepseek_r2.with_failed_rounds.json.bak` keeps them) |

The two backends stay complementary, as in E0: pooled they name 14 of 32 units; either alone, 9–10.

### Re-measured gates and faithfulness

| | E0 | Round 2 |
|---|---|---|
| **A1** sparsity (k70 ≤ 3) | 62.9% | 64.2% on 4,588 mistakes (62.9% on E0's sample: unchanged by design) |
| **A2** top-20 units with ρ ≥ 0.7 | 9 | 10 (units 21–40: 2) |
| Accepted, top-20 units | 8 | **17** (units 21–40: 5) |
| **A3** event shift ≥ 10pp at q 0.05 | 98% (60 decisions) | 98% on E0's 60, **100%** on 60 new decisions; top-event stability 73% on both |
| **A4** Claude narration claims passing | 99.2% first / 100% final | **98.4%** first / 100% final (30 / 30, no fallback) |
| Packets with a named reason (30 decisions) | 26 | **28** |
| Named reasons per packet | 1.9 | **2.3** |
| Named sufficiency (median, 30 packets) | 0.35 | **0.50** |
| All 4,588 mistakes, same method, E0 vocab → round-2 vocab: mistakes with a named reason | 66% | **92%** |
| ″ mean unnamed share of the top-6 attribution | 79% | **53%** |
| ″ named share of attribution (median) | 0.3% | **38%** |
| ″ named reasons reproduce 70–130% of the static gap | 7.5% | **17%** |
| **A5** hard judge: find the decision among 5 similar ones (same roll, nearest features) | — (E0 judge was at ceiling with random distractors) | round-2 Claude **97%**, templates 90%, E0 Claude 87%, trivial explainer 77% (chance 20%; 30 each) |

(The E0 column for the 30 packets is E0's own run; the "all mistakes" rows re-run E0's vocabulary
with the same code, so they are like for like.)

### Beginner names in the app

Every accepted concept now has a beginner name and a one-line example in en/de/nl/el/fa
(`explain/vocab_i18n.json` → `ExplainerVocabulary.json`, version `plakoto-house-v2`). The drill's
plain layer (`ExplanationSimple.why`) adds "The computer's key idea here: {beginner name}." when a
named reason carries at least 1pp and a quarter of the net's gap. Beginner names avoid jargon
(no "wall", "prime", "timing", "blot"); expert names stay behind "More detail".

### Caveats

- **Acceptance mostly via AUROC.** Most new acceptances reach AUROC ≥ 0.85 with ρ < 0.7: they are
  good "does it fire" detectors, weaker as graded measures. A2 (ρ only) rose from 9 to 10.
- **DeepSeek ran dry.** Its rounds 3–6 did not happen, so DeepSeek's share is a lower bound. A
  top-up and `explain.round2 step --backend deepseek --only <open units> --max-rounds 6` would
  resume it.
- **Claude's later rounds were limited** to near-miss units (8 units in rounds 3–4) to keep the
  subscription use near 2× E0.
- **Single-shot condition.** Subagents were told to use only the prompt file. A few read prompts
  with `cat` or skipped the shared rules header of a prompt they had already seen; no other files
  were read.
- **Judge is Claude** (blinded matching; self-preference cannot be excluded). The judge's
  prompts were spread so that no subagent saw the same decision twice.
- **Hard distractors are sometimes too hard.** In a few decisions (e.g. D18, an opening
  position) the nearest analysed mistakes are the same position and roll, so candidates are
  identical and the judge can only guess; this lowers every source equally.
- **Narration packets** reuse E0's 30 decisions with the new vocabulary; E0's narrations used
  E0's (pre-correction) vocabulary.

### Reproduce (round 2)

```bash
export EXPLAIN_OUT=training_runs/explain_r2       # copy of E0's run dir, then:
.venv/bin/python -m explain.dataset --games 320 --games-per-part 10 --workers 6 --seed 2 --first-part 16
.venv/bin/python -m explain.analyze --n 4000 --workers 6 --min-gidx 13488 --first-part 2
.venv/bin/python -m explain.consequence --n 60 --pairs 300 --workers 4 --min-gidx 13488 --first-part 2
EXPLAIN_MAX_POS=720000 .venv/bin/python -m explain.round2 prepare
.venv/bin/python -m explain.round2 step --framings ABC --max-rounds 1            # claude via files
.venv/bin/python -m explain.round2 step --backend deepseek --max-rounds 6 --workers 8
.venv/bin/python -m explain.round2 step --framings rotate --max-rounds 6          # claude, later rounds
.venv/bin/python -m explain.report rescore
.venv/bin/python -m explain.narrate packets
.venv/bin/python -m explain.narrate narrate --backend claude --tag claude_r2
.venv/bin/python -m explain.narrate judge --hard
.venv/bin/python -m explain.round2 measure
.venv/bin/python -m explain.export_device
```
