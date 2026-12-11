# Move explainer for Portes (#334)

The E0 / round-2 explainer pipeline (`explain/`, `docs/explainer-e0-report.md`) run on Portes,
backgammon without the cube: a lone checker that is landed on is hit to the bar, a checker on the
bar must enter in the opponent's home board before anything else moves, and a win is worth 2
points (a double game) when the loser has borne off nothing. The net is `portes_gold_v5`. The
numbers are in `docs/explainer-e0/results_portes.json`.

## 1. Verdict

| Gate | Criterion | Portes | Standard Plakoto | Fevga | House Plakoto (round 2) | Verdict |
|---|---|---|---|---|---|---|
| **A1** sparsity | ≤ 3 L2 units reproduce 70–130% of the gap in ≥ 65% of mistakes | **71.9%** (2,437 mistakes) | 56.9% | 47.0% | 64.2% | **pass**, the sparsest of the four |
| **A2** nameability | ≥ 8 of 20 units with a program of rank corr ≥ 0.7 | **8** (118, 42, 69, 81, 98, 107, 23, 124); **16 of 20 accepted** (ρ ≥ 0.7 or AUROC ≥ 0.85, and contrast ≥ 0.8) | 11; 14 accepted | 8; 16 accepted | 10; 17 accepted | pass |
| **A3** consequences | ≥ 60% of mistakes show an event shift ≥ 10pp at q 0.05 | **100%** (60 of 60); top event stable across halves 70% | 100% | 100% | 98–100% | clear pass |
| **A4** integrity | ≥ 95% of narration claims pass the checker | **96.4%** first try, 100% after one regeneration (30 / 30, no fallback) | 100% | 99.2% / 100% | 98.4% / 100% | pass |
| **A5** beats trivial explainer | — | faithfulness: **62% vs 20%** (top-3 units vs a linear smart-feature model reproduce 70–130% of the gap); hard judge: templates 87%, Claude 40%, trivial 90% (chance 20%; 30 each) | 42% vs 11%; judge 87 / 93 / 93% | 38% vs 17%; judge 80 / 57 / 53% | judge 90 / 97 / 77% | pass on faithfulness; the judge does not separate templates from trivial, and Claude's prose loses (§4) |

**Reading.** Portes is the easiest of the four nets to explain mechanically: three named or
unnamed units cover a typical mistake (A1 72%), and the top-3 units reproduce the gap three times
as often as the linear baseline. The named vocabulary covers the drill well: over all 2,437
analysed mistakes, **94%** have at least one named reason (2.5 on average), and the mean unnamed
share of the top-6 attribution is **36%** (standard Plakoto: 90% / 53%; house Plakoto round 2:
92% / 53%; Fevga: 92% / 54%).

## 2. What was run

| Step | Size |
|---|---|
| Dataset | 600 self-play games vs `portes_gold_v1..v4` → 26,322 decisions, 9,138 mistakes (3–15pp) |
| Analysis | 2,437 mistakes: integrated gradients at L2, opponent-roll breakdown (hits), edits, move-part Shapley |
| Rollouts | 60 decisions × 300 common-dice pairs, 148 events (4 horizons) |
| Naming | 20 units (largest attributed share in analysed mistakes); 6 rounds, framings rotating B → C → A; 58 prompts, 174 hypotheses, 0 program errors |
| Measure | held-out split of the naming positions |
| Narration / judge | 30 packets; Claude narration + claim checker; hard judge (5 similar decisions; chance 20%) |

**Board.** `PortesBoard` keeps a signed slot array with both bars in slots 0 / 25; the explainer
wraps it (`variant.ExplainPortesBoard`) so the shared code sees per-point counts, colours and
(never set) pins. Positions carry each side's bar; a bar checker counts 25 pips. Moves read
`bar/20`, `13/7*` (a hit).

**Event grammar** (148 = 18 per side × 2 + `race_reached`, × 4 horizons): passes, forced to
break a point / leave a blot, hits a checker, hits 2+ in one turn, gets hit, dances on the bar,
closes out (all six home points held with the other side on the bar), 4/5/6-point primes, 3+
blots, makes a home point, escapes the back checkers, bears off the first checker, wins a double,
wins, is on the bar at the horizon. Ended games are valued by the ruleset (0.5 + points / 4).

**Board language.** No pins; new `bar{side}` and `entry_open{side}`. Reach with the bar follows
the rules (one checker on the bar: it enters, then any checker may use the other die; two or more:
both dice enter; doubles: up to four entries, then free moves). `blocked_rolls` (= rolls where no
die enters, on the bar), `bar` and pips matched the real move generator on every sampled
position, and `rolls_hitting` on 99.5% (the rest overestimate by ≤ 4 rolls)
(`tests/explain/test_portes_variant.py`). Bank: 142 programs. House Plakoto, standard Plakoto and
Fevga are unchanged: same bank matrix, events and snapshots on fixed games as before the change.

## 3. Naming

| Unit | Accepted name | Round | ρ held-out | AUROC | contrast |
|---|---|---|---|---|---|
| 69 | Behind in race, blots exposed | 1 | 0.90 | 0.98 | 0.97 |
| 118 | Held points, few blots, contact | 1 | 0.80 | 0.96 | 0.96 |
| 42 | Exposed blots, weak board | 1 | 0.79 | 0.91 | 0.81 |
| 98 | Hit sends opponent to bar | 1 | 0.73 | 0.79 | 0.91 |
| 81 | Race lead with safety | 1 | 0.71 | 0.87 | 0.87 |
| 15 | Closeout pressure | 1 | 0.63 | 0.86 | 0.97 |
| 6 | Closed home board vs bar | 1 | 0.51 | 0.88 | 0.89 |
| 116 | Low pips, safe stack | 2 | 0.60 | 0.91 | 0.98 |
| 117 | Opp points held plus my shots | 2 | 0.63 | 0.87 | 0.88 |
| 47 | Pure race lead near end | 2 | 0.61 | 0.89 | 1.00 |
| 76 | Race lead with safe home board | 2 | 0.34 | 0.95 | 0.87 |
| 107 | Opponent bearing off, I am tidy | 3 | 0.78 | 0.94 | 0.87 |
| 23 | Back checkers still home, behind | 3 | 0.70 | 0.94 | 0.86 |
| 43 | Hit risk with back checkers deep | 3 | 0.65 | 0.84 | 0.96 |
| 124 | Trailing, blot shots and lost points | 4 | 0.72 | 0.90 | 0.92 |
| 112 | Opponent shut out, race lead | 6 | 0.64 | 0.85 | 0.81 |

Not accepted after 6 rounds (best attempt): 94 *Back checkers up, home unbuilt* (ρ 0.79, AUROC
0.92, but contrast 0.74), 32 *Blots in a lost race* (ρ 0.65, contrast 0.28: the program follows
the unit's level, not the direction a move pushes it), 121 *Anchor against opp prime* (contrast
0.41), 113 *Loose blots vs strong opp board* (ρ 0.51, AUROC 0.79).

What the Portes net watches is the backgammon textbook: **blots and the shots at them, the bar,
closed home boards, and the race**. Seven units were named in the first round, more than in any
other variant; three are directly about the bar (98 hitting, 6 and 15 closing the opponent out).
The vocabulary keeps each program exactly as accepted, so a few beginner texts describe parts of
a program literally (unit 112 counts your checkers in 13–24 and your pips, not only "the opponent
is shut out").

## 4. Narration and the hard judge

All 30 packets have a Claude narration that passes the claim checker (26 first try, 4 after one
regeneration, which flagged a non-English sentence). 27 of 30 packets have a named reason (2.3
per packet; named sufficiency median 0.50).

**Hard judge (A5).** A blinded Claude judge matches an explanation (moves redacted) to its
decision among 5 similar ones. Result over 30 decisions each: templates **87%**, trivial
explainer **90%**, Claude narration **40%**. Low scores show in all three judge batches, so this
is not an artefact of one judge. The cause is visible in the texts: the Portes candidates in a
judge item are similar decisions (often the same roll, the same structure), and what tells them
apart is the gap, the key move part ("the costly part of your move is 21/16") and the concept
values, all of which the template and trivial explainer state. The Claude narrations keep the
story (hit rolls, blot counts, primes) and drop exactly those numbers, so several candidates fit.
The drill does not use these narrations: on device the Swift templates render the packet, and
they carry the same facts as the Python templates (87%). The mechanical faithfulness test
separates the explainers clearly: the top-3 attributed units reproduce 70–130% of the static gap
in **62%** of mistakes, the linear smart-feature model in **20%**.

## 5. In the app

The drill's explainer now covers Portes, from `ExplainerNet_portes.bin` +
`ExplainerVocabulary_portes.json` (16 concepts, names, summaries, beginner phrases and examples in
en/de/nl/el/fa). The Swift port follows the Python exactly (parity fixtures: 40 net cases, 74
programs on 160 positions, 12 full decisions incl. rollout event vectors); `swift test --filter
'Explain|Glossary|Explanation'`: 42 tests, 0 failures; the app builds.

- **Points, not percentages.** Portes texts state amounts as points of equity, like the review
  (`reportsEquity`): "is worth 0.32 points more" (the net's value is 0.5 + points / 4, so 25
  percentage points of value = one point). Since the follow-up below, standard Plakoto and Fevga
  texts do the same.
- **Hits instead of pins.** The roll channel reports the opponent rolls that hit your blots
  ("hit on 11 of 36 rolls"); the plain first line and the nudges talk about leaving a checker to
  be hit, getting hit, dancing on the bar, being closed out and a double game, all in five
  languages with the app's words (schlagen / Bar, slaan / bar, χτυπώ / έξω, زدن / بار).
- **No solution leak.** Hints and the plain line never name the best move, as for the other
  variants (tests check it on real Portes packets).
- **Glossary.** Rule words *hit* and *bar*, plus the 16 concepts, in Help and as tappable terms.
- Other variants: unchanged texts and results (house / standard Plakoto and Fevga parity tests
  pass on their unchanged fixtures).

## 6. Who did what (models)

| Work | Model |
|---|---|
| Pipeline for Portes (board wrapper, rules, grammar, events, bank, terminal values), Swift port, event and hit phrases in 5 languages, tests, docs, this report | Claude Opus 5.5 (this session) |
| Naming: 58 prompts over 6 rounds (≈ 300k input tokens) | **Claude Sonnet 5.5** (single-shot, no code, no testing) |
| Vocabulary: summaries, beginner names, examples in en/de/nl/el/fa | Claude Sonnet 5.5 |
| Narration (30 packets + 4 regenerations) | Claude Sonnet 5.5 |
| Hard judge (90 judgements) | Claude Sonnet 5.5 |

No DeepSeek and no Haiku (Sonnet wrote the vocabulary directly, as for standard Plakoto).

## 7. Caveats and follow-ups

- **Translations** (de/nl/el/fa) are unreviewed by native speakers.
- **Judge is Claude** (blinded; self-preference cannot be excluded).
- **`rolls_hitting`** overestimates by up to 4 rolls on 0.5% of positions (an approximation of
  the opponent's reach); accepted, as in the other variants.
- **Two names read oddly** as kept verbatim from the naming loop: "Opponent bearing off, I am tidy"
  (107) and "Hit sends opponent to bar" (98).
- Follow-ups, done right after merge: the first Portes texts converted with one point = 50
  percentage points of value, which showed half the true point loss (fixed: x · maxPoints / 50);
  Fevga and standard Plakoto texts now also show points instead of "percentage points"; Fevga's
  explainer values ended games by its ruleset (0.75 single win, 1.0 double) instead of 1.0, as
  its agent does. Fevga's published research numbers were measured before this change.

## 8. Reproduce

```bash
export EXPLAIN_VARIANT=portes EXPLAIN_OUT=training_runs/explain_portes
.venv/bin/python -m explain.dataset --games 600 --games-per-part 20 --workers 6 --seed 3
.venv/bin/python -m explain.analyze --n 3000 --workers 6
.venv/bin/python -m explain.consequence --n 60 --pairs 300 --workers 6
.venv/bin/python -m explain.round2 prepare
.venv/bin/python -m explain.round2 step --backend claude --framings rotate --workers 1   # repeat; Claude subagents answer exchange/claude/*.prompt.md between steps
.venv/bin/python -m explain.narrate packets
.venv/bin/python -m explain.narrate narrate --backend claude --tag claude_r2
.venv/bin/python -m explain.narrate judge --backend claude --hard
.venv/bin/python -m explain.round2 measure        # -> docs/explainer-e0/results_portes.json
.venv/bin/python -m explain.export_device         # -> *_portes resources + fixtures
cd ios/TavliEngine && swift test --filter 'Explain|Glossary|Explanation'
```
