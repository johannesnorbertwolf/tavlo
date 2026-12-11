# Move explainer for standard Plakoto (#335)

The E0 / round-2 explainer pipeline (`explain/`, `docs/explainer-e0-report.md`) run on the app's
default Plakoto rules: the mother rule (pinning the opponent's last checker on its start point
wins 2 points), a draw when both mothers are pinned, 2 points for a bear-off win against a loser
with nothing off, and bearing off with a larger die from the highest point. The net is
`plakoto_standard_gold_v7`. The numbers are in `docs/explainer-e0/results_plakoto_standard.json`.

## 1. Verdict

| Gate | Criterion | Standard Plakoto | Fevga | House Plakoto (round 2) | Verdict |
|---|---|---|---|---|---|
| **A1** sparsity | ≤ 3 L2 units reproduce 70–130% of the gap in ≥ 65% of mistakes | **56.9%** (2,889 mistakes); ≤ 4 units: 68.3%, ≤ 5: 75.5% | 47.0% | 64.2% | **miss**: a typical mistake needs one more unit than house Plakoto |
| **A2** nameability | ≥ 8 of 20 units with a program of rank corr ≥ 0.7 | **11** (23, 47, 53, 63, 75, 78, 98, 111, 112, 126, + 104 at 0.68 just under); **14 of 20 accepted** (ρ ≥ 0.7 or AUROC ≥ 0.85, and contrast ≥ 0.8) | 8; 16 accepted | 10; 17 accepted | pass |
| **A3** consequences | ≥ 60% of mistakes show an event shift ≥ 10pp at q 0.05 | **100%** (60 of 60); top event stable across halves 88% | 100% | 98–100% | clear pass |
| **A4** integrity | ≥ 95% of narration claims pass the checker | **100%** first try (30 / 30, no regeneration, no fallback) | 99.2% / 100% | 98.4% / 100% | pass |
| **A5** beats trivial explainer | — | faithfulness: **42% vs 11%** (top-3 units vs a linear smart-feature model reproduce 70–130% of the gap); hard judge: templates 87%, Claude 93%, trivial 93% (chance 20%; 30 each) | 38% vs 17%; judge 80 / 57 / 53% | judge 90 / 97 / 77% | pass on faithfulness; the judge cannot separate the sources here (§4) |

**Reading.** The standard-Plakoto net is a little less nameable than the other two (14 of 20 units
accepted, against 16 for Fevga and 17 for house Plakoto) and between them in sparsity. Its
consequences are as clear (A3). The named vocabulary covers the drill well: over all 2,889
analysed mistakes, **90%** have at least one named reason (2.1 on average), and the mean unnamed
share of the top-6 attribution is **53%** (house Plakoto round 2: 92% / 53%; Fevga: 92% / 54%).

## 2. What was run

| Step | Size |
|---|---|
| Dataset | 600 self-play games vs `plakoto_standard_gold_v3..v6` → 47,811 decisions |
| Analysis | 2,889 mistakes (3–15pp): integrated gradients at L2, opponent-roll breakdown, edits, move-part Shapley |
| Rollouts | 60 decisions × 300 common-dice pairs, 160 events (4 horizons) |
| Naming | 20 units (largest attributed share in analysed mistakes); 6 rounds, framings rotating B → C → A; 74 prompts, 222 hypotheses, 0 program errors |
| Measure | held-out split (29,531 of 59,900 naming positions) |
| Narration / judge | 30 packets; Claude narration + claim checker; hard judge (5 similar decisions; chance 20%) |

**Event grammar.** The house events with `pins_the_mother` (the opponent's last start checker
becomes pinned), `wins_by_mother_pin`, `wins_2_points` and `draw_reached` added; `wins` excludes
draws. Ended games are valued by the ruleset (0.5 + points / 4; a draw = 0.5) everywhere the
pipeline would ask the net: after the move, after an opponent reply, on roll.

**Board language.** The house grammar with the larger-die bear-off in `mobile` and
`blocked_rolls`, plus `mother_pinned{side}`. `blocked_rolls` matched the real move generator on
every one of 2,911 sampled positions (and 536 more in `tests/explain/test_std_variant.py`). The
bank adds per side `mother_pinned`, `pins_mother_start_left`, `mother_shots`, `has_borne_off`
(197 programs). House Plakoto is unchanged: same bank matrix on 1,210 positions as main.

## 3. Naming

| Unit | Accepted name | Round | ρ held-out | AUROC | contrast |
|---|---|---|---|---|---|
| 111 | My pins on enemy checkers | 1 | 0.76 | 0.78 | 1.00 |
| 126 | Pins plus loose back checkers | 1 | 0.70 | 0.87 | 0.95 |
| 47 | Outfield blot shots plus length | 2 | 0.77 | 0.94 | 0.99 |
| 53 | Loose mother blots, free checkers | 2 | 0.80 | 0.85 | 0.99 |
| 63 | Opp mobility, exposed blots | 2 | 0.75 | 0.90 | 0.99 |
| 98 | Back stack intact, builders out | 2 | 0.71 | 0.89 | 0.98 |
| 0 | Unpinned rear, fewer total blots | 3 | 0.61 | 0.87 | 0.96 |
| 23 | Unpinned opponent, safe structure | 3 | 0.74 | 0.95 | 0.87 |
| 75 | Immobile stack, opponent past me | 3 | 0.72 | 0.81 | 0.87 |
| 78 | Early pinning game, safe | 3 | 0.72 | 0.89 | 0.99 |
| 105 | Pin-free safety gate | 3 | 0.64 | 0.92 | 0.89 |
| 20 | Free mobility with low exposure | 4 | 0.50 | 0.94 | 0.89 |
| 112 | Trap gated blot shots | 4 | 0.80 | 0.91 | 0.92 |
| 104 | Low home pins, no outer pins | 5 | 0.68 | 0.90 | 0.80 |

Not accepted after 6 rounds (best attempt): 66 *Trapped in opp home, gated* (ρ 0.86, but
contrast 0.23: the program follows the unit's level, not the direction a move pushes it), 67
*Mutual pins, opponent ahead in race* (ρ 0.62, contrast 0.43), 42 *All pins on me, race behind*
(ρ 0.68, AUROC 0.78, contrast 0.73), 12 *Opponent frozen, my rear advanced* (ρ 0.63, AUROC
0.76), 28 *Low mobility, outer blots, back pins* (ρ 0.63, AUROC 0.74), 1 *Opp outer prime, opp
not home* (ρ 0.32).

What the net watches in standard Plakoto is mostly **pins and exposure**: most of the 14 concepts are
about who pins whom and how many lone checkers stand where they can be hit. The mother shows up
directly once (53: a lone checker left on the start point while the others are free). The
remaining units that resisted naming are about pins *combined with* the race, which the board
language can describe but the namer did not find within 6 rounds.

The vocabulary keeps each program exactly as accepted. A few beginner texts therefore describe
odd-looking parts of a program literally (e.g. units 20 and 53 give a bonus for a lone checker on
your points 22–24; unit 23 rises when you hold no pins).

## 4. Narration and the hard judge

All 30 packets have a Claude narration that passes the claim checker on the first try. 29 of 30
packets have a named reason (2.4 per packet; named sufficiency median 0.35).

**Hard judge (A5).** A blinded Claude judge matches an explanation (moves redacted) to its
decision among 5 similar ones. Result over 30 decisions each: templates **87%**, Claude narration
**93%**, trivial explainer **93%**. All three are near the ceiling, so here the judge does not
separate them: standard-Plakoto mistakes in this sample differ in plain board features (rolls,
pins, start counts) that even the trivial explainer names. The mechanical faithfulness test does
separate them: the top-3 attributed units reproduce 70–130% of the static gap in **42%** of
mistakes, a linear smart-feature model in **11%**.

## 5. In the app

The drill's explainer now covers standard Plakoto, the app's default Plakoto, from
`ExplainerNet_plakoto_standard.bin` + `ExplainerVocabulary_plakoto_standard.json` (14 concepts,
names, summaries, beginner phrases and examples in en/de/nl/el/fa). The Swift port follows the
Python exactly (parity fixtures: 40 net cases, 62 programs on 160 positions, 12 full decisions
incl. rollout event vectors). The new events have phrases in all five languages, using the app's
own word for the mother (Mutter, moeder, μάνα, مهرهٔ مادر); a mother pin that the played move
allows or misses gets its own plain line in the drill ("…can cost 2 points"). The 14 concepts
appear in the Help glossary and as tappable terms in the drill.

## 6. Who did what (models)

| Work | Model |
|---|---|
| Pipeline for standard Plakoto (rules, grammar, events, bank, terminal values), Swift port, event phrases in 5 languages, tests, this report | Claude Opus 5.5 (this session) |
| Naming: 74 prompts over 6 rounds (≈ 400k input tokens) | **Claude Sonnet 5.5** (single-shot, no code, no testing) |
| Vocabulary: summaries, beginner names, examples in en/de/nl/el/fa | Claude Sonnet 5.5 |
| Narration (30 packets) | Claude Sonnet 5.5 |
| Hard judge (90 judgements) | Claude Sonnet 5.5 |

No DeepSeek, no Opus refinement round. Haiku was not used: on Fevga its vocabulary drafts were too
loose about what each program measures, so Sonnet wrote it directly.

## 7. Caveats

- **Translations** (de/nl/el/fa) are unreviewed by native speakers.
- **Judge is Claude** (blinded; self-preference cannot be excluded), and at the ceiling here.
- **Scoring race.** The first round-3 scoring ran with 4 workers and lost the round's update for 4
  units (the state file was written by several threads). They were re-scored; later rounds ran
  with one worker. No result depends on the lost write.
- **A1 miss**: the drill shows up to 3 named reasons plus "other factors", so the extra unit
  costs named share, not correctness.

## 8. Reproduce

```bash
export EXPLAIN_VARIANT=plakoto_standard EXPLAIN_OUT=training_runs/explain_std
.venv/bin/python -m explain.dataset --games 600 --games-per-part 20 --workers 6 --seed 3
.venv/bin/python -m explain.analyze --n 3000 --workers 6
.venv/bin/python -m explain.consequence --n 60 --pairs 300 --workers 6
.venv/bin/python -m explain.round2 prepare
.venv/bin/python -m explain.round2 step --backend claude --framings rotate   # repeat; Claude subagents answer exchange/claude/*.prompt.md between steps (use --workers 1)
.venv/bin/python -m explain.narrate packets
.venv/bin/python -m explain.narrate narrate --backend claude --tag claude_r2
.venv/bin/python -m explain.narrate judge --backend claude --hard
.venv/bin/python -m explain.round2 measure        # -> docs/explainer-e0/results_plakoto_standard.json
.venv/bin/python -m explain.export_device         # -> *_plakoto_standard resources + fixtures
cd ios/TavliEngine && swift test --filter Explain
```
