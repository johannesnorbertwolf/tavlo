# explain/ — reference (experiment E0 + round 2)

Implements experiment E0 of `docs/explainer-research-design.md` §8.1 for house Plakoto
(`models/gold_v11.pth`, encoder `unary_v3`, hidden [256,128,64]). All commands run from the
repo root with `.venv/bin/python -m explain.<module>`; outputs land in
`training_runs/explain_e0/` (override with `$EXPLAIN_OUT`).

## Pipeline and commands

| Step | Command | Output | Cost (M3, ≤2 workers) |
|---|---|---|---|
| 1 decisions | `explain.dataset --games 160 --games-per-part 10 --workers 2` | `dataset/part_k.npz`, `decisions_k.jsonl` | ~25 min |
| 2 per-decision analyses | `explain.analyze --n 2000 --workers 2` | `analysis/part_k.pkl` | ~1 min |
| 3 rollouts | `explain.consequence --n 60 --pairs 300 --workers 2` | `rollouts/part_k.pkl` | ~8 min |
| 4–5 evidence | `explain.naming prepare` | `naming/evidence/unit_NNN.{json,md}`, `naming_data.npz`, `meta.json` | ~5 min |
| 5 naming | `explain.naming step --backend deepseek\|apple\|claude [--workers N]` | `naming/state_<backend>.json` | see report |
| 6 packets | `explain.narrate packets` | `narration/packets.json` | seconds |
| 6 narration | `explain.narrate narrate --backend …` | `narration/narr_<backend>.json` | see report |
| A5 judge | `explain.narrate judge` | `narration/judge.json` | DeepSeek |
| report | `explain.report rescore` then `explain.report` | `docs/explainer-e0/results.json`, `explanations.md` | seconds |

Each driver is resumable: parts already on disk are skipped; naming/narration state files
record every call.

## On-device export (`export_device.py`)

`.venv/bin/python -m explain.export_device` writes the app's explainer resources (weights
"TXN1" binary, vocabulary JSON with `version` `plakoto-house-v2`, concept programs with
bank aliases inlined, names/summaries/beginner names/one-line examples from `vocab_i18n.json`
— `name`, `summary`, `plain`, `example` per language, all five required; the `en` name must
equal the accepted hypothesis) and `ios/TavliEngine/Tests/TavliEngineTests/ExplainFixtures/
explain_fixtures.json` (net activations/gradients, program values, 12 decisions end to
end, rollout event vectors under fixed dice), all with the bear-off DB off. Details of the
Swift side: `ios/REFERENCE.md` "Move explainer".

## Conventions

- **Perspective.** "You" = the side that just moved. Afterstates are valued as `Agent` does:
  `v = 1 − net(encode(board, opponent on roll))`. Hidden activations are those of that
  same forward pass (the net sees the position from the opponent's side).
- **Bear-off trays.** `Pos.to_board` fills the trays (Black's slot 0, White's 25) as on a
  played board; the encoder reads them (a 2026-12-06 fix, see the E0 report §7).
- **Coordinates.** `Pos` and the board language use YOUR path: your checkers run 24 → 1,
  home 1–6, start 24; the opponent starts on your 1 and runs 1 → 24. `to_you(i, you)` /
  `from_you`. `Pos.to_row()` = 98 int8: your free checkers[24], opponent's[24], your trapped[24],
  opponent trapped[24], your off, opponent off.
- **Notation.** `move_notation` mirrors the app's mover-relative `13/7^ 8/4` (`^` = pin, `off`).

## Step 1 — decision dataset (`dataset.py`)

Self-play: each colour is gold_v11 (p = .5) or one of gold_v5/v7/v9/v10, all 1-ply, with 6%
exploration (a random top-5 move). At every decision with ≥ 2 legal moves: gold_v11 1-ply
values of all moves; 2-ply (`Agent._evaluate_moves_2ply_batch`) of the top 5 + the played move.
A **mistake** is the first of (played move ≠ 2-ply best, gold_v11's 1-ply choice ≠ 2-ply best,
top-3 1-ply moves) whose 2-ply loss is in [3, 15]pp; `source` records which. Also stored: all
sibling afterstates (top 40 by 1-ply) as `Pos` rows, and for each played afterstate the event
vector of its own self-play future (forecast data, M4).

## Step 2 — per-decision analyses (`attribution.py`, `analyze.py`)

Sample: up to 2,000 mistakes, ≤ 45% from one source family; decisions with a terminal or
exact-race afterstate are skipped (the net is not used there).
- **L2 attribution**: integrated gradients (32 steps) of YOUR value over the 128 L2 units from
  A′ (played) to B′ (best); sums to the static gap. `k70` = smallest k such that copying the
  top-k |attribution| units of B′ into A′ recovers 70–130% of the gap (the A1 measure).
  `recover_with_units` gives sufficiency (copy B′→A′) and necessity (copy A′→B′).
- **Opponent-roll channel**: for each of the 21 rolls the opponent's reply minimising YOUR value
  after A′ and B′, with its one-ply effect (pins one of your checkers — and on which point —,
  passes, makes a point, wins). Grouped as "x of 36 rolls".
- **Edits**: move one of your free checkers in A′ from p to an empty/own q; recovery of the gap;
  best = smallest |p − q| among those recovering ≥ 70%.
- **Segments**: moves → checker paths (chained halves merged); shared paths removed; Shapley
  over the differing paths with hybrid boards (`apply_half` on the pre-move board; invalid
  coalitions take the mean of valid neighbours). A "played" part's pp = what undoing it gains;
  a "best" part's pp = what adding it gains. Sum = gap.

## Step 3 — consequences (`play.py`, `consequence.py`)

60 decisions (24 at 3–5pp, 24 at 5–10pp, 12 at 10–15pp). 300 pairs, 16 plies, both sides
gold_v11 1-ply with the bear-off DB; each pair shares one dice sequence. Event grammar: 17
side events (passes, forced to break a point, forced to leave a blot, pins a checker, holds ≥ 2
pins, gets a checker pinned, frees a pinned checker, start emptied, down to last start checker,
builds 4/5-prime, ≥ 3 blots, new home point, first checker off, wins by start pin, wins, holds a
pin at the horizon) × {you, opponent} + race reached = 35, × horizons {2, 4, 8, 16} plies = 140.
Paired z-test on the per-pair difference, two-sided, Benjamini–Hochberg at q = 0.05 per
decision. Stability: the top event on each half of the pairs.

## Board language (`boardlang.py`)

JSON trees `{"op", "args", params}`; values are SCALAR [N] or FIELD [N, 24]. Fields:
`checkers held blot pinning trapped open shots point zone`; transforms `shift window`;
`mobile` (die values 0–6 a free checker
on a point can play: open landing, or exact bear-off once all home); transforms `ahead`/`behind`
(checkers of a side on points before / after each point along its own path); reductions `sum max min count first last`; scalars `pips borne_off on_start start_trapped
max_prime rolls_hitting contact rear blocked_rolls` (`blocked_rolls{side}` = rolls of 36 where
neither die can be played by any free checker; checked against the move generator); arithmetic/logic `add sub mul div neg abs min2 max2 clip
gt ge lt le eq and or not if`. `shots{side}` = rolls (of 36) on which the other side can land on a
point directly (single die, both dice through an open stop, doubles up to 4 steps; no bear-off,
no must-use-both-dice subtleties). `rolls_hitting{side}[F]` is the union over rolls. The full
text given to models is `GRAMMAR`. Feature-bank names (e.g. `you.blot_shots@your_outer`) are
accepted as programs (validated library reuse). The feature bank: 6 fields × side × (all, 4
quarters, 8 three-point blocks) + per-side scalars + a few relational programs.

## Steps 4–5 — units, evidence, naming (`units.py`, `naming.py`)

- Relevance: share of analysed mistakes in which a unit is among the top-3 |IG|; top 20 named.
- Naming data: sibling afterstates of ~60k positions from whole decisions, split by game into a
  discovery half (evidence) and a held-out half (scoring). Regimes = the 8 most frequent L3
  on/off patterns (+ other), described by mechanical means.
- Evidence file (`evidence_text`): firing rate, value role (top-3 share, pp per unit of
  activation), regimes, linear R² from the 18 smart features, bank correlates raw and after
  removing the smart features, per-point profile (rank correlation with checker counts), forecast
  profile (partial correlation with future events given value), 8 strongest examples by regime,
  up to 8 minimal contrast pairs (same position and roll, two moves), non-firing look-alikes.
  `compact=True` (Apple, ~4k context) keeps 3 examples, 2 pairs, no look-alikes, no grammar examples.
- `UnitScorer.score(program, polarity)`: on held-out positions, Spearman ρ overall and within the
  unit's primary regime (the regime with most activation mass), AUROC for "fires", and
  **contrast sign**: over the held-out decisions where the unit changes most between siblings
  (max vs min activation), the share where the program moves the same way (ties count as wrong).
  **Accepted** = (max ρ ≥ 0.7 or max AUROC ≥ 0.85) and contrast ≥ 0.8. **A2 score** = max ρ.
- Loop: round 1 = evidence; rounds 2–3 add all earlier scores, program errors and 3
  counterexamples (unit high/program low and vice versa) of the best attempt. Stops at the first
  accepted hypothesis or after 3 rounds. `report.py rescore` re-scores everything with the final
  evaluator (and re-parses answers the loop's JSON extractor missed).

## Backends (`llm.py`)

`get_backend(name).complete(system, user, key, max_tokens) -> (text, meta)`.
- `deepseek`: `deepseek-v4-pro`, JSON mode, `max_tokens` 48k (its reasoning tokens count
  against the cap: 8k left no answer). Cost from `DEEPSEEK_PRICE` (peak list prices; off-peak is half).
- `apple`: `apple_fm/fmcli` (built from `fmcli.swift` on first use): FoundationModels
  `LanguageModelSession`, temperature 0.3. Gets the compact prompts.
- `claude`: writes `exchange/claude/<key>.prompt.md`, raises `Pending` until
  `<key>.response.json` exists. Answered by Claude Code subagents told to use only the prompt
  file (no code, no testing) — the same single-shot condition as the API backends.
  `explain.claude_meta <seconds> <tokens> keys…` records each batch's wall time/tokens.

## Step 6 — narration (`narrate.py`)

Packet (§5.8 shape): gap (2-ply and static), up to 3 move segments, up to 3 **named** reasons
(top-6 attributed units with an accepted name in the pooled vocabulary — best accepted
hypothesis per unit over all backends — and |pp| ≥ 0.3; others summed as unnamed factors),
roll groups that differ, up to 3 significant event shifts (|shift| ≥ 5pp, one per event type),
the best edit. Faithfulness per packet: sufficiency/necessity of the top-3 units and of the
named reasons.
- **Checker** (`check`): every claim needs refs that exist; every number in it must be a value
  (or rounding, percentage, or played/best difference) of a referenced fact; a comparative needs
  a referenced fact that differs; glossary concept names must be referenced; no internal jargon;
  English. Headline/body numbers must occur somewhere in the packet. One regeneration with the
  error list; if it still fails, the template is used.
- **Template narrator**: deterministic, from the same facts.
- **Trivial explainer** (§7 baseline): the 18 smart-feature differences weighted by a linear
  model fitted on the analysed mistakes; top 3 contributions.
- **A5 judge**: DeepSeek is shown an explanation (moves redacted) and 5 decisions (target + 4
  random others from the 30); hit rate vs chance 0.2, for templates, each backend and trivial.

## Round 2 (`round2.py`, #336)

Run in `EXPLAIN_OUT=training_runs/explain_r2` (a copy of E0's dataset/analysis/rollouts plus 320
more games, 3k more analysed mistakes, 60 more rollouts; `analyze`/`consequence --min-gidx
--first-part` add parts beyond E0's). `EXPLAIN_MAX_POS` (round 2: 720k) sizes the naming data
(`units.layer_data` computes it in chunks).

| Step | Command |
|---|---|
| evidence | `explain.round2 prepare` → `naming/evidence_r2/unit_NNN{.json,_A.md,_B.md,_C.md}`, `meta_r2.json` |
| naming | `explain.round2 step [--backend claude\|deepseek] [--only u,u] [--framings ABC\|rotate] [--max-rounds 6] [--workers N]` → `naming/state_{claude,deepseek}_r2.json` |
| status | `explain.round2 status` |
| measure | `explain.round2 measure` → `docs/explainer-e0/results_r2.json` |

- **Units**: E0's 12 rejected units are retried; 20 new ones are the units with the largest
  attributed share of the unnamed remainder in analysed mistakes (`unnamed_share`).
- **Evidence** (3 framings, one prompt each): A = strongest positions + non-firing look-alikes;
  B = up to 30 minimal contrast pairs (same position + roll, two moves) + bank correlates of the
  sibling *differences*; C = single-checker interventions (move/remove one checker, legal under
  the pin rules) + correlates of the intervention deltas. All share a header (firing, value role,
  regimes, correlates, contrast sign of each bank program).
- **Loop**: each round's feedback = all earlier attempts of *both* backends on the unit (scores,
  contrast failures, counterexamples), plus E0's attempts re-scored for retried units; stops when
  any backend's hypothesis is accepted (same rule as E0) or after 6 rounds. `--framings rotate`
  gives one framing per round (B, C, A, …) to save Claude tokens; DeepSeek takes all three.
- Narration: `narrate packets` reuses E0's 30 decisions (`packets_e0.json`), the vocabulary pools
  every `naming/state_*.json`; `narrate narrate --tag claude_r2`; `narrate judge --hard` = the
  harder A5 (4 distractors = the most similar analysed mistakes: same roll first, then nearest smart features) over template, trivial,
  E0 Claude and round-2 Claude → `judge_hard.json`.

## Fevga (`variant.py`, #333)

**Refinement round:** `round2 step --backend claude_opus --refine 0.7 --framings rotate:BA --only …`
re-asks units that another backend already named (state `state_claude_opus_r2.json`, keys
`r2claude_opus_…`), with a GOAL line (simpler program, ρ ≥ target; or fix the contrast). It stops
at an own accepted hypothesis with ρ ≥ target; the vocabulary keeps the best accepted one over all
backends, so a weaker answer never replaces a shipped name. `--framings rotate:LETTERS` rotates
over the given framings.

**Dev-split test tool:** `round2 try --unit U --file H.json` scores one hypothesis on the
discovery games (`UnitScorer(split=0)`; acceptance always uses the held-out games, split 1) and
prints ρ / AUROC / contrast, 3 contrast failures and 2 counterexamples. Agents in the
"try loop" (Opus, one unit each) iterate with it before writing their answer file.

**Timing and wall primitives** (Fevga only, Python + Swift, parity-pinned): fields `spares{side}`
(checkers beyond the first), `gap{side}` (points to the first enemy point ahead on side's path,
0 if none), `wall{side}` (length of the enemy run starting there); scalar `timing{side}` (pips
the spares can still travel). Bank: `timing`, `checkers_x_wall_ahead`,
`checkers_facing_wall3_within6`, `checkers_x_gap` per side.

`EXPLAIN_VARIANT=fevga` (default `plakoto`) switches the whole pipeline to Fevga; set it with
`EXPLAIN_OUT=training_runs/explain_fevga`. It is read once at import (`explain/variant.py`), so
one process = one game. House Plakoto is bit-identical with the switch unset (same bank matrix).

- **Model**: `models/fevga_gold_v4.pth` under `config/config-fevga.yml` (encoder `fevga_v1`,
  406 floats, 20 smart features → `V.SMART_N`); dataset opponents `fevga_gold_v1..v3`. No bear-off
  DB: every position is valued by the net.
- **Coordinates**: your point p = 25 − your path index (you run 24 → 1, start 24, home 1–6). The
  opponent starts on your 12 and runs 12 → 1, then 24 → 13 (home 13–18): `V.opp_path_points()`.
  `to_you(i, you) = 25 − PATH_OF[you][i]`, `from_you(p, you) = SLOT_OF[you][25 − p]`.
- **Board language** (`GRAMMAR_FEVGA`, `grammar()`): the direction-dependent ops work through each
  side's path order (`Ctx.to_path`/`from_path`): `ahead`/`behind`, `reach`, `mobile`,
  `blocked_rolls`, `pips`, `on_start`, `rear`, `max_prime` (along the side's own path),
  `contact`. `held` = 1+ checkers, `single` (= `blot`) = exactly one, `open` = no enemy checker,
  `pinning`/`trapped` = 0. New: field `reach{side}` (rolls of 36 landing there), scalar
  `locked{side}` (start lock in force). `mobile`/`blocked_rolls` follow the generator's step rules
  (start lock; bear-off exact or larger from the rearmost checker) but not the end-of-move R1/R2
  rules — `blocked_rolls` matched `fevga_legal_moves` on all 2,787 sampled positions
  (`tests/explain/test_fevga_variant.py`). Zones: `your_home` 1–6, `opp_start_table` 7–12,
  `opp_home` 13–18, `your_start_table` 19–24. Bank: `feature_bank_fevga()` (fields × side ×
  zone/3-point blocks + blocking/timing scalars).
- **Events** (`_fevga_ev_defs`, 15 × you/opp + `race_reached`, × 4 horizons = 124): passes,
  forced_to_break_a_point, builds_4/5/6prime, is_stuck_behind_a_prime (2+ checkers behind an
  enemy run of 4+ points on their path), escapes_a_prime, unlocks_the_start,
  has_all_start_checkers_moved, has_5plus_points, makes_a_home_point, bears_off_first_checker,
  wins_double (loser has borne off none), wins, holds_a_4prime_at_horizon. Snapshot:
  `V.fevga_snapshot` (held, singles, start, max_prime, borne, home_held, pips, rear, locked,
  behind_prime); race = `V.fevga_is_race`.
- **Roll channel**: groups `opp_blocks_you` (the reply puts more of your checkers behind a 4+
  block), `opp_passes`, `opp_makes_point`, `opp_wins`; no `pins_by_point`.
- **Edits/segments**: landing on any enemy checker is illegal.
- **Naming**: `explain.round2` with no earlier round (`E0_TOP20 = []`): the 20 units with the
  largest attribution share in analysed mistakes; prompts name the game Fevga (`NM.GAME_WORDS`,
  `naming.FEVGA_RULES`).
- **Export**: `EXPLAIN_VARIANT=fevga explain.export_device` → `ExplainerNet_fevga.bin`,
  `ExplainerVocabulary_fevga.json` (`variant: "fevga"`, version `fevga-v1`, names from
  `explain/vocab_i18n_fevga.json`), `explain_fixtures_fevga.json`.

## Standard Plakoto (`variant.py`, #335)

`EXPLAIN_VARIANT=plakoto_standard` with `EXPLAIN_OUT=training_runs/explain_std` runs the pipeline on
the app's default Plakoto rules. House Plakoto stays bit-identical with the switch unset (same bank
matrix on 1,210 positions, checked against main). `V.STD`, `V.TWO_POINT` and `V.SUFFIX`
(`"_plakoto_standard"`, the resource suffix; `""` for house Plakoto) come from `variant.py`.

- **Rules** (`StandardPlakotoBoard`): pinning the opponent's last checker on its start point (the
  mother) wins 2 points once the pinner has no checker left on its own start; both mothers pinned
  = draw (value 0.5); a bear-off win against a loser with none off = 2 points. Bear off with the
  exact die, or a larger die from the highest occupied point (own pinned checkers count).
- **Model**: `models/plakoto_standard_gold_v7.pth` under `config/config-plakoto-standard.yml`
  (encoder `plakoto_std_v1` = unary_v3 + 8 mother/start/bear-off features = 494 floats; extras
  are swapped/scaled in `narrate.trivial_explanation`); opponents `plakoto_standard_gold_v3..v6`.
  Value = 0.5 + points/4 (the ruleset's `terminal_value`); no bear-off DB. Coordinates as house.
- **Terminal positions**: `attribution` asks `eng.ruleset.terminal_value` whenever
  `b.is_over()` (value_after, opponent replies, value on roll); edits/segments skip such boards.
- **Board language** (`GRAMMAR_STD`): the house grammar plus a rules header; `Ctx.bear_off`
  adds the larger-die bear-off to `mobile`/`blocked_rolls`; new scalar `mother_pinned{side}`.
  `blocked_rolls` matched the real generator on every sampled position
  (`tests/explain/test_std_variant.py`). Bank `feature_bank_std()` = house bank + per side
  `mother_pinned`, `pins_mother_start_left`, `mother_shots`, `has_borne_off` (197 programs).
- **Events** (`_std_ev_defs`, 19 × you/opp + `race_reached` + `draw_reached`, × 4 horizons =
  160): the house set with `pins_the_mother` (after `frees_a_pinned_checker`),
  `wins_by_mother_pin`, `wins_2_points` and `wins` (draws excluded) in place of
  `wins_by_startpin`. `play.end_of_ply` → (over, kind) with kinds draw / mother / double / single.
- **Roll channel**: as house (`pins_by_point` at your 24 = the mother).
- **Naming**: no earlier round (`E0_TOP20 = []`); prompts use `naming.STD_RULES`.
- **Measure**: `round2 measure` → `docs/explainer-e0/results_plakoto_standard.json`.
- **Export**: `EXPLAIN_VARIANT=plakoto_standard explain.export_device` →
  `ExplainerNet_plakoto_standard.bin`, `ExplainerVocabulary_plakoto_standard.json` (version
  `plakoto-std-v1`, names from `explain/vocab_i18n_plakoto_standard.json`),
  `explain_fixtures_plakoto_standard.json`.

## Portes (`variant.py`, #334)

`EXPLAIN_VARIANT=portes` with `EXPLAIN_OUT=training_runs/explain_portes` runs the pipeline on
Portes (backgammon without the cube). House Plakoto, standard Plakoto and Fevga stay
bit-identical with the switch unset or set to them (same bank matrix and snapshots, checked
against the parent commit). `V.PORTES`, `V.TWO_POINT`, `V.TERMINAL_VALUE` (every 2-point variant,
Fevga included since the #334 follow-up: ended games take the ruleset's `terminal_value`, 0.75 /
1.0 for a single / double win, as the agent; Fevga's published results predate this) and `V.SUFFIX` (`"_portes"`).

- **Rules** (`PortesBoard`, a signed slot array; `p[0]` = White's bar, `p[25]` = −Black's bar):
  a blot that is landed on is hit to its owner's bar; a side with a checker on the bar must
  enter (on the opponent's home, your 1–6 for the opponent, your 24–19 for you) before anything
  else moves; bear off with the exact die or a larger one from the highest point; 2 points
  (double) if the loser has borne off none.
- **Board wrapper**: `variant.ExplainPortesBoard` subclasses `PortesBoard` and adds the lazily
  rebuilt `n` / `color` / `pinned` arrays (slots 0..25, never pinned) the shared code reads;
  `V.initial_board(eng)` builds it (the dataset uses this), `V.bar_count`, `V.terminal`.
- **Model**: `models/portes_gold_v5.pth` under `config/config-portes.yml` (encoder `portes_v1`,
  414 floats, 18 smart features from the side on roll; names/scales in
  `narrate.trivial_explanation`); opponents `portes_gold_v1..v4`. Value = 0.5 + points/4; no
  bear-off DB. Coordinates as house Plakoto.
- **`Pos` rows** are 100 wide for Portes: columns 98 / 99 = your / the opponent's bar
  (`Pos.me_bar`, `op_bar`; 98-wide rows elsewhere). Pips count a bar checker as 25. Board state
  in the dataset: `["portes", p, white_off, black_off]`. Notation: `bar/20`, `13/7*` (a hit).
- **Board language** (`GRAMMAR_PORTES`): no pins (`pinning`/`trapped` are 0); new scalars
  `bar{side}` and `entry_open{side}` (open entry points 0–6). `Ctx.reach` uses `_reach_portes`
  (one checker on the bar: it enters with one die, then any checker may use the other; two or
  more: both dice enter; doubles: up to four entries, the rest free). `all_home` needs an empty
  bar; `mobile` is 0 while on the bar; `blocked_rolls` = rolls where no die enters (on the bar)
  or none plays; larger-die bear-off as standard Plakoto; `contact` is 1 with anyone on the bar;
  `rear` = 0 on the bar. `blocked_rolls`, `bar`, `pips` match the real generator on every sampled
  position and `rolls_hitting` on 99.5% (`tests/explain/test_portes_variant.py`). Bank
  `feature_bank_portes()` (142 programs): fields × side × zone without pins, plus bar, entry,
  closed-entry × bar, home points, back checkers, anchors, blots facing enemy.
- **Events** (`_portes_ev_defs`, 18 × you/opp + `race_reached`, × 4 horizons = 148): passes,
  forced breaks/blots, `hits_a_checker`, `hits_2plus_in_one_turn`, `gets_hit`,
  `dances_on_the_bar`, `closes_out` (all six home points held with the other side on the bar),
  4/5/6-point primes, 3+ blots, home points, `escapes_back_checkers`, first bear-off,
  `wins_double`, `wins`, `is_on_the_bar_at_horizon`. A ply's hits = the other side's new bar
  checkers (`play_ply` and the dataset recorder). `end_of_ply` kinds: double / single.
- **Roll channel**: `hits_your_checker_on` (your blots the reply hits) instead of pins;
  `pins_by_point` holds the hits per point (key kept for the fixtures).
- **Edits** (`round2._edit_portes`): a lone enemy checker on the target is hit to its bar.
- **Naming**: no earlier round; prompts use `naming.PORTES_RULES`; regime descriptions show the bar.
- **Measure / export**: `results_portes.json`; `ExplainerNet_portes.bin`,
  `ExplainerVocabulary_portes.json` (version `portes-v1`, names from
  `explain/vocab_i18n_portes.json`), `explain_fixtures_portes.json`. Fixture stacks follow
  `PortesVariant`: slot 0 = [Black off…, White bar…], slot 25 = [White off…, Black bar…].
