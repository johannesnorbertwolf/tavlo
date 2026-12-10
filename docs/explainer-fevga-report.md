# Fevga move explainer (#333): E0-style report

The house-Plakoto explainer pipeline (`docs/explainer-e0-report.md`, round 2 = its §9) was run on
**Fevga**: `fevga_gold_v4`, Fevga's rules and Fevga's own concepts, then shipped to the app's drill.
Every language-model step used **Claude only** (no DeepSeek: its balance was empty), mostly on
cheaper subagent models (table at the end). Numbers: `docs/explainer-e0/results_fevga.json`.

## 1. Verdict

| Gate | Criterion | Fevga | House Plakoto (round 2) | Verdict |
|---|---|---|---|---|
| **A1** sparsity | ≤ 3 L2 units reproduce 70–130% of the gap in ≥ 65% of mistakes | **47.0%** (2,459 mistakes; 47.9% where the static gap ≥ 2pp); ≤ 4 units: 64.9%, ≤ 5: 78% | 64.2% | **miss**: Fevga's mistakes need about one unit more |
| **A2** nameability | ≥ 8 of 20 units with a program of rank corr ≥ 0.7 | **8** (11, 23, 35, 46, 51, 59, 92, 97); **16 of 20 accepted** (ρ ≥ 0.7 or AUROC ≥ 0.85, and contrast ≥ 0.8); **17** after the Opus test loop (§6c) | 10 (17 accepted of the top 20) | pass (at the line) |
| **A3** consequences | ≥ 60% of mistakes show an event shift ≥ 10pp at q 0.05 | **100%** (60 of 60); top event stable across halves 77% | 98–100% | clear pass |
| **A4** integrity | ≥ 95% of narration claims pass the checker | **99.2%** first try, **100%** after one regeneration (30 / 30, no fallback) | 98.4% / 100% | pass |
| **A5** beats trivial explainer | — | faithfulness: **38% vs 17%** (top-3 units vs a linear smart-feature model reproduce 70–130% of the gap); hard judge: **templates 80%**, Claude narration 57%, trivial explainer 53% (chance 20%; 30 each) | 97% vs 77% (judge) | pass for what ships (the app's drill uses the templates); the free-text Claude narration is barely above trivial |

**Reading.** Fevga's net is as nameable as house Plakoto's (16 of 20 units accepted, against 17
for Plakoto round 2, with no earlier names to build on) and its consequences are as clear (A3).
It is less sparse: a typical Fevga mistake spreads over 4 units, not 3. The drill shows at most 3
named reasons plus an "other factors" remainder, so this costs some named share (below) but no
correctness.

## 2. What was run

| Step | Fevga |
|---|---|
| Model | `models/fevga_gold_v4.pth` (encoder `fevga_v1`, 406 inputs incl. 20 smart features, hidden [256, 128, 64]); no bear-off DB for Fevga, so races are scored by the net |
| Decisions | 600 self-play games vs fevga_gold_v1–v3 (seed 3): **46,545 decisions, 6,841 mistakes** (3–15pp) |
| Analysed mistakes | 2,459 (L2 integrated gradients, k70, opponent-roll breakdown, single-checker edits, move-part Shapley) |
| Rollouts | 60 decisions × 300 common-dice pairs |
| Units named | the 20 L2 units with the largest share of the attribution in real mistakes (no earlier vocabulary): 97, 103, 11, 55, 88, 35, 99, 23, 6, 59, 46, 51, 60, 74, 78, 12, 13, 52, 92, 86 |
| Naming | round-2 loop, ≤ 6 rounds, framings rotating B → C → A (B: contrast pairs, C: single-checker interventions, A: strongest + look-alikes) |
| Narration / judge | 30 packets; Claude narration + claim checker; hard judge (5 similar decisions: same roll, nearest features; chance 20%) |

### Fevga in the pipeline (`explain/variant.py`, `EXPLAIN_VARIANT=fevga`)

- **Coordinates.** "You" move 24 → 1 along your path (start on 24, home 1–6). The opponent starts
  on your 12 and runs 12 → 1, then 24 → 13 (its home = your 13–18). Every per-side quantity
  (reach, ahead/behind, primes, pips) follows the side's own path order.
- **Board language.** No pins, no shots, no hits. New ops: `single` (a lone checker, which already
  holds the point), `reach` along the path, `locked` (the start lock: one checker may leave the
  start until it passes the opponent's start). `blocked_rolls` includes the start lock and the
  rearmost-checker bear-off with the larger die: it matches the move generator on **100% of
  2,787 positions** (87–89% before those two rules). Fevga bank: 158 programs; zones = your home,
  the opponent's start quarter, its home, your start quarter.
- **Events (124).** For each side: passes, forced to break a point, builds a 4/5/6-point prime,
  stuck behind a prime, escapes a prime, unlocks the start, all start checkers moved, has 5+
  points, makes a home point, bears off first, wins double, wins; also holds a 4-prime at the
  horizon; and race. Opponent-roll breakdown: the opponent passes / blocks you (your checkers
  behind a prime increase) / makes a point / wins.
- **House Plakoto unchanged.** With the variable unset everything is bit-identical: the Plakoto
  feature bank (189 programs) gives identical values on 20k rows, the Plakoto Swift parity
  suites still pass, and the shipped Plakoto resources were not re-exported.

## 3. Naming

| Round | Framing | Units asked | Newly accepted |
|---|---|---|---|
| 1 | B (contrast pairs) | 20 | **7**: 97, 103, 88, 35, 23, 59, 51 |
| 2 | C (interventions) | 13 | 0 |
| 3 | A (strongest + look-alikes) | 13 | **5**: 11, 46, 60, 74, 13 |
| 4 | B | 8 | **3**: 55, 99, 92 |
| 5 | C | 5 | 0 |
| 6 | A | 5 | **1**: 6 |

64 calls, 192 hypotheses, 1 program error, 0 parse failures (≈ 0.31M prompt tokens).

**Accepted concepts** (expert name → beginner name in the app; ρ / AUROC / contrast):

| Unit | Expert name | Beginner name (en) | ρ | AUROC | contrast |
|---|---|---|---|---|---|
| 97 | Race lead plus start-table presence | ahead in the race, posts at its start | 0.82 | 0.93 | 0.86 |
| 103 | Trailing race, consolidated spares | behind in the race, checkers bunched up | 0.65 | 0.89 | 0.96 |
| 11 | Rear weight squared vs opp pips | checkers far from home slow you down | 0.71 | 0.81 | 0.87 |
| 55 | Capped start crowd times freedom ratio | too many checkers still at your start | 0.50 | 0.92 | 0.88 |
| 88 | Cramping opponent mobility | the opponent's moves are squeezed | 0.59 | 0.88 | 0.86 |
| 35 | Opp holds my home, I reach little | opponent has settled in your home | 0.89 | 0.96 | 0.95 |
| 99 | Deficit, spares, opp home, low reach | behind in the race with stacked checkers | 0.69 | 0.92 | 0.83 |
| 23 | Opponent far advanced, me bridging | opponent far ahead, your checkers at its start | 0.79 | 0.92 | 0.87 |
| 6 | Loose opp home, my reach low | your back checkers risk getting stuck | 0.34 | 0.85 | 0.83 |
| 59 | Landing reach into opp home | you can land in the opponent's home | 0.80 | 0.92 | 0.95 |
| 46 | Forward chain in opp half | your points in a row in its half | 0.72 | 0.89 | 0.98 |
| 51 | Opponent shut out of my start table | opponent can't land on your start points | 0.72 | 0.94 | 0.93 |
| 60 | Pip lead with opponent shut out | ahead in the race, opponent hemmed in | 0.67 | 0.89 | 0.91 |
| 74 | Few contacts, prime kept | your wall holds, little contact left | 0.48 | 0.85 | 0.90 |
| 13 | Opp wall, my mid-rear empty | waiting behind the opponent's wall | 0.37 | 0.89 | 0.81 |
| 92 | Opp start-table reach, my checkers out | the opponent can still leave its start freely | 0.80 | 0.97 | 0.81 |

**Still open (4):** 12 (contrast 0.93 but ρ 0.47, AUROC 0.85 just under), 52 ("opponent cannot
move": contrast 0.33), 78 and 86 (AUROC ≈ 0.9, contrast 0.54–0.58: good context, weak move effect,
the same failure mode as Plakoto's open units).

**What the framings did.** The first framing that the rotation offered (B, contrast pairs) named 7
units in one round; A (strongest + look-alikes) named 6 more over two rounds; C (interventions),
Plakoto's best framing, named none on Fevga. A likely reason: a single-checker edit in Fevga
seldom changes a whole prime or race at once, so the deltas it shows are small.

**Fevga's vocabulary in one line:** the race (97, 103, 99, 60, 11), who holds whose start and home
quarters (23, 35, 51, 92, 55), freedom to land (59, 6, 88), and walls (46, 74, 13).

## 4. Narration and the hard judge

All 30 packets have a Claude narration that passes the claim checker (one needed one
regeneration). 27 of 30 packets have a named reason (2.2 per packet; named sufficiency median
0.41). Over all 2,459 analysed mistakes: a named reason in **92%**, mean unnamed share of the
top-6 attribution **54%**, named reasons reproduce 70–130% of the static gap in 15%
(Plakoto round 2: 92% / 53% / 17%).

Two narrations (bodies as written; G = the gap, E = events, K = opponent rolls, R = reasons):

> **63, played 16/10 6/3, best 16/7 (14.7pp). Build the prime with one big move.** The best move,
> 16/7, is worth 14.7 points of win chance more (G1). It builds a 6-point prime within 4 plies far
> more often, 0.83 against 0.54 (E1). It also makes a pure race much less likely within 8 plies,
> 0.12 against 0.31 (E3). The one reason favouring your move is spare stacking in a race deficit,
> a small 1.2 points (R1).

> **63, played 11/2, best 24/18 11/8 (3.1pp). Free the back checker before it gets trapped.** The
> best move, 24/18 11/8, gains 3.1 points of win chance (G1). You make a new home-board point
> within 16 plies almost every time, 0.99 against 0.44 (E1). The opponent's 6-point prime within
> 16 plies falls to 0.08 from 0.4 (E2). It also traps your checkers behind a block of 4+ points
> on 17 rolls instead of 25 (K1).

**Hard judge (A5).** A blinded Claude judge gets an explanation with the moves redacted and
must find its decision among 5 similar ones (same roll, nearest smart features). Result over 30
decisions each: **templates 80%**, Claude narration **57%**, trivial explainer 53% (Plakoto
round 2: Claude 97%, templates 90%, trivial 77%). The templates (what the app shows) carry the
specific numbers of every reason, event and opponent-roll count; the free narrations pick 3–4 of
them and phrase the rest generally, which on Fevga's many look-alike race positions is not
enough to tell them apart. Run-to-run agreement of the judge is 72% (first pass vs re-run), so
differences of ±10 points between sources are within noise; templates vs trivial is not.

## 5. In the app

The drill explains Fevga mistakes exactly as house-Plakoto ones (`MoveExplainer.bundled(variant:)`,
resources `ExplainerNet_fevga.bin` / `ExplainerVocabulary_fevga.json`, vocabulary `fevga-v1`):
the plain first line, "More detail" behind it, no solution in the hints, 5 languages. New Fevga
phrases (events, the "blocks you" opponent roll, the escape/unlock nudges) in
`ExplanationText`/`ExplanationHints`/`ExplanationSimple`. Pinned by `ExplainParityTests` (net
values + gradients, 69 programs on 160 positions), `ExplainDecisionParityTests` (12 Fevga
decisions: attribution, events, edits) and `MoveExplainerTests` (a Fevga decision explained in all
5 languages; no "pin" wording; hints never contain the best move). Standard Plakoto and Portes
stay unexplained.

## 6. Who did what (models)

| Work | Model |
|---|---|
| Pipeline generalisation, Fevga grammar / events / bank, Swift port, tests, this report | Claude Opus 5.5 (this session) |
| Naming: 64 prompts over 6 rounds (11 subagent runs) | **Claude Sonnet 5.5** |
| Vocabulary: summaries, beginner names, examples in en/de/nl/el/fa | Claude Sonnet 5.5 (a **Claude Haiku 5.5** first draft of plain names/examples was made but not used: Sonnet rewrote them from the programs) |
| Swift phrase texts (events, hints, plain lines) in 5 languages | Claude Sonnet 5.5 |
| Narration (30 packets) | Claude Sonnet 5.5; the one regeneration by Opus |
| Hard judge (90 judgements) | Claude Sonnet 5.5 |
| Refinement rounds on the 9 weakest units (§6b, §6c: test loop), texts for units 55, 86, 88 | Claude Opus 5.5 |

Haiku was tried where it seemed good enough (first-pass plain names); its drafts were usable but
too loose about what each program measures, so Sonnet's rewrite shipped.

## 6b. Opus refinement round (follow-up)

To test whether a stronger namer helps, **Claude Opus 5.5** got 2 more rounds (framings B, then A)
on the 9 weakest units: the 5 accepted ones with ρ < 0.6 (6, 13, 55, 74, 88) and the 4 unnamed
ones (12, 52, 78, 86). Each prompt carried every earlier attempt (Sonnet's 6 rounds) with scores,
counterexamples and contrast failures, plus a goal: for a named unit a *simpler* program with
ρ ≥ 0.7 (`round2 step --backend claude_opus --refine 0.7`); for an open one, fix the contrast.
A new name would replace the old one only if it scored higher.

**Result: no change.** 18 calls, 54 hypotheses, 1 accepted (unit 55, ρ 0.45: below Sonnet's
0.52, so not used); no open unit accepted; the vocabulary and the app stay as shipped. Best Opus
attempts per unit:

| Unit | Best Opus attempt | ρ | AUROC | contrast | vs shipped |
|---|---|---|---|---|---|
| 88 | Opp back checkers' blocked dice | 0.62 | 0.87 | 0.79 | simpler, ρ 0.60 → 0.62, contrast 0.01 short |
| 55 | Start stack times opp-home freedom ratio | 0.45 | 0.84 | 0.81 | accepted, weaker (0.52) |
| 74 | Prime length times opponent passes | 0.38 | 0.77 | 0.81 | not accepted (0.48) |
| 13 | Few points and landing room | 0.32 | 0.82 | 0.82 | not accepted (0.38) |
| 6 | Opp home reach per my block | 0.22 | 0.72 | 0.82 | not accepted (0.34) |
| 12 | Opp reach over my open reach | 0.34 | 0.75 | 0.93 | open |
| 78 | Points plus off, minus 7-12 presence | 0.33 | 0.85 | 0.69 | open |
| 52 | My landing room over opp's | 0.33 | 0.81 | 0.63 | open |
| 86 | Opp singles, few checkers blocked | 0.16 | 0.74 | 0.83 | open |

**Reading.** After 8 rounds and two models, these units sit at ρ 0.2–0.6 whatever is tried: the
limit is the board language, not the namer. Most attempts reach for quantities the grammar only
approximates: *timing* (moves left before a point must break), blocked dice per checker group,
the distance from your rear checkers to the opponent's wall. The next lever is to add such
Fevga primitives (and their Swift port), then re-name these units; more naming rounds alone are
unlikely to help.

## 6c. New primitives + an Opus test loop (follow-up)

Two changes, then one more Opus pass on the same 9 units:

- **Board language** (Python + Swift, parity-pinned): fields `spares{side}`, `gap{side}` (points to
  the first enemy point ahead on side's path), `wall{side}` (length of the enemy run there); scalar
  `timing{side}` (pips the spare checkers can still travel). Checked against a brute force on the
  real board; 8 new bank programs.
- **Test tool** (`round2 try`): an agent scores its own program on the **dev split** (the discovery
  games) and sees ρ / AUROC / contrast, contrast failures and counterexamples. Acceptance still uses
  only the held-out games.

One Opus agent per unit, up to 20 tries each (≈ 170 tries, ≈ 0.75M tokens). Held-out result:

| Unit | Before | After |
|---|---|---|
| **88** | Cramping opponent mobility: ρ 0.60 / AUROC 0.88 / contrast 0.86 | **Your points facing opponent's back checkers: 0.68 / 0.93 / 0.93** (one sum: for each opponent checker in its start quarter, your points among the six in front of it) |
| **86** | unnamed | **Opp free entry into 13-15: 0.25 / 0.87 / 0.82** (newly accepted) |
| **55** | Capped start crowd times freedom ratio: 0.52 / 0.92 / 0.88 | **Back crowd over midboard landing rolls: 0.49 / 0.91 / 0.95** (your back checkers, at most 3, over your landing rolls on 7–23); chosen over the higher-ρ name for simplicity and contrast (`naming/prefer.json`) |
| 6, 13, 74 | | no better program (best ρ 0.31 / 0.38 / 0.47) |
| 12, 52, 78 | | still open; 52 reaches AUROC 0.89–0.92 but contrast ≤ 0.78 |

The vocabulary is now **17 concepts** (`fevga-v1`, re-exported; Swift parity green). Coverage over
all 2,459 mistakes is unchanged (a named reason in 91%, unnamed share 54%): the gain is in
clearer, better-fitting concepts, not more of them. The new primitives were used by several
agents (`timing` in unit 78's best attempt) but carried no accepted program on their own.

**What stops the rest.** Most of these units fire on few positions (unit 13: 9%, unit 74: 16%),
which makes a high rank correlation hard — a program would have to be exactly 0 where the unit
is — so they pass, if at all, through AUROC. Several agents also found units that mix two
situations (unit 52: a wall in front of the opponent's start *and* your own start checkers
leaving), which one formula fits poorly. A dictionary of concepts over several units (the M2 idea)
fits that better than naming single units.

## 7. Caveats

- **A1 misses** by 18 points (47% vs 65%); at ≤ 4 units it reaches 65%. The design's sparsity
  threshold was set on Plakoto.
- **Most acceptances by AUROC.** 8 of 16 pass on ρ ≥ 0.7; the rest are good "does it fire"
  detectors with ρ 0.34–0.69 (units 6 and 13 are the weakest graded measures).
- **One backend.** Plakoto's two backends were complementary (14 pooled vs 9–10 alone); Fevga
  had Claude only, so 16 is probably a lower bound.
- **Single-shot condition.** Subagents were told to use only the prompt; some read the shared
  rules header once and only the unit part of later prompts.
- **Translations** (de/nl/el/fa) are model-written and await native-speaker review, like the
  rest of the app's Greek and Persian.
- **Judge is Claude** (blinded matching; self-preference cannot be excluded). The first judge
  pass was interrupted by a usage limit and finished in batch with self-reported guesses; it
  was discarded and re-run (§4), its answers kept in `judge_run1_bak/`.

## 8. Reproduce

```bash
export EXPLAIN_VARIANT=fevga EXPLAIN_OUT=training_runs/explain_fevga
.venv/bin/python -m explain.dataset --games 600 --games-per-part 20 --workers 6 --seed 3
.venv/bin/python -m explain.analyze --n 3000 --workers 6
.venv/bin/python -m explain.consequence --n 60 --pairs 300 --workers 6
.venv/bin/python -m explain.round2 prepare
.venv/bin/python -m explain.round2 step --backend claude --framings rotate --max-rounds N   # N = 1..6; Claude subagents answer exchange/claude/*.prompt.md between steps
.venv/bin/python -m explain.narrate packets
.venv/bin/python -m explain.narrate narrate --backend claude --tag claude_r2
.venv/bin/python -m explain.narrate judge --backend claude --hard
.venv/bin/python -m explain.round2 measure        # -> docs/explainer-e0/results_fevga.json
.venv/bin/python -m explain.export_device         # -> *_fevga resources + fixtures
cd ios/TavliEngine && swift test --filter Explain
```
