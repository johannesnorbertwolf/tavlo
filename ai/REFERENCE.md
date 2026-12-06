# ai/ — module reference

Reimplementation-grade detail for the machine-learning modules. The directory
`CLAUDE.md` carries the one-line index and conventions; this file holds the deep
detail. Read it when implementing or modifying anything under `ai/`.

## agent.py

`Agent(board_evaluator, board_encoder, bearoff=None, ruleset=None)` is the inference interface wrapping a `BoardEvaluator` and encoder. It never updates weights. `ruleset` (a `domain.ruleset.RuleSet`, default Plakoto) supplies move generation for the 2-ply/N-ply/lookahead searches; `ruleset.legal_moves` is cached as `self._legal_moves`.

**1-ply evaluation** (`_evaluate_moves_batch`): For each candidate move, apply it to the board, encode the resulting position from the *opponent's* perspective (since after our move it's their turn), run a batched forward pass, then return `1 - opponent_value` as our score. Winning moves are short-circuited to `ruleset.terminal_value(board, color)` before the forward pass (1.0 for `max_points == 1`; 0.75/1.0 for a Portes single/gammon).

**Exact-race leaves** (`_exact_value`, used by all three search depths): when the `Agent` was constructed with a `bearoff` DB, every position that would be sent to the net is first probed with `ai.bearoff.exact_value_on_roll` from the same perspective the encoder would use; exact races get DB equity instead of a net call (in 2-ply this is done via a placeholder-and-scatter pass so the remaining net evals still run as one batch; in N-ply it also short-circuits pass-positions). `bearoff` is optional — without it behavior is unchanged.

**2-ply evaluation** (`_evaluate_moves_2ply_batch`): Expectimax. For each candidate move, iterate over all 21 distinct dice outcomes (doubles count once with weight 1/36; others weight 2/36). For each outcome, enumerate the opponent's legal responses, encode all resulting positions in one big batch *from our perspective* (after the reply we are on roll again — the net always values the player to move), and take the minimum over the opponent's choices (they minimize our value). An opponent reply that wins outright scores `terminal_value(board, us)`: a 0.0 short-circuits the outcome (the min is settled); a positive value (e.g. 0.25 for a 1-point loss with `max_points == 2`) is added as a fixed leaf to the min. Our expected score for a candidate move is the probability-weighted average across all dice outcomes. Agrees exactly with `_evaluate_moves_nply` at depth 2 with pruning disabled (regression-tested).

**N-ply evaluation with branch pruning** (`_evaluate_moves_nply`): Recursive expectimax generalising to arbitrary depth. At depth=1 it delegates to `_evaluate_moves_batch`. At depth>1, for each candidate move it iterates all 21 dice outcomes; for each outcome it calls `_evaluate_moves_batch` on all opponent replies as a quick 1-ply pre-screen, then prunes the replies via `_prune_branches` (see below) and recurses at depth-1 on the survivors. Pass-positions (no opponent moves) are collected and resolved in a single deferred batch. The per-candidate body is wrapped in `try/finally` so the applied move is always undone — even when `_TimeoutError` unwinds the recursion from a deeper frame mid-iteration (without this, enclosing frames would leak their applied moves and corrupt the board). Raises the module-private `_TimeoutError` if a `deadline` (monotonic timestamp) is exceeded — callers catch this to discard partial results.

**Branch pruning** (`_prune_branches`, static helper): given `(moves, scores)`, keeps the strongest moves and returns their indices best-first. When `relative_cutoff` is set, keeps moves with `score >= best * (1 - relative_cutoff)` (a *relative*, scale-aware cut — tight when the best move is near-certain, looser in balanced positions); otherwise falls back to the absolute `beam_threshold` (`score >= best - beam_threshold`). Survivors are then capped to `max_branch`, always keeping at least one. This is what bounds the otherwise-explosive search width — the 21×21 dice chance-nodes are *not* pruned (the dice distribution stays exact), so the move cap is the only width limiter. Defaults (`search_relative_cutoff=0.08`, `search_max_branch=5`) keep ~3.5 moves per node on average.

**Iterative deepening** (`get_best_move` with `time_budget_s`): When `time_budget_s` is provided, performs iterative deepening: depth-1 scores are computed for all root moves unconditionally, then the loop deepens while the deadline has not expired *and* `depth <= max_depth`. At each iteration the root moves are pruned via `_prune_branches` and only those are re-scored; the rest retain their previous-depth score. If `_TimeoutError` is raised mid-depth, partial results are discarded and the result from the last fully completed depth is returned. When `time_budget_s` is `None` (default), the fixed-depth path (`lookahead_plies`: 1 or 2) is used unchanged.

`max_depth` (default config `search_max_depth=3`) caps the deepening: depth 4+ is never *completed* within a sane budget (full depth-3 expectimax already costs several seconds per move and grows in the mid/endgame, since many near-equal moves defeat the relative cutoff), so attempting it would just burn the whole budget and time out. Capping at depth 3 means each move costs the depth-3 *completion* time rather than the full `time_budget_s`. The budget then acts as a safety ceiling for the rare expensive position.

**Search instrumentation**: `self.last_search_depth` records the depth actually reached by the most recent `get_best_move` call (the last *fully completed* depth in the time-budget path; the effective `lookahead_plies` in the fixed path; 0 for an empty move list, 1 for the single-move fast path). The validation harness reads this to report how deep the search got.

**Public API**:
- `get_best_move(board, possible_moves, color, lookahead_plies=1, time_budget_s=None, beam_threshold=0.08, relative_cutoff=None, max_branch=None, max_depth=None)` → `(best_move, best_score)`
- `evaluate_moves(board, possible_moves, color, lookahead_plies=1)` → `List[float]`
- `roll_values(board, color, legal_moves=None)` → 21 floats in `_DICE_OUTCOMES` order: per roll, the 1-ply value of `color`'s best move (a roll with no legal move = pass, `1 −` the opponent's static value). `legal_moves` overrides the variant generator (handicap rules). `position_value_lookahead(board, color)` is the weighted mean of these (accumulated in the same order as before, so bit-identical). Used by the handicap harness for weighted dice, the reroll policy and the start-position estimate.

`RandomAgent` is a minimal class with a single `get_move(possible_moves)` method that returns a random choice. Used as the opponent in random-agent evaluations.

The 21 distinct `(d1, d2, weight)` dice outcomes are precomputed once at module load in `_DICE_OUTCOMES`. The module-private `_TimeoutError` exception is used internally to unwind the recursion stack when a deadline expires.

---

## board_encoder.py

`BoardEncoder` converts a `Board` into a flat float32 numpy array that always represents the position from the *current player's* perspective. The board is "flipped" so that the encoder sees the same spatial structure regardless of which color is moving.

**Coordinate flip**: when encoding for White, slot indices map directly (0→25). When encoding for Black, slot index `k` in the output corresponds to physical slot `n - 1 - k`. In this flipped view, slot 0 is the opponent's bear-off, slot 25 is our bear-off, our home is slots 19–24, opponent's home is slots 1–6.

**Three encoder versions** (backward-compatible; version tag stored in checkpoint):

| Version constant | `input_size` | Used by |
|---|---|---|
| `LEGACY_V1 = "legacy_unary_v1"` | 494 | gold_v1–v4 |
| `UNARY_V2 = "unary_v2"` | 468 | gold_v5 |
| `UNARY_V3 = "unary_v3"` | 486 | current training |

**Per-point layout (UNARY_V3 / UNARY_V2)** — `point_size = 3 + pieces_per_player` = 18 floats per slot:
- `[0]` color bit: 0 = ours, 1 = theirs
- `[1]` captured_by_us: 1 if our stack pins an opponent checker here
- `[2]` captured_by_them: 1 if their stack pins our checker here
- `[3..3+count-1]` unary count: as many 1s as there are pieces at this slot

**Per-point layout (LEGACY_V1)** — `point_size = 4 + pieces_per_player` = 19 floats:
- `[0]` occupied bit (1 if any piece here)
- `[1]` opponent bit (1 if opponent's pieces)
- `[2]` captured_by_us, `[3]` captured_by_them
- `[4..4+count-1]` unary count

**18 smart features (UNARY_V3 only)**, appended after the raw per-point section:

| Index | Feature | Normalization |
|---|---|---|
| 0–1 | our / their pip count | `/ (pieces_per_player * board_size)` |
| 2–3 | our / their blot count (single unguarded piece) | `/ pieces_per_player` |
| 4–5 | our / their held-point count (≥2 pieces) | `/ pieces_per_player` |
| 6–7 | our / their pinned count (opponent stacked on us) | `/ pieces_per_player` |
| 8–9 | our pieces in our/their home | `/ pieces_per_player` |
| 10–11 | their pieces in their/our home | `/ pieces_per_player` |
| 12–13 | our / their borne-off count | `/ pieces_per_player` |
| 14–15 | our / their max prime length (longest run of held points) | `/ home_size` |
| 16 | pip differential (us − them) | `/ (pieces_per_player * board_size)` |
| 17 | borne-off differential (us − them) | `/ pieces_per_player` |

Smart features are computed in a single pass over the board slots, using running accumulators that reset when the run of held points breaks.

`encode_board(board, is_whites_turn)` is the only public method. Output is pre-allocated (`np.zeros`) with in-place slice writes; typical latency ~18µs for UNARY_V3.

---

## portes_encoder.py

`PortesEncoder(config=None, version="portes_v1")` for the Portes variant (#137); `input_size = 414`,
float32, always from the mover's perspective (Black is mirrored: White slot `i` ↔ Black-relative
`25 - i`), so a position and its colour-mirrored twin encode identically for their movers
(unit-tested). Each side's checkers are indexed by its own relative point `r` = pips to bear off
(1..24; 25 = bar).

| Range | Content |
|---|---|
| `[0, 384)` | 24 points in own-relative order `r = 1..24` (`r` 1–6 own home, 19–24 opponent home), 16 floats each: `[owner bit (1 = own), unary count 1..15]` (unary filled for either colour; owner bit 0 + zeros = empty) |
| `[384, 394)` | bars, own then opponent: `[unary 1..4, overflow (n−4)/11]` |
| `[394, 396)` | borne off own/15, opponent/15 |
| `[396, 414)` | smart: 0–1 pip /375 (own, opp) · 2 pip lead `0.5 + (opp−own)/750` · 3–4 blots /15 · 5–6 made points (≥2) /7 · 7–8 longest prime /7 · 9–10 made points in own home board /6 · 11–12 back checkers (in the opponent's home board) /15 · 13–14 bar /15 · 15 race flag (1 iff `max_own_r + max_opp_r < 25`, i.e. no contact; bars count as r=25) · 16–17 directly exposed blots /15 (blot with an opposing checker or bar checker 1–6 pips behind it in that checker's direction) |

---

## plakoto_std_encoder.py

`PlakotoStdEncoder(config)` — version `PLAKOTO_STD_V1 = "plakoto_std_v1"`, the default encoder of the `plakoto_standard` variant (`StandardPlakotoRules.make_encoder`; any other version string falls through to `BoardEncoder`). It composes an unmodified `BoardEncoder(config, UNARY_V3)`: output `[0 .. 485]` is exactly the `unary_v3` vector, followed by 8 features (current player's perspective; a side's "start" is its own starting slot, White 1 / Black `board_size`). **`input_size` = 486 + 8 = 494.**

| Index | Feature | Value |
|---|---|---|
| 486 / 487 | our / their mother still on start (≥1 own checker on own start, pinned or not) | 0/1 |
| 488 / 489 | our / their mother pinned (opponent owns that start slot with the checker under it) | 0/1 |
| 490 / 491 | our / their checkers on own start | `/ pieces_per_player` |
| 492 / 493 | we / they have borne off ≥ 1 (safe from a bear-off double loss) | 0/1 |

Mirror-symmetric like `unary_v3` (colour-swapped reflected board, other side to move ⇒ identical vector). ~1µs over `unary_v3` (one extra alloc + copy).

---

## handicap_encoder.py

`HandicapEncoder(config)`: version `UNARY_V3_HC1 = "unary_v3_hc1"`, the default encoder of the `plakoto_hc` variant (the ONE handicap-aware house-Plakoto model, #148 E3). `PlakotoHandicapRules.make_encoder` builds it for `unary_v3_hc1`; any other version (`unary_v3` for gold_v11) falls through to `BoardEncoder`. Mover's perspective throughout. **`input_size` = 486 + 52 + 68 = 606.**

| Range | Content |
|---|---|
| 0–485 | the unchanged `unary_v3` vector (`BoardEncoder`); a stack above `pieces_per_player` saturates its unary at 15 instead of spilling into the next slot (`BoardEncoder` clamps since #148) |
| 486–537 | overflow: per mover-perspective slot s = 0..25 (same slot order as the unary block), two units `[count ≥ 16, count ≥ 17]`. With the prefix this is a capacity-17 unary encoding, laid out so the prefix stays byte-identical |
| 538–571 | own (side to move) handicap block, 34 features |
| 572–605 | opponent handicap block, 34 features |

Per-side block (offsets): `+0` overshoot bear-off; `+1..+24` safe-point one-hot at index `p` (p = that side's own point number, 1 = its start; all zero = none); `+25` `(checkers − 15)/2`; `+26..+29` one-hot of checkers 13/14/16/17 (all zero = 15); `+30` `(6 − home)/3`; `+31..+33` one-hot of home 5/4/3 (all zero = 6). A plain `Board` has no `checkers` attribute and leaves the block zero; so does a `HandicapBoard` with no active lever.

**Invariant:** every feature after the prefix is 0 in a normal game, so a net whose columns 486+ are zero computes exactly the unary_v3 net (the warm start), and normal-game values depend only on the shared weights, whatever the new columns learn. Swift port (P3b) needs the same layout.

---

## handicap_model.py

Warm start of the handicap model. `widen_input(evaluator, new_input_size)` copies the net with `layers.0.weight` extended by zero columns (biases and every other layer unchanged). `init_handicap_model(source, out, config)` loads a `plakoto`/`unary_v3` checkpoint (refuses other variants or encoders, and a config whose `hidden_sizes` differ), widens it to `HandicapEncoder.input_size`, and saves it as `plakoto_hc`/`unary_v3_hc1` without optimizer state. CLI `main.py --config config/config-handicap.yml handicap-init [--from models/gold_v11.pth] [--out P] [--force]`; the plateau driver runs it on its first start (`plateau.warm_start_from`). Measured on gold_v11: max |Δ value| over normal positions 1.2e-7 (float32 summation order only), identical move choices (`tests/ai/test_handicap_model.py`).
## fevga_encoder.py

`FevgaEncoder(config, version="fevga_v1")` encodes a `FevgaBoard` (24 points, 6-point homes only) from the mover's perspective, indexed by the **mover's path index** p = 1..24 (White p = slot; Black p = slot−12 / slot+12). The colour flip is therefore a rotation by 12, and a position and its colour-swapped twin (colours exchanged, every checker moved to the same path index of the other colour, borne-off swapped) give identical vectors (unit-tested). `input_size = 24·(1+P) + 2 + 20` = **406** for P = 15 checkers; float32, all values in [0, 1]; ~20µs per call.

| Index | Content |
|---|---|
| `(p−1)·16 + 0` | owner bit of mover path point p: 0 = ours/empty, 1 = theirs |
| `(p−1)·16 + 1..15` | unary count of the checkers on p |
| 384 / 385 | our / their borne-off `/ P` |
| 386 + 0 / 1 | our / their pip count (remaining path distance, Σ 25−p) `/ (24·P)` |
| 386 + 2 | pip difference `0.5 + (ours − theirs)/(2·24·P)` |
| 386 + 3 / 4 | our / their checkers still on the start point (path 1) `/ P` |
| 386 + 5 / 6 | our / their unlocked flag (checker at own path ≥ 14 or borne off) |
| 386 + 7 / 8 | our / their number of held points `/ P` |
| 386 + 9 / 10 | our / their longest run of held points consecutive in the **opponent's** path, `min(run,6)/6` |
| 386 + 11 / 12 | same, restricted to the part of the opponent's path in front of the opponent's rearmost checker |
| 386 + 13 / 14 | opponent-held points among the 6 / 12 points ahead of our rearmost checker, `/6` / `/12` |
| 386 + 15 / 16 | the same for them (our held points ahead of their rearmost checker) |
| 386 + 17 / 18 | our / their checkers in the final quadrant (path 19–24) `/ P` |
| 386 + 19 | race flag: 1 iff neither side has an opposing checker ahead of its rearmost checker |

Per-side features are computed by one helper applied to (ours in our path, theirs in our path) and to the rotated pair, which is what makes the symmetry exact. `RuleSet.make_encoder` for `fevga` returns this class; unknown versions raise `ValueError`.

---

## board_evaluator.py

### Auxiliary heads (#106)

`BoardEvaluator(input_size, hidden_sizes, aux_heads=0)`: with `aux_heads > 0`, an extra `Linear(last_hidden, aux_heads)` (`self.aux_head`, deliberately NOT in `self.layers` so legacy layer-name migration and the Core ML trace of `forward` are untouched) predicts side targets from the shared trunk. `forward_aux_logits(x)` returns `(main_logit, aux_logits)` in one trunk pass; `forward` / `forward_logits` are unchanged and ignore the head. Targets (computed in `_ingest_trajectory` from end-of-game fields in the trajectory dict, mover's perspective): col 0 = does the game end by pinning the start point; col 1 = final borne-off margin normalized to [0,1]. Loss adds `aux_loss_weight × BCE(aux)`. Checkpoints store `aux_heads` in metadata; `load_agent_from_checkpoint` rebuilds the head, and `main.py train` loads older checkpoints with `strict=False` (head starts fresh; the Adam group mismatch makes the optimizer start fresh too).



`BoardEvaluator(input_size, hidden_sizes)` is a simple feed-forward neural network (MLP) that outputs a single win-probability scalar in [0, 1].

**Architecture**: fully-connected layers with ReLU activations on all hidden layers, no activation on the output layer. Layers are stored in `self.layers` as an `nn.ModuleList`. The final layer has output size 1.

Construction: `sizes = [input_size] + hidden_sizes + [1]`; one `nn.Linear(sizes[i], sizes[i+1])` per adjacent pair.

**Two forward methods**:
- `forward(x)` → sigmoid probabilities; used by `Agent` at inference time.
- `forward_logits(x)` → raw pre-sigmoid logits; used by the training loop with `F.binary_cross_entropy_with_logits` for numerical stability (avoids sigmoid-then-log rounding).

`self.hidden_sizes` is stored as a plain list on the instance so checkpointing can save and restore the architecture.

---

## checkpoint_io.py

Handles saving and loading model checkpoints. The canonical entry point for loading is `load_agent_from_checkpoint(path, config, device)` which returns a ready-to-use `(Agent, meta)` pair — never construct an `Agent` manually from a checkpoint. When `use_bearoff_db` is true in config, it also attaches the bear-off DB to the returned `Agent`, so standalone consumers (eval-gold, play, lookahead-eval) get exact race play for free.

**Variants** (#136): `load_agent_from_checkpoint` reads `variant` from the checkpoint (missing → `plakoto`, `VARIANT_LEGACY`), calls `check_checkpoint_variant(meta, config, path)` (raises `VariantMismatchError`, a `ValueError`, when it differs from `config.get_variant()`), builds the encoder with `get_ruleset(variant).make_encoder(config, version=encoder_version)`, attaches the bear-off DB only if the ruleset `supports_bearoff_db`, and passes the ruleset to the `Agent`. **Compatible variants** (#148 E3): a RuleSet may list `compatible_checkpoint_variants` (`plakoto_hc` lists `plakoto`). Such a checkpoint passes the variant check under that config, and the agent gets the *config's* (superset) ruleset — so gold_v11 under `config-handicap.yml` plays and searches by the tier-2 rules — with the encoder built for the checkpoint's own `encoder_version` (`unary_v3`). The reverse (a `plakoto_hc` checkpoint under a `plakoto` config) still raises.

**Checkpoint format (format_version=2)**: a dict saved by `torch.save` containing:
- `state_dict`: network weights
- `variant`: RuleSet name from `config.get_variant()` (absent in pre-#136 checkpoints ⇒ `plakoto`)
- `network_type`: always `"mlp"` currently
- `encoder_version`: one of the three version strings from `board_encoder.py`
- `hidden_sizes`: list of ints
- `board_spec`: `{board_size, pieces_per_player, home_size}` from config
- `optimizer_state_dict`: Adam optimizer state (None for format_version=1)
- `format_version`: int (1 = no optimizer state, 2 = with optimizer state)

**Legacy plain state_dict** (format_version=1 or pre-format): just the `state_dict` tensor dict with no wrapper. Detected by the absence of a `"state_dict"` key.

**Legacy layer name migration** (`_migrate_state_dict`): old checkpoints used `fc1.weight/bias` … `fc4.weight/bias`; new code uses `layers.0.weight/bias` … `layers.3.weight/bias`. Migration happens automatically on every load if any key starts with `"fc"`.

**`save_checkpoint(path, evaluator, config, optimizer=None)`**: saves format_version=2 always, tagged with the config's `variant` and that ruleset's `default_encoder_version`. Optimizer state is included if `optimizer` is provided.

**`load_state_dict(path, device)`**: lower-level function that returns `(migrated_state_dict, meta_dict)`. Used internally and by the training loop to load optimizer state without constructing a full Agent.

---

## bearoff.py

Exact equity for pure-race positions. Once a Plakoto position has **no pinned checkers anywhere and every stack inside its owner's home quadrant**, no future contact is possible and the game is an exactly solvable race — the net's estimate can be replaced with ground truth.

**One-sided database** (`BearoffDB`): a state is a count-tuple `(c_1..c_6)` — `c_d` checkers at distance `d` from the bear-off slot, `sum ≤ 15` — giving C(21,6) = 54,264 states (the same DB serves both colors; distances are color-agnostic). For each state, `pmf[row]` holds the exact probability distribution of the number of rolls needed to bear everything off under **roll-minimizing play** (the standard one-sided approximation; truly equity-optimal play can depend on the opponent, but the error is negligible).

**Build algorithm** (`BearoffDB.build`): states are processed in increasing-pip order, so every non-pass successor is already solved. For each state and each of the 21 weighted dice outcomes, move enumeration is **delegated to `domain.move_generation.legal_moves` on a synthetic one-sided board** (Black checkers on points 1..6, bear-off slot 0) — this guarantees the DB replicates the engine's exact rules, including *exact-die bear-off*, which means a race can stall on pass rolls. The chosen successor is the one minimizing exact expected rolls (`exp_rolls`, computed untruncated via `E = (1 + Σ w_r·E_succ) / (1 − p_pass)`). Pass rolls keep the state unchanged and are folded in closed form: `P(s,n) = base[n] + p_pass·P(s,n−1)`. The pmf is truncated at `N_MAX = 128` rolls (exact-die bear-off makes the worst states very slow — 15 checkers at distance 1 average ≈39 rolls with a geometric pass tail); the build raises if total truncated mass exceeds 1e-6. Build takes a few minutes; the result is cached as compressed npz (`models/bearoff_db.npz` by default, `format_version=1`) and `load_or_build()` loads the cache when present. **The trainer builds the DB eagerly before spawning workers** so the (non-atomic) cache write happens exactly once.

**Two-sided win probability** (`win_prob_on_roll(me, opp)`): exact P(player on roll wins) = `Σ_{n≥1} pmf_me[n] · (1 − cdf_opp[n−1])` — I win iff I finish on my n-th roll and the opponent still needs ≥ n. Terminal edges short-circuit (`sum(me)==0` → 1.0, `sum(opp)==0` → 0.0).

**Race detector** (`race_state(board)`): single pass over points 1..board_size; returns `(white_counts, black_counts)` by distance, or `None` if any checker is pinned or outside its owner's home. White's distance at point `i` is `board_size+1−i`, Black's is `i`. **Handicap gate** (#148 E3): a board whose `bearoff_exact` is False (`domain.handicap.HandicapBoard`: overshoot bear-off on either side, more than 15 checkers, or a home larger than the quadrant) is never a DB race (`None`). A smaller home is exact (`is_home` only reports a race once every checker is inside it, and from there the DB's moves are the same); fewer checkers are just smaller states; a safe point cannot matter in a contact-free race. Plain boards have no attribute (`getattr` default True).

**Value hook** (`exact_value_on_roll(board, persp_is_white, db)`): returns the exact win probability of the perspective player *assuming they are on roll* — deliberately the same quantity the value net answers for an encoded position — or `None` outside exact races (or when `db is None`). All integration points (agent leaf evals, TD targets) call this and fall back to the net on `None`.

Config knobs: `use_bearoff_db` (default true) and `bearoff_db_path` (default `models/bearoff_db.npz`). `config-test.yml` disables it to keep tests fast.

---

## net2net.py

Function-preserving MLP widening for capacity expansions (`python main.py expand-net --to 512,256,128 [--checkpoint X] [--out Y] [--noise 1e-3]`). Used when the net has converged to the fixed point of its training signal at its current capacity: widening lets training continue from the same playing strength instead of from scratch (the [128,64] → [256,128,64] expansion preceded gold_v9).

`widen_evaluator(evaluator, new_hidden_sizes, noise_std, seed)`: per hidden layer, each new unit copies an original unit (identity for the first `old_n`, uniform-random duplicates for the rest); the next layer's columns are divided by each source unit's duplicate count, so every pre-activation — and hence the output, exactly, under ReLU — is unchanged. Gaussian noise (`noise_std`) on the duplicated rows breaks the symmetry so copies diverge during training; with `noise_std=0` preservation is exact (unit-tested to 1e-6). Layer count must match and layers can only grow.

`expand_checkpoint(in_path, out_path, new_hidden_sizes, config, ...)`: loads via `load_state_dict`, refuses non-current encoder versions, widens, saves via `save_checkpoint` **without optimizer state** (Adam starts fresh on resume; the trainer's shape guard would skip a stale state anyway), and prints the max output deviation over 512 random inputs as verification. After expanding, set `hidden_sizes` in `config/config.yml` to the new sizes before training (and consider resetting `optimizer_steps` in `training_state.json` to re-enable LR warmup).

---

## rollout_lab.py

Offline improvement pass (issue #80) targeting compute at positions where the net is most likely wrong. Three phases, orchestrated by `run_rollout_lab()` and exposed as `./run.sh rollout-lab` / `python main.py rollout-lab`:

1. **Mine** (`mine_games`): greedy 1-ply self-play games with the current checkpoint. Every `sample_every`-th non-race pre-roll state gets two values: `V_net(s)` (static net eval, mover perspective) and `V_search(s)` (`state_search_value`: expectation over the 21 weighted dice outcomes of the best 1-ply move score, exact bear-off equity at race leaves; a pass roll contributes `1 − V(board, opponent)`). The residual `|V_search − V_net|` measures the net's self-inconsistency — a TD-error magnitude under the net's own policy. Pure-race states are skipped (they already train on exact targets).
2. **Label** (`label_positions` / `rollout_value`): two modes. `rollout` (default): the top-`top_k` residual states are labeled by `rollouts_per_position` Monte-Carlo playouts under the greedy 1-ply policy (both sides). A playout returns as soon as the position becomes an exact race — the bear-off DB equity stands in for the rest of the game — or a side wins; a `max_plies` guard (default 1000) falls back to the net value. Labels are mean returns from the mover's perspective. Rollouts run on `board.clone()`; the mined board is never mutated. `search2` (`--label search2`): deterministic depth-2 expectimax state value (`state_search_value(move_plies=2)`) — a TreeStrap-style policy-*improvement* label, useful once 1-ply-policy rollouts stop disagreeing with the net (~2 s/position; rollout count is ignored).
3. **Fine-tune** (`fine_tune`): Adam + BCE-with-logits on the labeled set at small LR (default 1e-4, 2000 steps). Each minibatch is half labeled positions, half **anchors** — the non-top mined states pinned to their own pre-fine-tune net values — so the net only moves where rollouts disagree with it (a cheap trust region against catastrophic forgetting). Sets `.train()` for the duration and restores `.eval()` in a `finally`.

Parallelism: `run_rollout_lab` splits mining+labeling across `num_workers` spawn-context processes (`_worker_mine_and_label`); each worker loads its own agent from the checkpoint, keeps its local top `top_k/num_workers` (approximate global top-k), and returns flat numpy arrays — `Board` objects never cross the process boundary. The labeled dataset is cached next to the candidate (`*_dataset.npz`) so fine-tune variants can re-run without re-mining.

The candidate checkpoint is the **source payload with only `state_dict` swapped** — optimizer state and metadata are preserved so a promoted candidate resumes TD training like any mid-run checkpoint. Promotion is gated in `main.py`: head-to-head vs the source checkpoint (`evaluate_against_gold`, `--gate-games` per color); the candidate is only promoted (with `--apply`, after a one-sided z-test at p < 0.05) and the source is backed up first.

CLI knobs: `--games 600 --top 4000 --rollouts 64 --steps 2000 --lr 1e-4 --workers 6 --gate-games 2000 --label rollout|search2 --checkpoint trained_model.pth --out models/rollout_candidate.pth --apply`.

---

## seed_pool.py

Seeded-start self-play (issue #83, experiment E9): a coverage lever. Pure self-play funnels every game through the same opening distribution, so the states where the net is least self-consistent are visited too rarely for TD to fix them. This module builds a pool of those states offline and lets self-play start a configurable fraction of games from them. Both sides still play the current policy from the seed onward, so the learned values keep their on-policy meaning (unlike league play, which changes the value definition).

**Build** (`build_seed_pool`, exposed as `python main.py seed-pool`): reuses `rollout_lab.mine_games` across `num_workers` spawn-context processes (`_worker_mine_seeds`) — greedy 1-ply self-play, every `sample_every`-th non-race pre-roll state measured for residual `|V_search − V_net|`. Boards are flattened to plain arrays (`board_to_arrays`: `n` int16, `color` int8, `pinned` bool, two borne-off counts) so no `Board` objects cross the process boundary. The global top `top_k` by residual is saved to a compressed npz (default `models/seed_pool.npz`, gitignored) together with `mover_is_white` and the residuals.

**Consume**: when `selfplay_seeded_fraction > 0`, each worker (and the trainer's local path) loads a `SeedPool` once; `play_one_game_record` then starts that fraction of games from `SeedPool.sample()` — `board_from_arrays` reconstructs the board and the stored mover becomes the player to move — instead of `Board.initial`. Sampling uses the worker's seeded global `random` so runs stay reproducible. The trainer validates the pool file exists at construction (fails fast with a build hint); trajectories, TD ingestion, and λ-returns are unchanged — seeded games are simply shorter.

CLI knobs: `--games 600 --every 2 --top 8000 --workers 6 --checkpoint trained_model.pth --out models/seed_pool.npz`. The pool is static for a run; rebuild it from the latest checkpoint between runs to track the net's current weak spots.

---


## td_lambda_training.py

Contains the training loop (`TdLambdaTraining`), the replay buffer (`ReplayBuffer`), and the λ-return computation (`compute_lambda_returns`).

### ReplayBuffer

Ring buffer of `(encoded_state, target)` pairs stored in pre-allocated numpy arrays of shape `(capacity, state_dim)` and `(capacity,)`. Writes via `push(state, target)` or `push_many(states, targets)` advance a cursor modulo capacity. `sample(batch_size)` returns uniformly random rows. `len(buffer)` is the number of valid entries (saturates at capacity). Not persisted across restarts.

### compute_lambda_returns

Pure function, no side effects. Takes:
- `values`: shape `(T+1,)` — bootstrap win-probability estimates from the network for all states in the trajectory
- `movers`: shape `(T,)` bool — True if White moved at step i
- `terminal_winner_white`: who won
- `lambda_`: TD(λ) decay
- `terminal_value_white` (optional): `ruleset.terminal_value(final_board, WHITE)`; None ⇒ 1.0/0.0 from the winner

Returns `targets` of shape `(T+1,)`. For each non-terminal state `i`, computes the forward-view λ-return from mover_i's perspective:

```
G^λ_i = (1−λ) · Σ_{n=1..N-1} λ^{n-1} · G^(n)_i  +  λ^{N-1} · G^(N)_i
```

where `G^(n)_i = U(i+n, mover_i)`: the bootstrap value at step `i+n` converted to mover_i's perspective. `U(j, mover_i) = V[j]` if `mover_j == mover_i`, else `1 - V[j]`. For the terminal step `G^(N)_i` = the terminal value from mover_i's perspective (`tv_white` or `1 - tv_white`; 1/0 for a plain win/loss). The post-terminal state (index T) gets the loser's terminal value `min(tv, 1 - tv)` (0 for `max_points == 1`). `_ingest_trajectory` passes the trajectory's `terminal_value_white`.

### TdLambdaTraining

The main orchestrator. Constructed with `(board_evaluator, board_encoder, config, ruleset=None)`; `ruleset` defaults to `config.get_ruleset()` and must match the config's `variant` (workers rebuild it from the config). Self-play/eval games use `game.ruleset.legal_moves`; the gold opponent is loaded via `load_state_dict` + `check_checkpoint_variant`; the gold-eval log path is `gold_eval_log_path` and the verbose last-game log `last_game_log_path` from config. Seeded starts (`selfplay_seeded_fraction > 0`) are rejected for non-Plakoto variants.

**Init**: reads all knobs from config, constructs `ReplayBuffer` and `Adam` optimizer, then calls `_try_load_optimizer_state()` (loads Adam state from `model_save_path`, default `trained_model.pth`; skipped with a message when the saved state's tensor shapes don't match the current architecture), `_load_training_state()` (loads `training_state.json` for game count, epsilon, lambda, optimizer step count), and `_try_load_gold_agent()`. When `selfplay_seeded_fraction > 0` it also loads the `SeedPool` (failing fast if the pool file is missing); when `selfplay_league_fraction > 0` it loads each `selfplay_league_opponents` checkpoint as a frozen opponent agent (workers load their own copies). When `use_bearoff_db` is true (and the ruleset `supports_bearoff_db`), the bear-off DB is built/loaded **eagerly here, before any workers are spawned**, so workers only ever read the disk cache; the trainer's own agent and the gold agent both get it.

**Per-game training cycle** (`train_one_game` or via parallel workers):
1. Play one full self-play game to a real terminal (`_play_one_game_local` or worker), collecting trajectory `{states[T+1], movers[T], exact_values[T+1], terminal_winner_white, terminal_value_white, result_points, plies, game_seconds}`. The starter is `ruleset.starting_player(BLACK)` (random only for `random_starting_player` variants). Weights do not change mid-game. `exact_values` carries the bear-off DB equity for exact-race states (NaN elsewhere), computed at play time so ingest never has to decode boards from encodings.
2. `_ingest_trajectory`: forward-pass all `T+1` states once (eval mode, no_grad) to get bootstrap values; where `exact_values` is non-NaN, **overwrite the bootstrap value with the exact equity** (λ-returns then bootstrap on ground truth, propagating it backward into contact play); compute λ-returns via `compute_lambda_returns`; finally pin the targets of the exact-race states themselves to their exact values; push all `(state, target)` pairs into the replay buffer. Trajectories without an `exact_values` key (or with `use_bearoff_db: false`) train exactly as before.
3. `_train_minibatches`: run `updates_per_game` Adam steps on randomly sampled minibatches from the replay buffer using `binary_cross_entropy_with_logits`.

**Exploration**: `_select_move_self_play` applies ε-softmax: with probability `1 - ε` pick the greedy best move; with probability `ε` sample from a softmax over scores divided by `exploration_temperature`.

**Schedule updates** (called after every game): epsilon decays linearly toward `epsilon_end` over `epsilon_decay_games` games. Lambda decays exponentially toward `lambda_end` over `lambda_decay_games` games.

**LR warmup**: `_current_lr()` implements linear warmup from `0.1·lr` to `lr` over `lr_warmup_steps` optimizer steps. Applied by `_set_lr()` before each Adam step.

**Gradient clipping**: if `max_grad_norm > 0`, the global L2 norm of all gradients is clipped to `max_grad_norm` before the Adam step.

**Serialisation**: `_save_training_state()` atomically writes `training_state.json` (tmp + rename). `save_checkpoint` in `checkpoint_io.py` handles the model.

**Eval** (`_run_eval`): optionally evaluates vs. random agent and/or vs. gold model. Uses a seeded RNG isolated from training RNG; both colour halves replay the same seed (`_eval_series`), so random starters (`ruleset.starting_player(WHITE)`) are colour-balanced too. Wins are credited via `score_for` (draw = ½); `last_eval_points` holds signed points/game, printed when `max_points > 1`. A missing gold file is skipped with a message (log `status=skipped`). Appends results to `training_runs/eval_gold_history.log`.

**Parallel training** (`_run_training_loop_parallel`): spawns `num_self_play_workers` processes via `multiprocessing.spawn`. Each worker gets its own weight queue and pushes trajectories to a shared result queue. After ingesting a trajectory, the trainer immediately sends updated weights back to the worker that produced it (pipelining: workers play ahead of the trainer by one game, incurring a small off-policy lag).

---

## self_play_worker.py

Runs inside a worker subprocess spawned by the parallel training loop.

`worker_main(worker_id, weight_q, traj_q, config_path, hidden_sizes, base_seed)`: entry point. Rebuilds the `RuleSet` from the config file (`config.get_ruleset()` — rule sets are never pickled), then constructs its own encoder (`ruleset.make_encoder(config)`), `BoardEvaluator`, bear-off DB (only if `ruleset.supports_bearoff_db`) (cache load only — the trainer builds it before spawning), and `Agent` (seeded deterministically from `base_seed + worker_id * 9176 + 7`). Loops: read `(weights, epsilon, exploration_temperature)` from `weight_q`, load weights into the evaluator via `load_state_dict`, call `play_one_game_record`, push `(worker_id, trajectory)` to `traj_q`. Stops on a `None` message.

`play_one_game_record(agent, encoder, config, epsilon, exploration_temperature, seed_pool=None, seeded_fraction=0.0, league_opponents=None, league_fraction=0.0)`: plays one full self-play game. When a `SeedPool` is given, a `seeded_fraction` share of games starts from a sampled high-residual position instead of the initial board (see `seed_pool.py`). When `league_opponents` (a list of loaded `Agent`s) is given, a `league_fraction` share of games has one randomly chosen color played by a uniformly sampled opponent at 1-ply greedy with no exploration — league play (#83): diversifies the data-generating distribution at the cost of slightly off-policy values. At each step: roll dice, get legal moves, call `select_self_play_move` (or the opponent's `get_best_move` for its color), apply move, record `(is_white_to_move, encoded_board_after)` plus the position's exact race equity (`exact_values`, NaN outside exact races or without a DB). Returns trajectory dict.

`select_self_play_move` (shared by workers and the trainer's local-game path, which delegates to it): ε-softmax over 1-ply `agent.evaluate_moves` scores. With probability `1 − ε` greedy; with probability `ε` sample from softmax at temperature `exploration_temperature` (always on the 1-ply scores). When `selfplay_2ply_margin > 0` (#90), a greedy decision whose runner-up is within the margin of the best is *escalated*: the top `selfplay_2ply_max_moves` candidates are re-scored at 2-ply and the deep best is played — targeted policy improvement at the ambiguous decisions only, keeping most plies at 1-ply cost.

**Tier-2 mix** (#148 E3): `maybe_handicap_board(game, config)` — with probability `handicap_selfplay_fraction` (default 0 = never touches the rng) replaces the start board by `tier2_board(sample_tier2_specs(random, handicap_lever_probs))`: one random side handicapped, the other none. Called by `play_one_game_record` (when the game is not seed-pool-started) and the trainer's local path. The variant must be `plakoto_hc` (`TdLambdaTraining` raises otherwise); its generator and encoder read the handicap from the board, so the trajectory, exact values and depth-2 bootstrap need nothing else.

Workers always run in `eval()` mode (no gradient tracking). `torch.set_num_threads(1)` prevents thread contention between workers.

---

## evaluator.py

`AIEvaluator` is an older evaluation helper that runs the trained agent (as White) against a `RandomAgent` (as Black) for a fixed number of games and reports win percentage. It is not used by the main training loop; the main loop calls `TdLambdaTraining._evaluate_against_random` directly. This file may be vestigial.

---

## lookahead_eval.py

Parallel validation harness that pits one checkpoint (the gold model) against *itself*, with one side using the time-budget iterative-deepening search and the other fixed 2-ply, to measure whether the deeper search actually wins. Invoked via `python main.py eval-lookahead [total_games] [--workers N]` (or `./run.sh eval-lookahead [total_games]`). The CLI `total_games` argument (default 1000) is split evenly between the two color assignments — i.e. `games_per_color = total_games // 2`.

Both arms share the *same* weights, so each worker loads the checkpoint once and simply calls `get_best_move` two different ways: the **flexible arm** with `time_budget_s` / `relative_cutoff` / `max_branch` (knobs from config), the **2-ply arm** with `lookahead_plies=2`. Which color is the flexible arm alternates between the two halves of the run (`games_per_color` games each) to remove first-move bias.

`evaluate_lookahead_selfplay(config, model_path, games_per_color, num_workers)` builds the full task list of `(flex_color, seed)` games, round-robins them into per-worker chunks, and runs each chunk in a `multiprocessing` *spawn* `Process`. Unlike training there is no weight queue (the model is static). Each worker sets `torch.set_num_threads(1)`, plays its games via `_play_one_game`, and **streams one result per game** (`{win, depth_hist, move_times}`) back through a shared `result_q`. The parent consumes results as they arrive and, every ~1% of the run, prints a live ASCII progress block (`_render_progress`): running win rate with a bar (`_bar`), the depth histogram so far, and an ETA (`_fmt_dur`) derived from wall-elapsed/games-done. This matters because a full run takes hours — the streaming output lets you watch it converge. The final summary adds the Wilson 95% CI, a two-sided binomial p-value vs 0.5 (`_wilson_interval`, `_two_sided_binomial_p`), the full depth histogram (the "how far did it actually look" answer), and avg/median/min/max flexible move time.

Because each flexible move runs the depth-capped search (~5–6s at the default knobs) and a game has ~46 flexible moves, a game takes ~4 min; a full `total_games=1000` run is ~12 hours even on 6 workers — start it yourself rather than expecting it to finish inline.

## paired_eval.py

Variance-reduced head-to-head of two checkpoints A and B via **duplicate dice (common random numbers)**, for resolving small strength differences that a plain head-to-head can't separate from noise. Invoked via `python main.py eval-paired <model_a> <model_b> [num_pairs] [--workers N]`.

Each *pair* k uses one seed `s_k`. The same seed is set (`random.seed`/`np.random.seed`) before **both** orientations, so they draw the identical dice stream:
- o1: White=A, Black=B → winner1 (A won iff winner1==WHITE)
- o2: White=B, Black=A → winner2 (A won iff winner2==BLACK)

with `a_wins_k = [A won o1] + [A won o2] ∈ {0,1,2}` and `d_k = a_wins_k − 1 ∈ {−1,0,+1}`. Sharing the dice cancels luck and playing both sides cancels the ~3pp first-mover edge, so a pair is decided only where the two models actually *disagree*; for near-identical models most pairs cancel to `d_k=0` and the estimator's variance collapses. The test is one-sided on `mean(d_k)`: `z = mean(d_k)·√n / std(d_k)`, significant at p<0.05 iff `z > 1.645`. The win-rate identity `rate = 0.5 + mean(d_k)/2` makes the result comparable to a plain head-to-head percentage. **Invariant** (and unit test): A vs itself yields `d_k = 0` for every pair, since the two orientations are byte-identical deterministic games. `run_pairs(agent_a, agent_b, config, seeds, lookahead)` is the single-process core (tested directly) and returns `(d_k, a_wins_k, a_points_k)` per pair (outcomes via `game.outcome()` + `score_for`: a draw is half a win; `a_points_k` = A's summed signed points; the starter comes from `ruleset.starting_player(WHITE)` on the same seed, so both orientations share it); `summarize(results, max_points=1)` adds the normalized points statistic `pts_mean_d/pts_std_d/pts_z/pts_rate` (d = a_points/(2·max_points); equal to the win statistic when max_points == 1) and `points_per_game`; `_worker` loads both checkpoints once per spawn process and streams these triples to the parent, which prints a live block (running rate, z, decisive ±/tie counts, variance-reduction factor) and a final summary. Bear-off DB stays on (deployment-realistic); races are then identical for both models and cancel automatically.

**Handicapped mode** (#148 E3, `--handicap`, `evaluate_paired(..., handicap=True)`, plakoto_hc configs only): every pair starts from a random tier-2 setup `handicap_specs_for_seed(seed, lever_probs)` (drawn from its own salted `random.Random`, so the dice stream is untouched; `lever_probs` = the config's `handicap_lever_probs`). The handicap stays on its colour in both orientations, so A plays the favoured side in one game and the handicapped side in the other: the statistic measures play quality under handicaps, not the handicap itself. Self-comparison still gives `d_k = 0`. CLI also takes `--seed S` (base seed).

## plateau_driver.py

Unattended "train until plateau" driver for training a variant from scratch with no reference model and nobody watching (#140–#142). Start/resume: `./run.sh --config config/config-<variant>.yml plateau` (caffeinate-wrapped; same as `main.py --config CFG plateau`). Poll: `main.py --config CFG plateau-status`. Settings: the `plateau:` section of the variant config (defaults documented as a commented block at the end of `config/config.yml`, and in `DEFAULTS`).

**Round loop.** Each round (1) writes a derived config `training_runs/plateau_<variant>/stage<N>_config.yml` = user yml + current stage's `overrides` + `gold_model_path: <ladder top>` (or `eval_against_gold: false` before a ladder exists) — the user's yml is never edited; (2) runs `main.py --config <derived> train ceil(round_games / games_per_epoch)` as a subprocess (stdout appended to `training_log_path`; resumes from the config's model/state paths like any train run); (3) runs a paired duplicate-dice eval subprocess (`python -m ai.plateau_driver _eval …` → `paired_eval.evaluate_paired`, summary written as JSON) of `model_save_path` vs the ladder top, `eval_pairs` pairs, base seed `round·1000003`. Before a ladder exists the opponent is a random mover (own RNG so the shared dice stream stays paired; `run_pairs` in spawn workers), `random_eval_pairs` pairs.

**Statistic.** For `max_points == 1` (house Plakoto) everything below runs on the paired win statistic, unchanged. For 2-point variants (`settings["max_points"]` from the variant's `RuleSet`) `decision_stats` swaps in the paired **points** statistic from `paired_eval.summarize(results, max_points)`: per pair `d_k = a_points_k / (2·max_points)` (A's summed signed points over both games, normalized to [−1, 1]), `rate = 0.5 + mean(d)/2` = normalized equity — so promote/plateau thresholds keep their scale. With `max_points == 1` the two statistics coincide exactly (draw = 0 points = half a win). The bootstrap gate vs random stays on plain win rate (an equity threshold vs random would depend on the gammon rate). Round records carry `metric`, `win_rate` and `ppg` (avg points/game); log lines and `plateau-status` show both.

**Decisions** (pure functions `decide` / `should_promote` / `plateau_check` / `pool_results`, unit-tested):
- *Bootstrap:* no `<variant>_gold_v*.pth` yet → promote `_gold_v1` once rate vs random ≥ `random_promote_winrate` (0.90). That rate (and its game count) is recorded per round as `vs_random`.
- *Promotion:* paired one-sided `z ≥ promote_z` (2.0) **and** `rate ≥ promote_min_winrate` (0.52) → copy the model to `_gold_v{K+1}` (K = highest version on disk; `open(…, "xb")`, never overwrites) and reset the streak. Later evals and the trainer's own gold eval point at the new top via the derived config.
- *Plateau:* every non-promoting round vs the top joins the streak. The streak's per-round summaries are pooled exactly via sufficient statistics (`n`, `Σd`, `Σd²` reconstructed from `num_pairs`, `mean_d`, `std_d`), giving pooled edge `= mean(d)/2` (win-rate minus 0.5) and `SE = std(d)/√n / 2`. Plateau iff `len(streak) ≥ patience` (4) **and** `edge + plateau_ucb_z·SE < min_edge` (1.645, +1.5pp). So the stop requires power: with few pairs the UCB stays wide and the run continues; the streak keeps growing (and gaining power) until the bound clears or a promotion resets it. Between-round differences in the candidates inflate the pooled variance (conservative). A stage also ends at `max_rounds` rounds (200) without a plateau.
- *Stages:* `stages: [{name, overrides, round_games?}]` (empty → one stage; a stage's optional `round_games` replaces the global one for that stage). A stage end advances to the next stage (ladder kept, streak reset); the last stage's end finishes the run, then the final model is measured vs random over `final_random_eval_pairs` pairs and a verdict line is written.

**State / resume.** Everything lives in `plateau_state_<variant>.json` (atomic writes): `status` (running/finished/failed), `stage`, `round`, `stage_round`, `phase` (train → eval → decide → … → final → done), `ladder`, `streak`, `rounds` (per-round record: games, opponent, pairs, rate, z, mean_d, std_d, promoted/new_top, vs_random, pooled edge/UCB), `stage_results`, `games_played` (from the trainer's `training_state_path`), `pending` eval result, `verdict`, `error`. Killing the driver at any point and rerunning resumes the exact phase (a kill mid-train re-runs that round's training; mid-eval re-runs only the eval; a promotion's destination is fixed in state before copying). Snapshots found on disk but missing from state are adopted. Human-readable append-only log: `training_runs/plateau_<variant>.log` (one line per round + stage/verdict lines); subprocess eval output in `training_runs/plateau_<variant>/eval_output.log`.

**Robustness.** A non-zero train/eval subprocess is retried `max_retries` (1) times, then `status: failed` with the error and exit 1 (never loops forever). Rerunning after FAILED resets the retry budget and resumes; rerunning after FINISHED prints the verdict and exits.

**Handicap-aware model** (#148 E3, `config/config-handicap.yml`; all settings off by default):
- `warm_start_from: <unary_v3 ckpt>` — on start, with no ladder yet, `_warm_start` runs `init_runner` (default subprocess `main.py --config CFG handicap-init --from SRC --out <ladder>/<variant>_gold_v1.pth.tmp`, then an atomic rename), adopts it as rung v1 and copies it to `model_save_path` if that does not exist. No bootstrap vs random. A failed warm start sets `status: failed`.
- `eval_mode: handicap` — the round eval vs the ladder top passes `mode="handicap"` to the eval runner (`_eval` CLI gets a trailing `handicap` arg → `evaluate_paired(handicap=True)`): criterion (b), progress on handicapped games. The runner is called without `mode` in plain mode (old injected runners keep working).
- `normal_gate_model` (+ `normal_gate_pairs` 2000, `normal_gate_min_rate` 0.49, `normal_gate_z` 1.645) — criterion (a). When a round's handicapped result would promote, phase `gate` runs a plain paired eval of the live model vs this model on NORMAL games (seed `round·1000003 + 500000`, `last_gate.json`); `gate_stats` → `{rate, se = std_d/(2√n), lcb = rate − z·se, pass = lcb ≥ min_rate}` is stored in `pending["gate"]`. `decide(..., gate=)` vetoes a promotion whose gate failed (`gate_blocked`); the round then joins the streak with its handicapped result (so a strong-but-blocked round delays a plateau; `max_rounds` still ends the stage). Round records carry `eval_mode`, `gate`, `gate_blocked`; log lines and `plateau-status` show `normal_gate=… lcb=…` / `BLOCKED`. With a gate model the final phase measures the ladder top vs it on normal games (`normal_gate_pairs`) instead of the live model vs random; `final_vs_random` then also records `opponent` / `model`.
- Phases: train → eval → (gate) → decide.

**Fragile bits.** Pooling assumes `paired_eval.summarize`'s scale (`d_k ∈ {−1,0,1}`, `rate = 0.5 + mean_d/2`); if summaries move to points/draws, update `pool_results`. The random-opponent eval calls `paired_eval.run_pairs` with a duck-typed `get_best_move` mover. Promotion compares `model_save_path` (raw weights, not the EMA shadow).

## handicap_sweep.py

Phase-1 exploration harness for the handicap system (#148). `python main.py handicap-sweep [--games N] [--workers K] [--only kind,...] [--combos a:x+b:y,...] [--no-combos] [--seed S] [--model PATH] [--out PATH.json]` (default model = `gold_model_path`, 500 games/cell, 2 workers, out `training_runs/handicap_sweep.json` + `.md`).

**Cells.** A cell is a tuple of `(kind, intensity)` (`()` = baseline); `default_cells(only)` = baseline + every kind at its `KINDS[k].intensities`, plus `DEFAULT_COMBOS` (or `--combos`). `rules_for(cell, side)` builds the `domain.handicap` rules with `side` disadvantaged.

**Pairing.** `play_pair(agent, config, cell, seed)` plays game A (handicapped = White) and game B (handicapped = Black) on the same seed; White starts both unless `first_mover`. `play_game` draws two uniforms per turn from `random.Random(seed)` (consumed even on a skipped turn) and two per turn from a salted second stream for probabilistic kinds; dice = `rules.roll(...)` (plain: `plain_roll`). The handicapped side therefore gets the opposite half of the same stream in A and B, cancelling dice luck and the first-move edge. 1-ply `get_best_move`; `MAX_PLIES` cap = draw (half credit). With no handicap A and B are the same game, so the baseline is exactly 50% (asserted) and every pair is `h = 1`.

**Stats.** `summarize_cell`: `h_k ∈ {0,1,2}`, rate = mean(h)/2, 95% CI from the per-pair SE (Wilson over games when degenerate), `first_mover_win` (game A White wins), `mean_plies`, `pin_win_frac`, `on_distribution` (all kinds dice/tempo). `to_markdown` sorts by shift vs the baseline. Workers: spawn `Pool`, model loaded once per worker; `agent.bearoff` is the config DB except for geometry cells (`cell_uses_bearoff_db`: its race values assume 6-point homes), where it is None. `DEFAULT_COMBOS` = the house-size × headstart × first-mover combos from phase 1; explicit `--combos` always run (even with `--only`); duplicate cells are dropped. Extra CLI flags: `--md PATH` (markdown output), `--margin M` (reroll margin).

**Tier-1 dice kinds** (concept doc §3; rules in `domain/handicap.py`). Both are bonus kinds: `side` is the disadvantaged colour and the opponent is favoured.
- `weighted_lean:κ` / `weighted_gain:g` / `weighted_hybrid:g` (#261; grids `LEAN_KAPPAS` 0.025–0.15, `GAIN_STEPS_PP` 0.1–0.7 pp per roll, `HYBRID_STEPS_PP` 0.1–0.5, recalibrated for the mirrored bend in #271; they replaced the fixed-β `weighted_dice:β` of E1, whose results stay in `docs/handicap-e1-tier1.md`). **Mirrored (#271):** both sides' rolls are bent — the favoured side's towards its good rolls, the handicapped side's towards its bad rolls by the same per-roll magnitude. Each turn `rules.roll_beta(color, values)` turns the roller's 21 values into β_t (`domain.handicap.turn_beta` for the favoured side: lean κ/max(σ, 1 pp); fixed gain = bisection to E_q[v] − μ = g, capped at 3× fair; hybrid = min of that and 0.3/max(σ, 1 pp); `mirrored_turn_beta` = −turn_beta(−v) for its opponent). `play_game` builds the rules' oracle `agent_roll_valuer(agent, rules)` = `agent.roll_values(board, color, rules.legal_moves)` (it inherits the cell's bear-off-DB setting). On every turn of a weighted cell (`rules.needs_roll_values`, both sides) it computes the 21 values once and passes them to `rules.roll(..., board, values)`, which tilts q(r) ∝ p(r)·exp(β_t·v(r)) and draws by inverse CDF from the turn's *main-stream* uniforms (single uniform `u = (int(6u1)+u2)/6` over the 36 ordered outcomes; the fair inverse CDF of that `u` is exactly `(face(u1), face(u2))`). So strength 0 is the fair game bit-for-bit (tested against a plain game, also with a vanishing strength through the tilted path) and a tilt only moves CDF boundaries. **Value range** (gold_v11, 404 self-play positions): the per-position spread max−min of the 21 values has median 0.06, p10 0.004, p90 0.36; the probability-weighted SD has median 0.014, p90 0.08. The expected per-turn gain is ≈ β·Var(v), so a fixed β barely registers in quiet positions and tilts strongly in sharp ones — the reason for the per-turn β_t modes (#261).
- `rerolls:N` (grid 1–4). Tokens per game from `rules.reroll_tokens(color)`; the loop spends them. Policy `wants_reroll(values, d1, d2, beta, margin)`: reroll while tokens remain and `v(rolled) < E_p[v] − margin`, p = the side's own roll distribution (fair, or tilted by the same β_t if it also has weighted dice), default `REROLL_MARGIN = 0.02`; may reroll several times in one turn. **Alignment:** a reroll draws two uniforms from `_reroll_rng(seed, colour)`, a dedicated per-colour stream; the main stream still advances exactly two uniforms per turn, so every other turn of both games of a pair sees the same uniforms as without rerolls (the q-stream is reused for the rerolled dice). Values are only computed while the side has tokens (or weighted dice). Game dicts carry `rerolls` (used); summaries `mean_rerolls`; traces log `(player, dice, "reroll")` before the replacement roll.
- Cost (1 worker, machine under load): ~0.1 s per pair for baseline/position cells, ~0.3 s for rerolls, ~1.5 s for any cell with weighted dice before #271 (21 batched 1-ply evaluations per favoured turn; mirrored dice rate every turn, so roughly twice that).

**Start-position estimate** (`start_estimate(agent, config, cell)`, concept doc §5): for cells made only of `ESTIMABLE_KINDS` (`first_mover`, `pip_headstart`, `pre_borne`), the net's prediction of the measured rate, computed as the pair is played: per orientation, `v` = the first mover's pre-roll value at the start position (fair mean of `roll_values`), the handicapped side scoring `v` if it moves first and `1 − v` otherwise; mean of A and B. Without `first_mover` that is the roll-off average; baseline = 0.5 exactly. `run_sweep` loads the model once in the main process and writes it as `net_estimate` (JSON) / *net est. %* (markdown; blank for dice cells).

**Tier 2** (#148 E3). Kinds `overshoot:1`, `safe_point:p`, `checkers:n`, `smaller_house:k` and combos (`overshoot:1+safe_point:6+checkers:14`). `default_cells(only, tier2)`: without `--only` the tier-2-only kinds (`TIER2_ONLY_KINDS`) stay out of plain sweeps; `--tier2` runs baseline + the tier-2 grids + `DEFAULT_TIER2_COMBOS` (8 combos for the additive check). Meant for the handicap-aware model: `main.py --config config/config-handicap.yml handicap-sweep --tier2 --model models/plakoto_hc_gold_vK.pth`. `is_handicap_model(agent)` (encoder `unary_v3_hc1`) switches: the bear-off DB on for every cell (`cell_uses_bearoff_db(cell, True)`; the board gate does the rest), tier-2 kinds count as on-distribution and estimable (`is_estimable(cell, True)`: the net's start-position estimate covers them, since the net knows the rules), and the JSON records `handicap_model`. The app table: `ios/scripts/make_handicap_table.py [tier1.json] [out] --tier2 <tier2.json>` merges tier-2 cells keyed like the labels (`a:x+b:y`), `logOddsShift = logit(1 − rate)` of the handicapped side, combined additively like tier 1.

**E1 script** `scripts/run_e1_tier1.sh` (env `WORKERS PAIRS MARGIN SEED OUT FINAL PY`; resumable per run): three `handicap-sweep` runs (position / dice / combos, each with its own baseline) at 1 000 pairs per cell, merged into `docs/handicap-e1-tier1.{json,md}` with an additive log-odds prediction per combination. All 1-ply (the harness has no 2-ply mode).


**Slider calibration (#282)** — what each level of the online shared slider (mode `weighted_gain` = fixed gain, the only weighted-dice mode since 2026-12-06, mirrored, strengths `GAIN_STEPS_PP` = 0.1 / 0.2 / 0.4 / 0.7 pp per roll, cap 3× fair; `server/src/dice.ts`, `HandicapDice.swift`) is worth in each online variant, so an Elo gap can be turned into a recommended level and a weighted-dice match can be rated. (It was first measured for the hybrid mode, 0.1 / 0.2 / 0.35 / 0.5 pp; levels 1–2 measure the same in both modes, levels 3–4 are stronger with fixed gain.)
- **Wrapper.** `VariantWeightedRules(base, specs, roll_valuer)` puts the weighted dice over any variant's RuleSet (`config.get_ruleset()`); everything else is delegated to `base`. It takes weighted kinds only (else `ValueError`), uses `base.max_points` for the `g`/σ-floor scaling exactly like the app and server, and has no rerolls, no first-mover change and no skipped turns. `rules_for(cell, side, roll_valuer, base)` uses it for every non-house-Plakoto base (house Plakoto keeps `make_handicapped_rules`; a test checks that the wrapper and the house rules play identical games). `play_pair` returns `pts` = the handicapped side's signed points over both games (`ruleset.outcome`; a capped game scores 0); `summarize_cell` adds `points_per_game`, `points_se`, `two_point_frac`.
- **Driver.** `scripts/slider_calibration.py run --mode gain [--pairs-per-chunk 500] [--chunks 4] [--workers 6] [--variants ...]` plays levels 0–4 per variant with its gold model (plakoto `gold_v11`, plakoto_standard `plakoto_standard_gold_v7`, portes `portes_gold_v5`, fevga `fevga_gold_v4`; config per variant), 1-ply, the bear-off DB as the variant's config says. Chunk k uses seeds `k·P … k·P+P−1`; chunks are interleaved across variants and written to `training_runs/slider_calibration/<variant>_c<k>.json` (per pair: `seed, h, pts, plies, capped`), so a run resumes per chunk. The baseline is asserted to be exactly 50%. `summarize [--out docs/handicap-slider-282]` pools the chunks: favoured win rate = 1 − mean(h)/2, 95% CI from the per-pair SE, log-odds shift = logit(rate) with its delta-method SE, points/game of the favoured side, and an inverse-variance-weighted least-squares fit through the origin of log-odds vs strength (`fit.log_odds_per_pp`).
- **Into the app and server.** `ios/scripts/make_slider_calibration.py` (rerun `make_handicap_table.py --slider docs/handicap-slider-282.json` after a full table rebuild) makes the per-level log-odds monotone (pool-adjacent-violators; the final data needed none) and writes: the `weighted_gain:<g>` cells of `HandicapTable.json` (house Plakoto in top-level `cells`, the others under `variants.<id>.cells`; `HandicapEstimator` then reports the slider as measured), `server/src/slider-calibration.json` (also `rating.ts`'s per-roll shifts for rated weighted-dice matches), and the shared Swift/vitest fixture `server/test/data/elo-handicap-cases.json` (Python reference values for the Elo math and the recommendation).
- **Results** (fixed gain; 2000 pairs = 4000 games per cell; `docs/handicap-slider-282.{json,md}`). Win % of the favoured side [95% CI], log-odds shift (linear fit), favoured points/game:

| variant | level 1 (0.1) | level 2 (0.2) | level 3 (0.4) | level 4 (0.7) | fit (log-odds per pp) |
|---|---|---|---|---|---|
| plakoto (house) | 57.8 [56.5, 59.2] · 0.316 (0.307) · +0.157 | 64.4 [63.0, 65.8] · 0.593 (0.614) · +0.288 | 77.3 [76.1, 78.6] · 1.227 (1.229) · +0.546 | 89.7 [88.8, 90.6] · 2.164 (2.150) · +0.794 | 3.07 |
| plakoto_standard | 55.4 [54.1, 56.8] · 0.218 (0.160) · +0.178 | 57.1 [55.7, 58.5] · 0.286 (0.320) · +0.248 | 65.7 [64.3, 67.0] · 0.649 (0.639) · +0.534 | 75.2 [74.0, 76.5] · 1.111 (1.118) · +0.876 | 1.60 |
| portes | 52.5 [51.2, 53.9] · 0.101 (0.118) · +0.069 | 55.6 [54.2, 57.1] · 0.227 (0.237) · +0.160 | 61.1 [59.6, 62.5] · 0.449 (0.474) · +0.349 | 70.1 [68.7, 71.5] · 0.852 (0.829) · +0.627 | 1.18 |
| fevga | 56.3 [55.1, 57.5] · 0.254 (0.253) · +0.159 | 61.7 [60.4, 63.0] · 0.477 (0.505) · +0.291 | 73.2 [71.9, 74.4] · 1.004 (1.010) · +0.598 | 85.7 [84.7, 86.8] · 1.793 (1.768) · +1.000 | 2.53 |

  Every CI is within ±1.5 pp. The shift is roughly linear in the strength. The 2-point variants get less per level because `g` is divided by `max_points` (and Portes, a fast race game, has the flattest roll values). In Elo (× 400/ln 10 ≈ 173.7 per unit of log-odds), level 4 cancels about 376 Elo in house Plakoto, 311 in Fevga, 193 in standard Plakoto and 148 in Portes; a larger gap gets level 4 and stays partly uncancelled.
- **Elo side** (`EloHandicap.swift` ↔ `server/src/elo-handicap.ts`, pure): win chance 1/(1+10^(−d/400)); best-of-(2k−1) match ↔ per-game win chance (closed form, inverted by bisection); the recommendation converts the Elo win chance of player A (a match chance when `gamesToWin = k > 1`) to a per-game chance p and picks the slider level whose measured log-odds is nearest |logit(p)| (ties → the lower level), favouring the weaker player. The calibration is per game: ratings kept per best-of-3 need `gamesToWin = 2`.
