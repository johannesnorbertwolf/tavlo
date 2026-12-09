# Automatically discovered, expert-level move explanations for Tavli: research and engineering design

**Scope.** House-rules Plakoto comes first: `models/gold_v11.pth`, encoder `unary_v3`, hidden layers [256,128,64]. The same machinery can be rerun for standard Plakoto, Fevga and Portes.

**Basis.**
- I read the `feat-280-realtime` worktree: `ai/`, `domain/`, `docs/architecture.md`, `ai/REFERENCE.md`, `ios/CLAUDE.md`, `server/CLAUDE.md`.
- I ran seven small read-only probes of the real networks (section 1). Nothing in the repo was changed.

**Confidence tags** used below:
- **[eng]**: straightforward engineering.
- **[likely]**: expected to work, needs tuning.
- **[research]**: genuinely uncertain.

---

## 0. Summary

### The design: three automatic lenses on one executable board language

Each lens checks the others.

1. **Mechanism: what gold_v11 reacts to.**
   - Look at features of its second hidden layer (L2): raw units first, then sparse dictionaries trained on decision contrasts if needed.
   - An LLM names each feature by writing a **program** over the board.
   - A name is kept only if its program reproduces the feature on unseen positions.
2. **Consequence: what actually happens next.**
   - The opponent-roll breakdown (1 ply).
   - Short **paired rollouts with common dice**, scored by a mechanical event grammar (2–16 plies).
   - "Value flow": how the advantage moves between concepts along the future. This is the lens for plans and timing.
3. **Principle: general rules.**
   - An LLM acting as a scientist proposes conditional rules as programs ("when X, prefer moves that Y").
   - The engine tests them on millions of sibling decisions (other legal moves from the same position and roll).
   - Survivors become a strategy book, the mistake taxonomy and drill topics.

### The LLM never reads facts off a board

- **Offline**, it proposes names, programs and principles. All of them are validated by execution.
- **Online**, it only narrates a packet of computed facts, and a claim checker verifies the result.
- Deterministic templates work without any LLM.

### Why this is tractable here (measured)

- Decisions are **not** linear in the input. A linear model over the encoding picks the net's move only 42% of the time.
- They are **sparse and nearly linear at L2**:
  - only 58 of 128 L2 units are ever active;
  - a linear readout of L2 picks the net's move 87% of the time;
  - 3 or fewer L2 units reproduce 70–130% of the value gap in 72% of near-miss decisions.
- So 1–3-reason explanations that are faithful to the net are plausible.

### What not to do

- Train sparse autoencoders (SAEs) on raw positions. They rediscover "who is ahead".
- Use full-game rollouts to explain a gap of a few pp. Measured: far too noisy.
- Let the LLM read the board.

### Cheapest decisive experiment (E0)

About 2 agent-days, under 1 CPU-hour, under $15 of API calls.
- Name the ~20 most decision-relevant L2 units with programs.
- Mine event shifts for 60 mistakes with short paired rollouts.
- Narrate 30 decisions through the claim checker.
- Go/no-go is decided automatically (section 8.1).

### Product shape

- Discovery runs offline on the Mac.
- Each decision is explained on the device, as a new step in the existing background analysis service.
- Narration has three options:
  - **Templates**: all devices, all 5 app languages, offline.
  - **Claude through the Worker** (optional): about 3¢ per explanation on Opus 5.5, about 1.5¢ on Sonnet 5.5, about 0.1¢ on Haiku 5.5.
  - **Apple's on-device model** (optional): paraphrase only, on Apple-Intelligence devices. That excludes the iPhone 13 mini. Greek and Persian are probably unsupported; verify.

### Research-grade uncertain

- Whether the net's features can be named at an expert level, rather than "pip count" and "blots".
- Whether the value-flow plan analysis is stable.
- Whether metrics based on AI students predict that *you* learn from the explanations.

---

## 1. What the network looks like inside (measured)

**How the probes ran.**
- Greedy 1-ply self-play, 25–60 games per probe.
- All legal moves were evaluated the way `Agent` does: the position after the move, valued from the opponent's side.
- Samples are small, so treat the numbers as indicative.

| Probe | Result | Implication |
|---|---|---|
| Live units on post-move positions | L1 255/256, **L2 58/128**, **L3 23/64**. On positions from normal self-play only ~5 L3 units fire, with only **8 distinct L3 on/off patterns** in 5.3k contact positions | The effective net is small. L3 acts as a switch between a handful of "regimes" |
| Other models | gold_v9 shows the same pattern (L2 57, L3 10 alive). The variant nets are healthy: Fevga L2 114 / L3 64, standard Plakoto 103/54, Portes 52/58 | The dead units are specific to the gold_v9/v11 line. The pipeline must not depend on them |
| Output value vs input, across positions | Explained variance (R²): 0.93 for a linear model on the full encoding, 0.69 on the 18 smart features | Variation from position to position is mostly "who is ahead"... |
| ...but picking the net's move among ~23 candidates (2.7k held-out decisions) | Linear on the 18 smart features: 39% match, 1.8pp mean loss. Linear on the full input: 42%, 1.7pp. Linear on L1: 38%. **Linear on L2: 87%, 0.10pp** | Decisions hinge on nonlinear interactions that L2 resolves. So discover concepts on decision contrasts, at L2 |
| How close decisions are | The best two moves are within 0.5pp in 42% of decisions, within 1pp in 57%, within 2pp in 72%. Only 11% have a gap above 5pp | Only explain gaps of 2–3pp or more. Otherwise say "both are fine" |
| Explanation sparsity (1,638 pairs of best move vs a near-miss, 1-ply gap 2–15pp; copy the most-attributed units of the better move into the worse one) | **L2: ~10 units differ between the two positions. 3 or fewer units reproduce 70–130% of the gap in 72% of pairs (median 2); the top 3 recover 82%. Total positive plus negative attribution is 1.7 times the net gap.** L1: 62 units differ, ratio 4.7, median 4 units. Input: ratio 7 | L2 is a natural layer for 1–3 reasons. Pros and cons partly cancel, so also narrate the main con |
| Concentration | 48 L2 units ever appear among a decision's top 3. The top 5 units hold 50% of those slots, the top 20 hold 89%. The top units fire in every game phase (unit 12: 93% / 51% / 64% of early / mid / late positions). The top units' R² on the smart features is 0.30–0.77 (0.58–0.92 linear on the full input) | A small working vocabulary, but the units are reused across phases and need splitting by context. There is decision-relevant structure the smart features do not capture |
| Static (1-ply) vs 2-ply (371 decisions, top 6 candidates) | The 2-ply best differs from the 1-ply best in 28% of decisions, mostly near-ties. For 2-ply losses of 2–5 / 5–10 / ≥10pp, the static gap has the same sign in 94 / 98 / 100% of cases and is 0.91–0.96 times as large (median) | The static evaluation carries most of a real mistake. Lookahead is a correction, though it decides about 6% of 2–5pp mistakes |
| Paired full-game rollouts (8 mistakes of 4–9pp at 2-ply, 200 common-dice pairs each, ~25 ms per playout) | The two games' outcomes differ in 32–46% of pairs, so the standard error is about ±4.5pp. 2 of the 8 mistakes were not confirmed in direction at this sample size | Do not use win/loss rollouts to explain small gaps. Use short-horizon event statistics, and settle doubtful cases with 3-ply search or variance-reduced rollouts |

**Is the net "superposed"?** My inference:
- L2 and L3 are not short of capacity, since most of their units are dead. So classic superposition is unlikely there.
- The units are **mixed by game phase**: one unit is reused in the opening and the bear-in.
- L1 is a dense distributed code.

So start with raw L2 units, conditioned on the regime. Use a sparse dictionary only where a unit resists naming.

---

## 2. What counts as a "why"

In a dice game, "B is better than A" is a statement about two distributions of futures. A sentence can only summarize it. A good summary is:
- **faithful**: consistent with the net's computation and with simulated futures;
- **sparse**: 1–3 reasons that actually move the number;
- **general**: it helps you choose correctly in other positions.

The third property is what makes it expert-level. A strategic principle is an explanation that transfers.

Every explanation follows one chain, and every link is measured:

> move difference → **concept differences now** (mechanism) → **shifted odds of future events** (consequence) → **Δ win chance** (value)

**Target level.** The following is invented to show the level. It is not system output and not a strategy claim.

> "Best was … (+6.1pp). The difference is your 6. The best move adds a third checker aimed at your opponent's start. After it, their last checker on the start gets pinned within 8 turns in 27% of continuations (11% after your move), and that pin ends the game. Your 6 also leaves a checker that 11 of 36 rolls can pin (3 of 36 after the best move). Rule P14, which holds in 81% of similar opening positions: while the opponent still has three or more checkers on its start, keep two builders aimed at it."

**"Its own language" has four layers.**
1. **Primitives.** Rules-level measurements only: geometry, counts, dice reachability, legality, exact bear-off. We write them once. They contain no strategic judgement.
2. **Compositions.** Which combinations matter is chosen by the net's features, by simulated futures and by principle tests, not by a person.
3. **Names.** An LLM proposes them; one is adopted only when its program reproduces what it names.
4. **Library growth.** Helper programs that pass validation become new primitives.

Candid caveat: the set of primitives is an inductive bias. Keep it mechanical and broad, and test that the pipeline rediscovers concepts we already know (section 7).

---

## 3. Concept discovery

### 3.1 The foundation: an executable board language [eng]

**Form.**
- A small typed language stored as JSON syntax trees, side-relative, in the app's notation. Your path runs 24→1, so the opponent's start is your 1-point.
- A Python evaluator works over whole arrays of boards at once; this speed is needed for principle mining.
- A Swift interpreter runs the same programs in the app and is parity-tested like the engine.

**Primitives (rules-level only).**
- **Geometry:** points; zones (home, outer board, opponent home, "within k pips ahead of checker c"); path distance.
- **Occupancy:**
  - count and owner of a point;
  - held point (2 or more checkers), blot, stack height;
  - pins (who pins whom, where);
  - checkers on the start; the last checker on the start.
- **Structure:** runs of held points (primes) per zone, gaps, how spread the distribution is, pip counts, borne-off counts, checkers behind the opponent's furthest checker.
- **Dice-backed (engine calls):**
  - shots on a point: how many of 36 rolls let a side land there legally;
  - escape rolls;
  - probability of having no legal move;
  - **flexibility**: rolls out of 36 that can be played without breaking a given set of points or pins (timing in mechanical form);
  - wasted pips.
- **Bear-off database:** expected rolls to bear off; exact race win chance.
- **Combinators:** arithmetic, comparisons, sum/max/any over a zone, let, if.

**Event grammar** over a trajectory, within k plies:
- any predicate becoming true or false;
- counts: passes, half-passes, pins made or suffered, points made or broken;
- **forced events**: at a decision, *every* legal move breaks a point, releases a pin or leaves a blot (timing pressure, measured mechanically);
- first checker borne off, a pure race reached, the game ending and how (bear-off or start pin).

**Feature bank.** About 1–3k precomputed combinations of primitive, zone and side. It feeds the feature descriptions, the probes and the principle tests.

### 3.2 Methods, ranked

| # | Method | What it yields | Cost | Tag |
|---|---|---|---|---|
| M1 | Raw L2 units, described separately per regime | A first vocabulary within days; tests whether units can be named | minutes, ~$5 | [likely] |
| M2 | Dictionaries at L2 trained on decision contrasts: (a) a TopK SAE on post-move activations with a loss that preserves decisions; (b) a **delta dictionary** on the activation difference between sibling positions (types of move effect); (c) a transcoder from input to L2 (input-side templates drawn as board heat maps) | Splits units that are reused across phases. (b) is directly the vocabulary of "this move does X" | CPU-hours | [research] |
| M3 | Probe-and-erase on the feature bank: linear probes on L2, then LEACE erasure and the resulting change in decisions | A ranked list of mechanical concepts the net *uses*, named by construction | minutes | [eng] |
| M4 | **Forecast meaning**: regress future events (2/4/8/16 plies ahead) on each feature, jointly and sparsely, controlling for value, regime and smart features, over about 10⁶ self-play positions | Each feature's meaning in terms of what it predicts, which carries the long-horizon "why" into its name | CPU-minutes | [likely] |
| M5 | **Principle mining** with an LLM as scientist (3.3) | Rules with measured accuracy and coverage; strategy book; mistake taxonomy | ~$50 plus CPU-hours | [likely] |
| M6 | Clustering into archetypes: regimes (L3 patterns), mistake types (explanation vectors), plan types (value-flow signatures) | Categories of strategy and of mistakes | minutes | [eng] |
| M7 | Interpretability twin (3.5) | Relational concepts with exact attribution; possibly the new playing net | days | [research] |
| M8 | Symbolic regression (PySR) over the feature bank | A fallback proposer for names; compact value formulas per regime | hours | optional |
| M9 | Emergent "reason codes": a teacher network sends a few discrete tokens that let a weak student pick the better move | Optimizes teachability directly, but the codes are often hard to name | days | moonshot |

**M4 needs no extra rollouts.** Each position's own self-play game is one sample of its future. For the top features, the forecast is also checked by board edits plus rollouts.

**Causal check.** Every concept used in an explanation must pass an interchange or patching test. Swap the concept's representation between two positions; the value must move the way the concept predicts.

**M2 details.**
- **Data:** L2 activations for *all* candidate moves (bad moves are where explanations live), plus positions from normal self-play, from weaker gold models and from your games.
- **Dictionary size:** 4–8 times the live width (256–512 entries), with 4–8 active per position.
- **Loss:** reconstruction error plus β·(Δv_net − Δv_reconstructed)² over sibling pairs, computed through the frozen L3 head.
- **Selection criteria:**
  - decision fidelity: the head on the reconstructions picks the net's move;
  - decision sparsity: how many entries explain the gap to within ±30%;
  - whether the entries can be named (section 4).

**M4 is the bridge to plans.** A feature then reads "predicts the opponent passes within 3 turns (+31%) and your start-pin win within 8 turns (+6%)", not only "fires when …".

### 3.3 Principle mining in detail [likely]

**Form.** A principle has three parts:
- a context condition C on the position and roll;
- a preference feature F, measured on the resulting position or on the move;
- a direction.

**Test.**
- Use sibling pairs only: same position, same roll, C holds and F differs. That removes confounding from the position itself.
- Measure:
  - accuracy: how often the net prefers the move that is better on F;
  - coverage;
  - mean stake in pp;
  - exceptions.
- Remaining confounding from the move is handled in two steps. First, condition on other features. Then confirm with a board edit that changing F alone moves the value.

**Loop.**
- The LLM proposes principles, seeded by M1–M4 and by your recorded mistakes.
- The engine scores each one in seconds via the feature bank.
- The LLM sees the counterexamples and adds conditions.
- A principle is accepted at, for example, 75% or higher accuracy, 0.5% or higher coverage and a mean stake of 1pp or more.

**Output.** Principles with example positions. They give:
- an automatically written **strategy book for house Plakoto**;
- the mistake taxonomy ("violated P14");
- drill topics.

### 3.4 The 18 smart features

- **Seed vocabulary.** They are mechanical and already named.
- **Discovery looks beyond them.** Remove from L2 what the smart features predict linearly, or give the SAE 18 fixed entries for them. The measured R² of 0.30–0.77 for the top units says there is something beyond.
- **Recovery benchmark.** Train a small twin without the smart inputs. The pipeline must rediscover pip count, prime length, blots and pins with high fidelity. If it cannot, it will not find subtle concepts either.

### 3.5 An interpretability twin: when, and what shape [research]

**When to build it.**
- If L2 units and dictionaries cannot be named.
- If concepts come out as near-duplicates tied to specific points. MLP features are tied to absolute points; people think relationally ("3 pips in front of their stack").
- If you want explanations that are *exactly* faithful to the model that plays.

**Shape.**
- **Input layer:** 1-D convolutions along the 24-point track. Channels are both sides' checker counts and pin flags, from the mover's perspective, with dilations to cover 6–12-pip ranges.
- **Concept layer:** TopK, so its concepts are relational by construction.
- **Head:** a small gate picks one of about 8 regimes (as gold_v11's L3 already does). Inside a regime the output is a sum of concept contributions, so attribution is exact.
- **Optional:** forecast heads.

**Training.**
- Distil from gold_v11:
  - 1-ply values on all candidate positions;
  - 2-ply values on a subset;
  - a loss on the ranking of sibling moves.
- Use separate scripts. Nothing touches the paused training loop or `.loop_paused`.

**Gate.** Run the existing duplicate-dice `eval-paired` against gold_v11.
- If the twin is within ±0.5pp, it can replace the app's net.
- Otherwise use it only on decisions where it agrees with gold_v11.

Sparse, additive heads usually cost some playing strength; the 2-ply distillation targets may compensate.

---

## 4. Naming and growing the language

### 4.1 Description file per feature

This applies to units, dictionary entries, clusters, events and principles. Each file contains:
- About 12 positions where the feature fires most strongly, diversified and grouped by regime.
- About 8 **minimal contrast pairs**: siblings where the feature changes most while the board changes least. This separates the feature's meaning from its context, which beats strongest-example lists alone.
- The input-side template (transcoder weights or gradient×input) as a heat map over the points.
- Its strongest correlates in the feature bank, both raw and after removing the smart features.
- Its **forecast profile** (M4).
- Its role in the value: pp per unit in each regime, and how often it is among a decision's top three reasons.
- About 6 similar positions where it does *not* fire.

### 4.2 The naming loop

1. **Proposal.** Claude returns 2–3 hypotheses for the feature (Opus 5.5 at high effort, structured JSON output). Each hypothesis has:
   - a name and a one-line summary;
   - a description;
   - a program in the board language;
   - a polarity;
   - "why it matters", phrased via its forecast events.
2. **Scoring.** The engine scores each hypothesis on held-out positions:
   - fidelity: rank correlation or AUROC on about 50k positions;
   - contrast fidelity: does the program's change have the same sign as the feature's change across sibling pairs;
   - **intervention fidelity**: make the edit the program says matters (cover the blot, move the builder) and check that the feature moves.
3. **Refinement.** Counterexamples go back to the model, for at most 3 rounds. Symbolic regression over the bank is the fallback proposer.

Offline calls use the Batch API, which is 50% cheaper.

### 4.3 Acceptance, families and library learning

- **Accept** a name at rank correlation 0.7 or higher (or AUROC 0.85 or higher), with sign agreement on 80% or more of contrast pairs.
- **Otherwise park** the feature as "unnamed". It still counts in attributions as "other factors" but is never narrated.
- **Merge** programs that correlate above 0.9.
- **Fold** location variants into families with a parameter ("blot exposed to k shots on point P").
- **Group** concepts hierarchically by how often they fire together.
- **Library learning:** helper functions the LLM wrote that passed validation become new primitives, so later names can reuse them. This is how the language grows its own abstractions.

### 4.4 Growth and versioning

- Decisions where named concepts explain little of the gap go into a residual pool. Discovery reruns on that pool periodically.
- Concept cards are programs and **do not depend on the model**, so they survive model updates. Only their importance (attribution weights, forecast profiles) is recomputed per model.
- Every explanation packet carries the vocabulary version.
- The vocabulary ships as data, like `HandicapTable.json`, so updates need no app release.

### 4.5 Showing positions to an LLM

- **Notation:** use the app's mover-relative MoveNotation (`64: 13/7^ 8/4`).
- **Lists, not pictures:**
  - `YOU 24:9 13:2 8:1(blot) …` and `OPP …`;
  - pins and the status of each side's last start checker;
  - pip counts and borne-off counts.
- **Computed facts block:** blots with their shot counts, primes, pins.
- **Diagram:** an ASCII board is optional context only. Never ask the model to count.
- **Format test:** generate factual questions about about 500 positions automatically. Adopt a format only at 98% accuracy or better; otherwise narration relies on the facts alone.
- **Rules in the prompt:** put the exact house rules (`rules.md`) in the cached system prompt, because LLM knowledge of house Plakoto is weak.

### 4.6 Languages (en, de, nl, el, fa)

- Names, one-liners and templates are generated offline with a glossary.
- Greek and Persian Tavli terms are proposed by the LLM and checked for consistency by back-translation.
- Native-speaker review is optional, not a pipeline step.

---

## 5. Explaining one decision (played move A vs best move B)

### 5.0 Gate and referee

- Use the app's search depth: 2-ply, or 3-ply for close calls.
- If the gap Δ is under 2pp, say "both are reasonable", plus at most the single biggest difference.
- For gaps of 5pp or more, confirm the direction with 3-ply search and/or variance-reduced rollouts. These subtract the luck of each roll, which `roll_values` and `DiceLuck` already compute.
- If the referee disagrees, say the computer is unsure and make no strong claims. At your strength a real share of "your mistakes" are the net's own; 2 of 8 were not confirmed in the probe.

### 5.1 Move difference

- Split A and B into shared and differing checker paths.
- Run Shapley attribution over the differing parts using hybrid positions. These are valid boards even when the hybrid move would not be legal.
- Example output: "your 6 was fine; the 4 cost 5pp".

### 5.2 Static channel (mechanism)

- **Static gap:** Δ_static = v(B′) − v(A′). B′ and A′ are the positions after the two moves, valued from the opponent's side exactly as `Agent` does.
- **Attribution:** integrated gradients from A′ to B′ over the chosen basis (L2 units, dictionary entries or twin concepts).
- **Error term:** contributions sum exactly to the gap, Σφ + ε = Δ. ε is zero for raw units and is the reconstruction error for dictionaries.
- **Report:** group the contributions into named concepts and report how much of the gap the named ones explain.
- **Why this is nearly exact here:** L2's head is close to linear within its ~8 regimes.

### 5.3 Opponent-roll channel (1 ply)

- **Gap by roll:** Δ₂ = Σ_r w_r [v_B(r) − v_A(r)] over the 21 rolls. This requires `_evaluate_moves_2ply_batch` and its Swift twin to also return the per-roll values and the opponent's best reply.
- **Grouping:** group the rolls by what that reply does, using the event grammar on one ply.
- **Example output:** "11 of 36 rolls let them pin your checker on 7 (3 of 36 after the best move)".
- **When to narrate:** when the lookahead part is at least 30% of Δ₂, or when it flips the sign.

### 5.4 Horizon channel (long-horizon reasons)

- **Paired short rollouts:**
  - about 300 pairs per decision, 8–16 plies deep, both sides playing 1-ply;
  - each pair shares its dice; the bear-off database finishes races;
  - about 3–6 s per decision on one Mac core.
- **Event shifts:** each event's change in probability, with paired confidence intervals and Benjamini–Hochberg correction over about 150–200 events.
  - Event rates are far less noisy than outcomes. A 10pp shift on a 30% base rate gives z of about 2.7 or better at 300 pairs.
- **Concept trajectories:** E_A[c(s_t)] − E_B[c(s_t)] for t = 0…h. A growing gap is a delayed effect; a shrinking one is transient.
- **Value flow [research]:**
  - For a calibrated value, the expected gap stays constant along the future; what changes is *which* concepts carry it.
  - Split the gap at each t into concepts.
  - A plan is the flow, for example "builders aimed at their start" at t=0 turning into "their last start checker pinned" at around t=8.
  - Clustering flow patterns over many decisions gives named **plan archetypes**.
- **Where your examples would appear.** "It pays off later", "extend the wall" and "play slowly to keep your timing" would show up as shifts in forced-break and pass events, not as hand-written rules.

### 5.5 Counterfactual edits

- Try moving single checkers, and covering or uncovering blots, in A′ and B′ (about 400 net evaluations).
- Report the smallest edit that closes at least 70% of the gap.
- Example output: "with your checker on 8 instead of 7, your move would be as good".

### 5.6 Principles

A validated principle that favours B is cited only if one of these holds:
- its feature also carries attribution in 5.2;
- its edit in 5.5 closes the gap.

### 5.7 Choosing the 1–3 reasons

- **Candidates:** named concepts, roll groups, concepts linked to events, edits, principles.
- **Minimal sufficient set:**
  - copy candidates from B′ into A′, and remove them from B′, one at a time;
  - stop when 70% or more of the gap is recovered both ways;
  - at most 3 reasons. This makes the explanation faithful to the net by construction.
- **Tie-breaks**, in order:
  1. share of the gap in pp;
  2. how well the concept's name was validated;
  3. a significant linked event, bundled as "now → later";
  4. relevance to your mistake history;
  5. not repeating last time's lesson;
  6. novelty beyond the smart features.
- **Cons:** mention the main con when the total of positive and negative contributions is much larger than the net gap.
- **No main reason:** if 3 reasons cannot reach 50%, say "no single main reason" and give the top two.

### 5.8 Explanation packet

Schema illustration; the moves and numbers are invented. Every fact has an ID that the narration must cite.

```json
{"variant":"plakoto_house","lang":"de","vocab":"v3","you":"White (path 24->1)",
 "roll":"64","played":"13/7 13/9^","best":"13/9^ 8/2",
 "gap":{"depth":2,"pp":6.1,"referee":"3-ply 5.8pp, same direction"},
 "segments":[{"id":"S1","played":"13/7","best":"8/2","pp":6.1}],
 "reasons":[
  {"id":"R1","concept":"C17","name":"Builders aimed at their start","played":2,"best":3,"pp":3.9,
   "events":[{"id":"E4","what":"their last start checker pinned within 8 turns",
              "played":0.11,"best":0.27,"ci95":[0.09,0.23]}]},
  {"id":"R2","kind":"shots","what":"they pin your checker on 7","rolls_played":11,"rolls_best":3,"pp":1.7}],
 "edit":{"id":"X1","text":"your checker on 8 instead of 7","recovers":0.74},
 "principle":{"id":"P14","accuracy":0.81,"coverage":0.03}}
```

### 5.9 Cost per decision

- **Mac:** static channel under 10 ms, roll channel about 50 ms, edits about 20 ms, rollouts 3–6 s.
- **Device:** reimplement the tiny MLP (about 166k parameters) in Swift with Accelerate.
  - This exposes activations and gradients.
  - It avoids Core ML's per-call overhead inside rollouts.
  - Expect seconds per flagged mistake, as a new step in the existing background analysis service after the 2- and 3-ply passes.
- **Display consistency:** recompute the gap in the explainer, because Core ML numbers may differ slightly from the float32 copy.

---

## 6. Narration

### Contract

- **Input:** the packet.
- **Output:** structured JSON, `{headline, body, claims:[{text, refs[]}]}`.
- **Rules in the cached system prompt:**
  - use only packet facts and cite their IDs;
  - introduce no new numbers or points;
  - "you" means the user;
  - write in the target language;
  - about 80 words at most.

### Checker

The checks are deterministic, with an optional cheap entailment check on top. Each claim must pass all of these:
- it has a reference, and the referenced IDs exist;
- every number and point number appears in the referenced facts (with rounding rules);
- words like "more" and "fewer" match the signs of the facts;
- concept names match the glossary;
- the text is in the requested language.

If a narration fails, regenerate once with the list of errors; if it fails again, fall back to templates. The *reasoning* never depends on the narrator.

### Narrators

| Narrator | Where | Languages | Cost | Role |
|---|---|---|---|---|
| Templates, generated offline per concept, event and principle | every device, offline | all 5 | 0 | default, always available |
| Claude via the Worker | any device, online | all 5 | about 3¢ per explanation on Opus 5.5 (the default model), about 1.5¢ on Sonnet 5.5, about 0.1¢ on Haiku 5.5. Assumes about 3k packet tokens, about 6k cached system tokens and about 800 output tokens including thinking | "explain in more detail"; best prose |
| Apple Foundation Models (on-device, about 3B parameters) | iOS 26 or later, Apple-Intelligence devices only: the M2 iPad yes, the iPhone 13 mini no; context about 4k tokens | English and German; Dutch I believe; Greek and Persian probably not (verify) | 0 | optional paraphrase of templates; not for naming or discovery |

### Server

- **New endpoint** `POST /v1/explain` in the Worker:
  - account authentication;
  - a daily quota per account, via the existing `rate-limit.ts`;
  - a D1 cache keyed by a hash of packet, language, vocabulary version and model;
  - the API key as a Worker secret;
  - streaming responses.
- **CPU budget:** Worker CPU stays in single-digit milliseconds. Waiting on the API call does not count against the free plan's 10 ms.
- **API details:**
  - Opus 5.5 cannot turn thinking off; use effort "low" for narration and "high" offline.
  - Use structured outputs (`output_config.format`) for the claims JSON, since forced tool use is not supported on Opus 5.5.
  - Handle `stop_reason: "refusal"`.
- **Privacy and fair play:** cloud narration needs an updated privacy text and an opt-in. Disable explanations during running online games.

### Cost per game

At about 5 explanations per game:
- Opus 5.5: about 15¢;
- Sonnet 5.5: about 7.5¢;
- Haiku 5.5: about 0.5¢.

The model choice is yours.

---

## 7. Evaluation without your labour

| Property | Automatic metric | Initial target (calibrate in E0) |
|---|---|---|
| Faithfulness: completeness | Error of the attribution sum; share of the gap explained by named concepts | named share 70% or more (median) |
| Faithfulness: sufficiency / necessity | Copy the chosen reasons between A′ and B′; fraction of the gap recovered / removed | 60% / 50% or more (median) |
| Faithfulness: names | Held-out rank correlation or AUROC; contrast sign; intervention fidelity | 0.7 or more / 80% or more |
| Faithfulness: causal use | Interchange interventions on concepts | value moves as predicted in 80% or more |
| Faithfulness: futures | Paired confidence intervals; same top reason across rollout seeds | stable in 80% or more |
| Faithfulness: narration | Checker pass rate; numeric errors | 95% or more; 0 after one regeneration |
| Usefulness: concept policy | A sparse model over differences in named concepts predicts the net's move; also its strength in paired games | 70% or more match, 0.5pp or less mean loss. Baselines: smart-features linear 39% / 1.8pp; L2-linear ceiling 87% / 0.1pp |
| Usefulness: teachability | Learning curve of a small student network with concept inputs vs raw inputs | 3 times fewer samples or better for the same accuracy |
| Usefulness: LLM student | Accuracy choosing between two moves, with vs without the vocabulary and explanations, on held-out archetypes | +10 points |
| Usefulness: **counterfactual simulatability** | Given the explanation for decision d, predict the net on perturbed versions d′ (edits that remove or reverse the stated reason) | +15 points over no explanation |
| Usefulness: specificity | Match explanations to their positions among 4 distractors | 60% or more (chance 20%) |
| Usefulness: shuffle control | Explanations attached to the wrong decision must not help | no better than baseline |
| Novelty | Decision value beyond the smart features and shot counts; share of forecast weight 8 or more plies ahead; an LLM judge flags "standard backgammon advice?" (descriptive only) | 30% or more of the named share beyond the smart features |
| Recall of known insight | (a) Rediscover the smart features on a twin trained without them. (b) An LLM judge matches the discovered set against your four example insights, which you already gave, so no extra work | 12 of 18 or more; 2 of 4 or more |
| Transfer | Port programs to standard Plakoto, Fevga and Portes and measure their decision value there; independent discovery per variant with concept matching; stability across gold_v10, gold_v11 and the twin | descriptive; concepts relevant in 2 or more variants are flagged "general" |
| Ablations | Drop each channel; re-measure the students and specificity | each channel earns its place |
| You (passive, optional) | Luck-free decision loss per move, per archetype, over time (the app already computes it); success rate in concept drills | trend |

Always compare against a **trivial explainer**: the differences in smart features, weighted by a linear model. The machinery must beat it.

---

## 8. Plan

### 8.1 E0: the cheapest decisive experiment

About 2 agent-days, under 1 CPU-hour, under $15 of API calls.

1. **Mistake set.** About 2,000 decisions where a plausible move loses 3–15pp at 2-ply. Sources:
   - older gold models' 1-ply choices, scored against gold_v11 at 2-ply;
   - gold_v11's own decisions where 1-ply and 2-ply disagree;
   - near-misses among the top three moves;
   - your logged games, if you copy the GameLog folder once (optional).
2. **Per decision:**
   - attribution over the raw L2 units;
   - the opponent-roll breakdown;
   - single-checker edits;
   - attribution over the differing move parts.
3. **Rollouts.** For 60 decisions:
   - 300 paired short rollouts, 16 plies deep;
   - scored against a first event library of about 150 mechanical events;
   - with Benjamini–Hochberg correction.
4. **Regimes.** Name gold_v11's 8 L3 regimes.
5. **Naming.**
   - Build description files for the 20 most decision-relevant L2 units, including forecast profiles from self-play futures.
   - Claude names them with programs, in at most 3 rounds.
   - Measure fidelity on held-out positions.
6. **Narration.** 30 packets go through narration and the checker. You also get a report with the 30 explanations to glance at; reading it is not required.

**Automatic go/no-go:**
- **A1 sparsity:** 3 or fewer reasons reproduce 70–130% of the gap in 65% or more of mistakes. The raw-unit probe already gives 72%.
- **A2 nameability:** 8 or more of the 20 units get a program scoring 0.7 or more within their regime.
- **A3 consequences:** 60% or more of mistakes show an event shift of 10pp or more at q = 0.05.
- **A4 integrity:** 95% or more of claims pass the checker.
- **A5 specificity:** it beats the trivial explainer.

**Outcomes:**
- **All pass:** pursue both the mechanism and consequence tracks.
- **A2 fails, A3 and A4 pass:** ship consequence-first. Dictionaries and the twin move to research.
- **A2 and A3 fail:** ship the roll breakdown, edits and move-part attribution, which are still useful, and rethink discovery.

### 8.2 Phases and checkpoints

| Phase | Content | Duration (agent time) | Checkpoint |
|---|---|---|---|
| P0 Foundations | New Python package `explain/` (with CLAUDE.md and REFERENCE.md, per the docs policy): decision dataset, first board language and feature bank, first event grammar, position renderer with its format test, referee tools | 3–5 days | format test at 98% or more |
| P1 | E0 | 2–3 days | A1–A5 |
| P2 Discovery at scale | M2 dictionaries; M3; M4 at 10⁶ positions; M5 principles (about 1–2k hypotheses); naming at scale with library learning; M6 archetypes; M7 twin only if the gate calls for it | 2–3 weeks | **B:** 50 or more validated concepts; concept policy 70% or more / 0.5pp or less; recall 12 of 18 or more; teachability 3 times or better |
| P3 Explainer | Channels 5.0–5.8, value flow, reason selection, packets; full evaluation suite | 1–2 weeks | **C:** sufficiency 60% or more; simulatability +15; stability 80% or more |
| P4 Product | Swift MLP copy, board-language interpreter, event detector and rollouts (with parity fixtures); explain step in `AnalysisService`; templates in 5 languages; Worker `/v1/explain`; "Why?" in review and drill; archetype chips; concept drills; optional on-device paraphrase | 2–3 weeks | **D:** under 20 s background time per mistake on the iPhone 13 mini; narration under 8 s; cost within the quota you set |
| P5 Growth | Rediscovery on the residual pool, your blind-spot profile, strategy book, transfer to other variants, re-validation when a model changes | ongoing | — |

**Codebase touchpoints.**
- **Reused:** `load_agent_from_checkpoint`, `Agent.evaluate_moves` / `roll_values`, `rollout_lab.mine_games` / `state_search_value`, `ai.bearoff`, the seeding conventions of `paired_eval`.
- **Changed:** `_evaluate_moves_2ply_batch` gains an optional per-roll detail return, in both Python and Swift.
- **Server:** a new route following the server's own rule that contract changes touch three places together: `api.ts`, `ServerAPI.swift` and a fixture. Plus a D1 migration for the cache and quota.
- **Vocabulary file:** generated by a script and never hand-edited, like `slider-calibration.json`.

**Compute.** Everything fits on the M3 Mac; the multi-hour runs fit into one overnight run with the lid open.
- 50k self-play games: about 5 minutes on 6 workers.
- 2-ply labels for 200k decisions: about 25 minutes.
- Dictionary sweeps: 1–2 hours.
- Principle tests: seconds each.
- Twin distillation: a few hours, plus a 40k-game paired gate (about 30 minutes at 1-ply).

**One-off research API cost:** about $200–450 in total.
- Naming: about $100–150.
- Principles: about $40–80.
- Student evaluations: about $50–150.
- Templates: about $10.

The only recurring cost is narration.

### 8.3 Risks and how they show up early

| Risk | Early signal | Mitigation |
|---|---|---|
| Features cannot be named (phase mixing, distributed code) | A2 low; mixed example sets; fidelity under 0.5 | Programs per regime, then M2 dictionaries, then the M7 twin |
| Only trivial concepts (pips, blots) | The named share is mostly smart features; principles amount to "make points, avoid blots" | Discover on what remains beyond the smart features; emphasise forecast and long-horizon features; novelty measured per user |
| Reasons are diffuse | A1 fails once units are split into dictionary entries | Concept families; "several small factors" wording; consequence-first |
| LLM confabulation or misreading | Checker failures; format test under 98% | Facts only, cited IDs, template fallback |
| The net is wrong, not you | The referee disagrees; rollouts don't confirm | Uncertainty label; only explain confirmed gaps |
| Rollout noise | Wide confidence intervals in E0 | Short horizons, events instead of outcomes, more pairs offline, luck subtraction |
| Value flow is unstable | The flow changes with the seed or the reference position | Keep it descriptive; fall back to event shifts |
| Device time and heat | The explain step is too slow | Swift MLP, flagged mistakes only, defer when the device is hot (already supported) |
| Greek or Persian quality; on-device model unavailable | Back-translation drift | Templates; cloud narration |
| Cost or abuse | Quota hits | Per-account caps, caching, templates by default |
| Perspective bugs (after your move, the net speaks from the opponent's side) | Mirrored-position tests fail | Parity and mirror fixtures |
| Vocabulary drift on a model update | Fidelity or importance shifts | Programs are model-independent; recompute weights and re-validate |

---

## 9. What you may be missing, and what makes this tractable or not

**At parity with the net, many flagged mistakes are near-ties or the net's own errors.** The referee step and honest uncertainty are part of the product, not polish.

**Explanations teach less than practice.** "Concept drills" close the loop:
- the drill serves fresh positions from self-play where the same concept or principle decides;
- these are found automatically by running the concept's program.

Their success rate, together with luck-free decision loss per move per archetype, is a passive learning measure that needs no labelling.

**Explain the computer's and online opponents' moves too.** Watching strong play is how people learn, and #315 already reviews the opponent's mistakes. Never during a live online game.

**The by-product may be the most valuable artifact:** an automatically written, empirically validated **strategy book for house Plakoto**. Its principles come with accuracy, coverage and example positions.

**The net stores no plans, only values.** Its features encode expectations about the future (M4 reads them out). But "do X now, Y later" only exists in simulated play. That is why the consequence lens is necessary, and why mechanistic interpretability alone cannot deliver "it pays off later".

**Positions you create are off the usual path.** Your moves produce positions self-play rarely visits. Include candidate positions, weaker-model games and your own games in every discovery dataset.

**Variants need their own discovery runs.** The board language must take its geometry from the RuleSet path hooks (Fevga's wrapped path, Portes' bar).

**Tractable because:**
- a tiny, partly collapsed net with decision sparsity at L2;
- a perfect, fast simulator and unlimited data;
- the exact bear-off database;
- existing paired-dice, luck, analysis, review and drill machinery;
- a server that can relay LLM calls.

**Hard because:**
- "why" in a dice game is a statement about distributions;
- most decisions are near-ties;
- the net's internal concepts may be coarse;
- LLMs know little about house Plakoto;
- at your level, the ground truth itself is uncertain.

**Effectively out of reach:**
- *proving* that a narrative is "the" reason. We can only show it is faithful to the defined channels;
- measuring "expert insight" without a human. The AI-student and simulatability metrics are proxies; your own decision-loss trend is the real test, and it is slow.

---

## 10. Prior art and probe scripts

**Prior art** (cited from memory; verify details):
- Tesauro 1992/95: analysis of TD-Gammon's hidden units.
- McGrath et al. 2022: chess concepts inside AlphaZero.
- **Schut et al. 2023/2025: concept discovery in AlphaZero, filtered by teachability and novelty and taught to grandmasters. The closest precedent.**
- Bricken et al. 2023 and Gao et al. 2024: sparse autoencoders, TopK.
- Dunefsky et al. 2024: transcoders.
- Braun et al. 2024: end-to-end SAEs.
- Ameisen et al. 2025: attribution graphs.
- Karvonen et al. 2024: evaluating SAEs with board-game ground truth.
- Bills et al. 2023: neuron explanations written by an LLM and scored by simulation.
- Geiger et al.: causal abstraction and interchange interventions.
- Belrose et al. 2023: LEACE.
- Oikarinen et al. 2023: concept bottleneck models without labels.
- Barreto et al. 2017: successor features.
- Chen et al. 2023: counterfactual simulatability.
- Lazaridou et al. 2017: emergent communication.
- Cranmer 2023: PySR.

**Probe scripts.** They are throwaway scripts in the session scratchpad and may be cleared. Run them from the worktree root with `/Users/j.wolf/tavli/.venv/bin/python`.

| Script | What it measures | Arguments |
|---|---|---|
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_net.py | Activation geometry: dead units, effective dimension, linear R² | games |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_decisions.py | Decision-level linear surrogates and dead units on candidate positions | games, checkpoint, config |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_lookahead.py | Static vs 2-ply gaps | games |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_paired_rollouts.py | Signal-to-noise of paired rollouts | mistakes, pairs |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_sparsity.py | Explanation sparsity, ranking only units that favour the better move | games |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_sparsity_abs.py | Explanation sparsity, ranking units that favour either move, plus the positive-plus-negative vs net ratio | games |
| /private/tmp/claude-501/-Users-j-wolf-tavli/e7202325-41f1-4bde-bbfe-bab10022e486/scratchpad/probe_l2_units.py | L2 units: decision relevance, overlap with the smart features, activity by game phase | games |
