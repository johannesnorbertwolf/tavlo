# Views — SwiftUI rendering layer reference

Reimplementation-grade per-view detail for the SwiftUI rendering layer. The
directory `CLAUDE.md` carries the per-view index and shared conventions; this
file holds the full breakdown. Views own all drawing/aesthetics; pure geometry
lives in the `BoardGeometry` package (engine-free) and game logic in
`TavliEngine`. Views depend on both; neither depends on views.

## BoardView.swift (T3 — static empty board)

Renders the **empty** Caramel board: beechwood frame, mahogany play surface, 24
ivory triangles with tip pips, the slim center bar line, two diamond ornaments,
and (since #31) the two persistent bear-off tray
recesses. No checkers, dice, highlights, or interactivity — those land in later
tickets.

- **Bear-off tray chrome** (#31): a subtle always-present recess on each half of
  the right frame strip (White 25 top, Black 0 bottom; **Fevga #270: Black 0 on the
  *left* strip, bottom half — beside its own diagonally opposite home — and
  `flipped` rotates both 180°**; every board layer (`BoardView`, `CheckersView`,
  `TargetHighlightView`, `MoveHighlightView`, `PlayableBoardView`'s geo/hit-testing)
  passes `BoardLayout.splitTrays(variant:)` to `BoardGeometry`), drawn from
  `geo.point(0/25).hitRect` inset `(4·s, 8·s)` as a rounded-rect (corner `8·s`),
  filled with `trayFill` @ 0.22 + a `trayEdge` @ 0.45 hairline. Slightly larger
  than the T7 gold target box's `(5·s, 10·s)` inset so that box reads cleanly
  *inside* the tray. The Caramel reference has no bear-off art — this is the
  project's tray chrome, giving borne-off checkers and the gold cue a tray to sit
  in. Drawn right after the play surface (below the triangles); it does not
  overlap the diamonds.

- **Single `Canvas`.** `body` is one `Canvas { context, size in … }` with
  `.aspectRatio(1, .fit)`. It builds `BoardGeometry(rect: CGRect(origin: .zero,
  size:))`, which fits a centered square into the available rect, so the board
  stays square at any iPad size and centers on the long axis.
- **Everything scales by `geo.scale`.** All literals (stroke widths, pip radius,
  tile size, font size, corner radius, insets) come from the 900-unit design
  reference `docs/design/tavli/project/Tavli Board.html` and are multiplied by
  `geo.scale`, so a 900×900 rect reproduces the reference 1:1.
- **Draw order** (matches the SVG): frame rounded-rect (3-stop vertical
  beechwood gradient) + faint highlight stroke → inner play surface (2-stop
  mahogany gradient) + soft dark inner edge approximating the SVG inset shadow →
  24 triangles (`baselineLeft → baselineRight → tip`, ivory fill, 2.6pt dark
  round-join stroke) → tip pips (9pt ivory circles, thin dark stroke) at each
  `point(n).tip` → center bar line (`barTop`→`barBottom`, dark, 0.55 opacity) →
  two diamonds at `leftDiamondCenter`/`rightDiamondCenter`. (The italic "TAVLI"
  frame engraving was dropped in #192 with the app's rename to Tavtav.)
- **`drawDiamond`** ports the reference `Diamond` component: dark backing
  diamond, a tessellated tile border (4 sides × 8 tiles; each tile is a 6.8u
  square translated along the edge and rotated `edgeAngle + 45°` via a copied
  `GraphicsContext`, alternating `diamondTileDark`/`diamondTileLight`), an inset
  ivory inner diamond (`inset = 9` → `iw = w − 18`, `ih = h − 14.4`), and a
  central dark dot. Diamond extent comes from `geo.diamondSize`.
- **Wood grain is intentionally omitted.** The SVG uses `feTurbulence`; per the
  design's fidelity caveat we approximate with the flat gradients above.

### CaramelPalette + `Color(hex:)`

`CaramelPalette` is an `enum` of `static let Color`s ported verbatim from the
`CARAMEL` table in the reference. It carries the empty-board colors, the T4
checker colors (`whiteFill/Hi/Ring/Edge/Text`, `redFill/Hi/Ring/Edge/Text`), and
the T7 move-highlight colors (`hl` `#f4b400` — source ring + target frame;
`hlEdge` `#7a5400`; `hlFill` `#f6c623` — the fill-mode target), and the #31
bear-off tray chrome (`trayFill` `#2a1408`, `trayEdge` `#1a0a04`, both applied at
low opacity). `Color(hex: UInt32)` unpacks `0xRRGGBB`. Add later-ticket colors
(dice) here as those views land.

**Dark mode (#191).** Tokens that change in dark are declared
`Color(light: 0x…, dark: 0x…)` (optional `lightOpacity:`/`darkOpacity:`), a dynamic
`UIColor` resolved from the trait collection — so it works in views **and** in `Canvas`
drawing (the `GraphicsContext` resolves it against its environment). The light value is
always the original hex, so light mode is pixel-identical. The dark board is the
"C3 · Espresso + warm text" walnut board from `design/dark-mode/themes.js` (the source of
truth; README "Round 2" + the C table):

| Token | Light | Dark |
|---|---|---|
| `frameTop/Mid/Bot` · `frameHi` | `#e8c089/#d4a466/#a87a3e` · `#f4d6a3` | `#6e4526/#553219/#341c0c` · `#c8904e` (caramel edge) |
| `playTop/Bot` | `#8a4a22/#6a361a` | `#1f110a/#140a05` (near-black) |
| `triangleFill` / `diamondFill` | `#fbeed1` | `#ead09a` (cream-gold) |
| `triangleStroke` / `diamondBorder` / `diamondTileEdge` / `diamondDot` | `#2a1408` / … / `#1a0a04` | `#0a0503` |
| `tipPip` · `barLine` | `#fff5d8` · `#2a1408` | `#fff0c8` · `#a8743e` |
| `diamondTileDark/Light` | `#8a4a22/#f0dab0` | `#6e4526/#d9b77c` |
| `trayRecess` (tray fill as drawn) · `trayEdge` | `#2a1408` @ 22 % · `#1a0a04` | black @ 45 % · black |
| `whiteFill/Hi/Edge` | `#f1e6c8/#fbf3d8/#5a4828` | `#f4e9cd/#fffaea/#3a2d18` |
| `redFill/Hi/Ring/Edge` | `#c0392b/#dc5040/#5e160b/#2a0a04` | `#d7412f/#f0604c/#6a1a0d/#1a0603` |
| `hlBest` (and `hlRoute`) · `hlGhost` (#232) | `#2f7fd1` · `#857f77` | `#4a9bf0` · `#8f8a84` |
| `frameText` (chrome text) | `#3a2510` | `#f4d7a4` |

The amber `hl`/`hlFill`/`hlEdge`, `whiteRing`, and the checker label colours are shared.
The die face (`DiceStyle.ivory`, `DiceView.swift`) is `#f5ead0` / `#efe2c2`.

## CheckersView.swift (T4 — checker stacks)

Renders the checker stacks on top of `BoardView` — a **pure function of board
state**, taking `stacks: [[TavliEngine.Color]]` (per-slot piece colors, indexed
0…25). **Value type on purpose:** the engine `Board` mutates `Point` *reference*
objects in place, so a `[Point]` input is reference-identical across moves and
SwiftUI skips repainting the Canvas — the board freezes while the model advances
(the move-input bug). The `[[Color]]` snapshot (`points.map(\.pieces)`, built once
in `PlayableBoardView` and shared with `SourceRingView`) changes by value, so each
committed move reliably repaints. No highlights, interaction, or animation (later
tickets). Like `BoardView` it's a single `Canvas` +
`.aspectRatio(1, .fit)` building `BoardGeometry(rect:)`, so an overlaid
`ZStack { BoardView(); CheckersView(stacks:) }` shares the same centered-square
fit and the checkers register with the triangles.

- **Stacks** (`drawStack`, porting the reference `Stack`): for **every** slot
  `0…25` with a non-empty stack, draw `min(count, 5)` checkers at
  `geo.checkerCenter(point:slot:)` (slot 0 = base, growing away from the
  baseline). Each checker uses its **actual per-slot color** (`pieces[slot]`), so
  a pinned point shows the trapped opponent checker in its own color at the base
  — the color *is* the distinct rendering (no extra marker). When `count > 5`, a
  **bold** Cormorant Garamond count label (`size r·1.2`) is drawn **centered on
  the owning team's checker** (#46): a pinned point has `pieces[0] != pieces[1]`
  (the trapped opponent sits alone at the base), so the label lands on slot 1 —
  the owner's first checker — instead of the opponent's; otherwise slot 0. It
  uses that checker's text color and no background chip — the number sits
  directly on the disc. Slots 0/25 are the **bear-off trays** (#31): borne-off
  checkers (Black at 0, White at 25 — the board model accumulates them there)
  stack via the same path, full-size discs floating over the right frame strip
  (the strip chrome itself lives in `BoardView`). Same `count > 5` badge, so a
  borne-off stack up to 15 reads consistently with on-board stacks.
- **Checkers** (`drawChecker`, porting the reference `Checker`): wrapped in a
  `context.drawLayer` with a `.shadow` filter (the spec's drop shadow). Inside:
  the disc filled with a radial gradient (`hi → fill`, center `(cx−0.24r,
  cy−0.36r)`, end radius `1.56r`, mapping SVG `cx=0.38, cy=0.32, r=0.78`) + a
  thin `edge` stroke; two concentric `ring` detail circles (`r·0.66` @ 0.85,
  `r·0.52` @ 0.55); and a soft white specular arc approximated by a quad curve
  from `(cx−0.55r, cy−0.35r)` to `(cx+0.55r, cy−0.35r)` (control `(cx,
  cy−0.85r)`), opacity `0.55` white / `0.28` red. All design stroke widths scale
  by `geo.scale`; radius-relative offsets use the scaled `geo.checkerRadius`.
- **`drawCheckerDisc`** (module-level free function) — the drawing kernel shared
  by `CheckersView` and `DraggedCheckerView`. Takes a `lifted: Bool` flag; when
  true it deepens the drop shadow (`radius 8·s`, `y 5·s`, opacity 0.40 vs 3·s /
  2·s / 0.28 for flat) to simulate the checker being raised off the board.
- **`DraggedCheckerView`** (#40) — a single-checker `Canvas` overlay (`.allowsHitTesting(false)`)
  drawn at an arbitrary `location` in board coordinate space, using the lifted
  shadow variant. Rendered above all board layers (including dice) during a drag
  gesture, and again during the snap-back animation after a failed drop.
- **`AIFlightCheckerView`** (#93) — the AI's checker arcing `hop.from → hop.to`
  while `GameSession` publishes an `AIAnimatedHop`. Purely presentational: it
  never touches game state — the engine applies the half-move (and clears the
  hop) when the flight time elapses. Takes the **pre-hop** stacks (the flying
  checker still counted at `from`) and derives the endpoints from
  `geo.checkerCenter`: lift-off at the source's top visible slot
  (`min(count, 5) − 1`), landing at the destination's next visible slot
  (`min(count, 4)`, merging into the 5-stack cap). The path is a quadratic
  Bézier whose control point sits above both endpoints in *screen* space
  (upward whatever the board orientation): `lift = min(24·s + 0.22·span,
  130·s)` over the midpoint. `onAppear` runs `withAnimation(.easeInOut(duration:
  hop.duration)) { progress = 1 }`; a zero duration snaps to the end.
- **`ArcFlightEffect`** (private, #93) — a `GeometryEffect` whose
  `animatableData` is the flight progress: it evaluates the Bézier at `t` and
  builds a `ProjectionTransform` translating the content's center to the curve
  point, scaled about that center by `1 + 0.10·sin(π·t)` so the checker swells
  slightly as the arc crests. A `GeometryEffect` (not an `Animatable` view) so
  the interpolation is guaranteed to drive rendering without re-layout.
- **`FlightDisc`** (private, #93) — the flying disc itself: a small `Canvas`
  (side `2·(r + 16·s)`, padded so the lifted shadow isn't clipped) drawing
  `drawCheckerDisc(lifted: true)` at its center. Anchored at the board origin
  via `.position(x: 0, y: 0)`; `ArcFlightEffect` does all the moving.
- **`CheckerStyle`** maps `TavliEngine.Color → (fill, hi, ring, edge, text)` from
  `CaramelPalette`; engine `.black` → red. `fileprivate` — used by `CheckersView`
  and `DraggedCheckerView` (both in the same file).
- Two `#Preview`s: the start position (over `BoardView`) and a constructed pinned
  point (`setPoint(13, [.black] + .white×6)` — a black checker pinned under a tall
  white owner stack, so the count label must land on the white checker, not the
  black one) plus other tall on-board/borne-off stacks to exercise the count label.

## DiceView.swift (T8 dice — relocated to the board center bar in #46)

The dice. Pure faces driven by explicit values + per-die `used` flags, plus two
session-bound hosts.

- **`usedDiceFlags(values:built:)`** (free helper) — which displayed dice are
  consumed, matched **by the die actually used, not left-to-right** (#46 bug
  fix). The engine has no bear-off overshoot, so a committed `HalfMove`'s die
  value is exactly its signed point delta (`to − from` for white, `from − to`
  for black). For each built half-move it greys the first still-free slot whose
  value matches; duplicate values (a pasch) fall into successive slots. Returns
  a `[Bool]` parallel to `values`.
- **`DieFace`** — one ivory die (`#f5ead0` fill, `#2a1408` edge + pips, faint
  white inner highlight, soft drop shadow); pip positions are the design's
  normalized `PIP_LAYOUTS`. All metrics scale off `size` (default 56). `isUsed`
  greys it (opacity 0.4 + desaturation, animated).
- **`DiceRow`** — pure row of `DieFace`s, driven by explicit `values` + a
  **parallel `used: [Bool]`** array (not a count), so it renders any state in
  previews and greys the die actually consumed.
- **`DiceView`** — binds `DiceRow` to a `GameSession` (a pasch shows four dice;
  `used = usedDiceFlags(values:built:)`); tap runs a brief tumble then
  `session.roll()`, gated on `phase == .awaitingRoll`. Retained for its
  `#Preview`; the live game uses `BoardDiceView` instead.
- **`BoardDiceView`** — the dice on the board's **center bar** (#46, the
  traditional placement, freeing the side rails). A `GeometryReader` builds a
  `BoardGeometry` and lays each `DieFace(size: geo.diceSize)` at
  `geo.diceCenters(count:)` (two side-by-side horizontally; a pasch is all four
  in one horizontal row). Same value-matched greying and tumble-then-`roll()`.
  `.allowsHitTesting(canRoll)` so it claims taps only while awaiting a roll and
  otherwise passes them through to the board beneath — see `PlayableBoardView`
  for why it's a **sibling** of the gesture stack, not inside it.
  **AI dice roll (#93):** the engine sets the AI's dice values up front (the
  search needs them) and publishes `aiDiceRolling` for `aiDiceRollDuration`.
  `.onChange(of: session.aiDiceRolling, initial: true)` — `initial: true`
  because an AI that opens the game starts tumbling before the view appears —
  drives `beginAITumble` / `settleAITumble`: two full rotations easing out over
  the engine's window (`spin += 720`) plus the 0.92 scale dip, while a
  `Task` cycles **random masking faces** (`aiMaskFaces`, two dice, swapped every
  90 ms) so the real roll stays hidden until settle; a pasch reveals its four
  dice only then. The row's rotation is plain `.degrees(spin)` (not gated on
  `tumbling`): both tumbles end on a multiple of 360°, so the settled row
  renders unrotated and no gate-flip can animate a backward unwind. Greying
  still works during the AI's moves because the engine commits each landed hop
  into `moveBuilder` — `usedDiceFlags` greys the used die as each hop lands.
- `#Preview`s: a "Dice — states" matrix over `DiceRow` (normal, each side
  consumed, pasch, partially/fully consumed — including a right-die-consumed
  case demonstrating the #46 fix). (The manual-dice tap-grid, #110, was removed in #174 —
  the human's dice are always rolled: by tap or by auto-roll.)

## PlayableBoardView.swift (T7 — move input + highlighting)

The interactive board: composes the static board, highlight overlays, and
checkers, and turns tap / drag gestures into `GameSession` intents. Binds to a
`GameSession` via `@ObservedObject`; **no game logic lives here** — it only reads
the published view contract (`selectableSources`, `validTargets`, `selectedPoint`,
`game.board.points`) and calls `selectPoint` / `commitHalfMove`.

- **Layer order** (a `GeometryReader` + `ZStack`, bottom → top): an **inner
  `ZStack`** of `BoardView()` → `TargetHighlightView` (below the checkers so a
  fill sits under them) → `CheckersView(stacks:)` → `SourceRingView` (above, so
  the ring haloes the selected stack), carrying the `.contentShape` + board
  `.gesture`; then **`BoardDiceView(session:)` as a sibling above it** (#46 — the
  center-bar dice); then **`DraggedCheckerView`** (floating checker during drag,
  #40), the snap-back overlay, and **`AIFlightCheckerView`** (the AI's arcing
  checker, #93), all above the dice. All layers rebuild an identical
  `BoardGeometry` from the same square fit, so they register exactly; the
  gesture geometry is built from the same `GeometryReader` size. The container
  is `.aspectRatio(1, .fit)`.
- **Display slots (#143)** — every layer works on `BoardLayout.displayStacks` of the live
  board (28 slots: engine 0…25 with trays = borne-off only, plus White/Black bar slots 26/27,
  which `BoardGeometry` places on the centre bar — `lowerBarSlot`/`upperBarSlot`). Sources are
  mapped with `displaySlot(forSource:)` for hit-testing/rings/drag, and back with
  `sourcePosition(forDisplaySlot:)` (trays → never a source) before calling `selectPoint` /
  `commitHalfMove`; targets are identical in both spaces. So a Portes bar checker is tapped /
  dragged from the bar, and AI bar entries lift off the bar. **Hit animation:** `.onChange` of
  the display stacks runs `BoardLayout.hits(from:to:)`; each hit spawns an `ArcFlightView`
  from the hit point to the bar slot (duration = `aiMoveAnimationDuration`, skipped when 0),
  with that bar shown one short until it lands — for AI and human moves alike.
  `ArcFlightView` (`CheckersView.swift`) bows a row-changing flight (Plakoto 12→13, Fevga
  Black's 24→1 wrap) outward toward the nearer side edge instead of over the top frame.
  `CheckersView`/`MoveHighlightView` accept engine stacks + `variant:` (split internally) or
  display stacks; `MoveHighlightView` rings a bar-entry source on the bar.
- **AI flight (#93)** — while `session.aiHopInFlight` is non-nil,
  `displayStacks` drops the top checker at `hop.from` (same trick as the drag
  source) and `AIFlightCheckerView` renders it arcing to `hop.to`, fed the
  **pre-hop** `boardStacks` so the lift-off/landing slots match what
  `CheckersView` shows. `.id(hop.id)` forces a fresh view per hop so the flight
  restarts even when consecutive hops share endpoints (a Pasch moving two
  checkers along the same route — the engine publishes `nil` between hops, but
  the two assignments land in one main-actor turn, so identity must come from
  the ordinal). No input gating is needed here: the engine keeps
  `selectableSources` empty and the phase guards reject intents during
  `aiThinking`/`animating`, and the dice ignore taps via
  `.allowsHitTesting(canRoll)`.
- **Why the dice are a sibling, not inside the gesture stack** (#46): the dice
  own a tap-to-roll gesture and the board owns tap/drag. Nesting them would make
  the two contend; keeping `BoardDiceView` a sibling with
  `.allowsHitTesting(canRoll)` means it claims taps only while awaiting a roll
  (when the board has no selectable sources anyway) and passes them through
  otherwise, so the two never collide.
- **Gesture** (#40) — a single `DragGesture(minimumDistance: 0)` with both
  `.updating` and `onEnded`. Intent dispatch stays in `onEnded` because mutating
  session from `onChanged` republishes and rebuilds the `GeometryReader`, cancelling
  the gesture on real devices. `.updating($liveDrag)` tracks the source point and
  current finger position via `@GestureState` — **read-only access to session**
  (no publish), so the gesture is never cancelled mid-drag. On release:
  - **Drag** (travel > `dragThreshold` 10pt *and* the press started on a
    selectable source): `selectPoint(source)`, then `targetHitTest` the drop over
    `validTargets` → `commitHalfMove` (forgiving bear-off: a drop on the tray's half of the
    frame strip, the frame corner beside it or past the board's edge on that side bears off;
    points always win first — `BoardGeometry.bearOffZone`). A miss clears the selection and triggers
    a **snap-back animation** (spring, 0.22s) of the floating checker back to its
    stack position. A `@State snapBackTask` cancels any in-flight cleanup so
    rapid failed drops don't clobber each other.
  - **Tap** (everything else, via `handleTap`): `hitTest` over **`0…25`** (slots
    0/25 included so bear-off targets are tappable); with a source selected,
    `targetHitTest` over `validTargets` (exact, then the forgiving bear-off zone) →
    `commitHalfMove`, else `selectPoint(tapped)` (a
    non-selectable index clears the selection, since `selectPoint` ignores it).
    A *tap* past the board's edge never reaches the board (its gesture area is the board
    square; widening it would steal touches from the chrome beside it), so outward taps
    count only as far as the board square reaches; drags carry on past it.
- **Drag visuals** (#40): while `@GestureState liveDrag` is set, `displayStacks`
  shows one fewer checker at the drag source; `highlightTargets` is computed
  from `session.moveBuilder.validDestinations(for: sourcePoint)` (pure read, no
  mutation); the ring shows around the remaining source checkers; and
  `DraggedCheckerView` floats above all other layers at the finger's position.
  On gesture end `@GestureState` auto-resets; the snap-back overlay takes over
  for failed drops, animated from the release point back to the stack origin.
- **Bear-off help** — the tray strip is ~17 pt wide on an iPhone 13 mini. Three aids, the
  engine owns the rule (`GameSession.bearOffTarget(from:)`: picking/moving, a human on move —
  never the computer, never `isShowingRemoteTurn` — no route choice, no held drill attempt, a
  selectable source whose `validDestinations` contain the mover's `bearOffPoint`):
  1. **Glowing tray** (always): a tray target in `TargetHighlightView` gets a blurred amber halo
     that spills onto the board beside the strip plus a gold wash, breathing over ~1.6 s
     (`TimelineView(.animation)` only while a tray is a target; static under Reduce Motion).
  2. **Wide tap band** (always, invisible): while the picked / dragged checker can bear off,
     `targetHitTest(…, bearOffPad: true)` also counts `BoardGeometry.bearOffPadRect(tray)` — the
     empty band between the point tips beside the tray (design x 720…858 right / 42…180 left,
     y 372…528; ≈ 57 × 65 pt on a 375 pt board), covering no point lane, checker, diamond or die
     (pinned in `BoardGeometryTests`); follows `flipped` and Fevga's `splitTrays`. Points win
     first; the #318 forgiving zones still work.
  3. **Bear-off button** (`BearOffButton.swift`, opt-in: Settings → Accessibility → "Bear-off
     button", `SettingsKey.bearOffButton`, default off): a 68 pt round primary-amber button with
     a drawn glyph (`BearOffGlyph`: one of the mover's checkers — ivory or red — with a white
     arrow towards the tray; it points left when the tray is on the left, from the
     `\.boardFlipped` environment value set by `GameView` and the drill) and the label "Bear off" (de Vom Brett · nl Uitspelen · el Μάζεμα ·
     fa بیرون بردن) leads `UndoDoneButtons` (game + drill) while `session.bearOffSources` is non-empty.
     Tap = `bearOffSelected()`: the picked checker, or the only candidate when none is picked;
     dimmed while several could go and none is picked. VoiceOver: "Bear off", hint "Moves the
     picked checker off the board.", id `bearOffButton`.
  DEBUG `-debugBearOffPad` (+ `-debugBearOffPadAs black` = flipped, tray on the left,
  `-debugBearOffPadVariant fevga` = split trays; default `plakoto_standard`; add
  `-settings.bearOffButton 1` for the button) launches a two-player bear-off with 5 + 3 rolled
  and a bearing-off checker picked (never saved).
- **Multi-hop targets need no view change.** On a Pasch (and when a single checker plays both
  dice of a non-Pasch roll), `validTargets` may include endpoints several hops away: a tap on a
  far endpoint commits multiple half-moves and a tap on an intermediate stop lets the same checker
  continue. Both are resolved entirely in `GameSession.commitHalfMove(from:to:)` (via
  `MoveBuilder.routeOptions`), so the view still just renders `validTargets` and routes one
  `commitHalfMove` per tap or drop.
- **Route choice (#169, Portes).** When a far drop/tap has routes ending in different positions
  (hit vs no hit, different blots), the session sets `routeChoice` and plays nothing: the board
  rings the source, frames the destination amber and the candidate intermediate points in
  `CaramelPalette.hlRoute` (the review blue, via `TargetHighlightView(tint:)`), and the turn
  indicator / drill feedback line read "Choose where to land in between" (EN/DE/NL). While it is
  pending no drag starts; the next touch goes to `handleTap` → `session.chooseRoute(via:)` — a
  candidate plays that route as one gesture, anything else cancels with nothing played.
- **Test hook** — the ZStack carries `accessibilityIdentifier("board")` plus an
  `accessibilityValue` of comma-joined per-slot checker counts (`boardSignature`),
  so `TavliAppUITests` can locate the board's frame (to map `BoardGeometry`
  coordinates to taps) and assert board mutations without inspecting Canvas pixels.
- **`HighlightStyle`** (`enum { frame, fill }`) — the design's "two readings".
  Default `.frame` (gold outline, preserves the wood/ivory look); `.fill` is the
  higher-visibility solid-gold variant, kept behind this constant
  (`PlayableBoardView(session:highlightStyle:)`).
- **`TargetHighlightView`** — a pure `Canvas` (`.allowsHitTesting(false)`)
  marking each legal target:
  - **Playable points (1…24)** — `markTriangle` redraws the triangle path
    (`baselineLeft → baselineRight → tip`): `.frame` strokes it `hl` width `5·s`;
    `.fill` fills `hlFill` + the normal `2.6·s` dark stroke.
  - **Bear-off (0/25)** — `markBearOff` draws a gold **tray box** on the
    corresponding half of the right frame strip (slot 25 top = White, slot 0
    bottom = Black): the slot's `hitRect` inset `(5·s, 10·s)` as a rounded-rect
    (corner `8·s`); `.frame` strokes it `hl` (`5·s`), `.fill` fills `hlFill` with
    a `hlEdge` `2·s` edge. Since #31 this gold target box reads *inside* the
    persistent tray chrome (drawn by `BoardView`, a touch larger), and borne-off
    checkers (drawn by `CheckersView`, layered above) stack on top of it.
- **`SourceRingView`** — a pure `Canvas` (`.allowsHitTesting(false)`) that, for
  the selected point's `min(count, 5)` visible checkers, strokes a gold circle at
  `geo.checkerCenter(point:slot:)` with radius `checkerRadius + 3.2·s`, width
  `3.4·s` — matching the reference's `selected` ring.
- **`onLiftChange: ((Bool) -> Void)?`** (#232, default `nil`) — told when a drag lifts a
  checker (`liveDrag` becomes non-nil) and when it is let go. The drag lives in the view's
  `@GestureState`, so this is how a caller (the drill's ghost) learns "a checker is picked"
  during a drag, alongside `session.selectedPoint` for a tap.
- **`MoveMarkStyle`** (#232) — how one move is drawn in review/drill; one meaning per colour,
  amber vs blue on the blue–yellow axis that red-green colour blindness keeps (the old green
  "both" colour, `hlBoth`, is gone — on the mahogany board it vanished for deuteranopes).
  Only the ghost is dashed — dashed means "not actually on the board":
  | Style | Colour | Frame stroke (×`s`) | Ring stroke (×`s`) | Used for |
  |---|---|---|---|---|
  | `.played` | `hl` amber | solid 5 | solid 3.4 | your move (review), your attempt (drill solution) |
  | `.best` | `hlBest` blue | solid 5 | solid 3.4 | the best move (review — your moves, drill solution, handicap hint) |
  | `.ghost` | `hlGhost` grey | 4.2, dash 8/6 | 3, dash 5/4 | the drill's game move before an attempt |
  `swatchStroke` is the same look at legend size (3 pt solid / 2.4 pt dash 3.5/3).
- **`MoveMarkSwatch(style:)`** — a 24×10 pt (`MoveMarkSwatch.size`) `Canvas` line in a
  `MoveMarkStyle`, the legend swatch next to a move row (drill and review panel rows).
  `accessibilityHidden`; the row's text carries the meaning. **A swatch shows only while
  that exact mark is drawn on the board**; a row whose mark isn't drawn leaves an empty
  swatch-sized gap so the rows stay aligned.
- **`MoveHighlightView.drawnMarks(playedMove:bestMove:)`** — which of the two moves leaves a
  mark: the played move unless it is empty or the same as the best (then blue only), the
  best whenever given and non-empty. Legends use it to decide their swatches.
- **`MoveHighlightView`** (#133, restyled #232) — a pure `Canvas` rendering a *whole move*
  (`playedMove` + optional `bestMove`, `[from, to]` pairs) from the **pre-move** `stacks`:
  - **Marks by count.** Per point, arrivals vs departures: `min` cancels as a pass-through hop,
    surplus departures are genuine sources (listed once per checker lifted), surplus arrivals
    genuine landings. So a single checker 13→9→5→1 marks only source 13 + landing 1, and a point
    that is both a landing and a hop-over still reads as a landing.
  - **Landings** — the triangle (or bear-off tray box, `hitRect` inset `(5·s, 10·s)`, corner
    `8·s`) stroked in the move's style. Drawn first, under the rings.
  - **Sources** — rings at `checkerRadius + 3.2·s` on the **top** `n` visible checkers of the
    point, `n` = checkers lifted there.
  - **`playedStyle`** (default `.played`; the drill ghost passes `.ghost`) styles `playedMove`;
    `bestMove` is always `.best`.
  - **Shared points get both marks.** A landing in both moves = the played frame + a blue
    frame pushed `7·s` outwards (the triangle scaled about its incentre — every edge moves the
    same distance — with the sharp apex cut square `7·s` past the original tip so the spike
    doesn't run into the board's middle; trays grow by `7·s`). Source rings are coloured per
    point **by count**: of `m` played / `b` best checkers lifted there, `min(m, b)` (top-down)
    get the played ring + a blue ring at `+5·s` radius, then `b − min` blue only, then
    `m − min` played only.
  - **Same move → blue only.** When both moves give the same marks (sorted sources + landing
    set), only the best move is drawn (the ✓ is in the panel). `bestMove == nil` shows the
    played move alone.
- `#Preview`s: frame + fill drive a `GameSession(startingPlayer: .white)` with
  scripted dice `3·5` and point 1 selected, reproducing the design's reference
  highlight scenario (targets 4, 6, 9); a "Borne-off checkers in trays" preview
  (#31) seeds the session's board with borne-off checkers (`setPoint(25, …×8)`,
  `setPoint(0, …×3)`) to show the tray chrome + stacked borne-off checkers + count
  badge; two more drive `TargetHighlightView` directly with `targets: [0, 25]`
  (frame + fill) to show the bear-off tray boxes without building a
  near-end-of-game board.

## GameView.swift (T9 chrome + T10 assembly)

The non-board UI framing a game, assembled with the **interactive** `PlayableBoardView`
into a responsive layout. Pure presentation: every sub-view binds to a `GameSession`'s
published read-state and calls its intents — no game logic lives here. (T9 first wired
this against the static `BoardView`; T10 swapped in `PlayableBoardView` so the assembled
screen is fully playable, and added the Back button + hosted debug toggle.)

**Variants (#143).** The turn-status block opens with the variant's name (uppercase caption
`shortLabel`, `accessibilityIdentifier("variantName")`), followed for a house-Plakoto game by the
wolf tag (#258, `HouseRulesTag`, from the game's own variant — never the current switch, so a
resumed or online game shows its own rule set; an online joiner sees the inviter's). `BorneOffView` counts via
`BoardLayout.borneOffCount` (never the raw end stack). The win overlay shows for
`.gameOver(winner: nil)` too: title "Draw" + `ResultCopy.drawSubtitle`; a win in a 2-point
variant gets a "Double game · 2 points" / "Single game · 1 point" subtitle and the turn label
"… wins a double game". The vs-AI record card is hidden for two-player games
(`WinOverlayView.showsStats`). `GameView.Match.lastGameResult: MatchGameResult?` replaces
`lastGameWinner` (offline falls back to `session.record.result`); `MatchScoreboardView` /
`MatchOverlayView` show `score(for:)` (points) and a draw title/subtitle. `WinProbabilityBar`,
the resign confirmation's chance line and `DebugOverlay` go through `EvalScale` ("Expected points +0.52"
for 2-point variants; #256: their equity is expected points, so the UI says points, never "equity"). Review falls back to `makeAgent(config:)` for a two-player game.

- **`GameView`** (`@ObservedObject session`, plus `stats: HumanGameStats = .empty` (#64) — the
  human's record shown in the win overlay, `onBack: () -> Void = {}` — returns to the mode
  picker, `onNewGame: () -> Void = {}` — replaces the finished session with a fresh one,
  `onSave: (String) -> Void = { _ in }` (#61) — persists the game under the given name, and
  `onAutosave: () -> Void = {}` (#61) — writes the single autosave slot; all non-session args
  default to no-ops so `#Preview`s compile). A `GeometryReader`
  switches layout on `width >= height`:
  - **Landscape (#101):** `HStack` with `PlayableBoardView(session:)` filling the height and
    **bound to the leading edge** (`.frame(maxWidth:.infinity, maxHeight:.infinity,
    alignment: .leading)`, `8pt` pad) and a fixed 280pt `sidePanel` on the trailing edge.
    **The board owns the leftover width via that frame, not `Spacer`s** (#46): two flanking
    spacers and the equally-flexible aspect-fit board split the width three ways, shrinking
    the board to a third of the height — the spacers are gone. `.leading` pins the square to
    the left so the slack between board and panel sits on the right and the board never
    shifts as the panel chrome changes. The panel is a card stack holding ALL the chrome
    (nothing floats over the board's frame): a `Back` + `DebugToggleButton` row, the docked
    `DebugOverlay` when open, the status card (`TurnIndicatorView` + the two `BorneOffView`
    chips in a `.chromeCard`), a `Spacer`, then — hidden once `session.isTerminal` — the
    Save/Resign row and `ControlsView` anchored at the bottom.
  - **Portrait (#101):** `VStack(spacing: 12)` — the `portraitTopBar` (one organized bar:
    Back/Save/Resign leading, the two `BorneOffView` chips trailing) pinned to the top, a
    flexible `Spacer(minLength: 0)`, then the turn status (`TurnIndicatorView`) stacked with
    `ControlsView` just above the board (near where the player looks; both hidden/reduced
    once terminal), and the board (`8pt` horizontal pad), with the `VStack` filling the
    height (`.frame(maxWidth:.infinity, maxHeight:.infinity)` + `12pt` vertical pad). A
    square board can't fill a tall screen, so some vertical margin is unavoidable; #46
    controls **where** it goes. The board is **bound to the bottom edge**: the chrome pins
    to the top, the `Spacer` pools the slack into the middle. `.layoutPriority(1)` on the
    board lets it claim its full-width square first so the `Spacer` (not the board) absorbs
    the slack; without it two equally-flexible children (Spacer + aspect-fit board) split
    the height and the board shrinks below full width. The debug toggle + pane float
    top-trailing (`.padding(.top, 64)` clears the top bar), over the empty band.
    Verified by rotating the sim headlessly with `XCUIDevice.orientation` in a throwaway UI
    test and inspecting screenshots (portrait via XCTAttachment; landscape via host-side
    `simctl io screenshot` polling — attachments garble during rotation on current runtimes).
  - The `SaveButton` and `SurrenderButton` are hidden once `session.isTerminal` (finished
    games aren't saved/resigned, #61/#74). The `SurrenderButton` (destructive brick "Resign")
    is never disabled or dimmed: while the game runs it is always available — in a two-player
    game and while the computer thinks or animates too (the engine cancels the computer's turn).
    Online it is replaced by "Leave match". All buttons use `ChromeButton` roles
    (`ChromeKit.swift`, #101).
  - **Move-history sheet (#60):** `DebugOverlay` is passed `onHistory: { showHistory = true }`
    for its "Move history" button. The `.sheet(isPresented: $showHistory)` is attached to the
    `ZStack` with `.presentationDetents([.medium, .large])` + a drag indicator (#101);
    `WinOverlayView` also carries its own History button so the log stays reachable after the
    game when the scrim covers the debug pane.
  - **Manual save (#61):** tapping Save runs `presentSaveDialog` — seeds `saveName` with a
    timestamped default (`"Game · <date>"`) and flips `showingSaveDialog`. A `.alert("Save
    game", isPresented:)` hosts a `TextField` + "Save"/"Cancel"; "Save" trims the field and
    calls `onSave(name)` (falling back to the timestamp default if left empty). `RootView`
    provides `onSave` to write a named manual save via the `SaveStore`.
  - **Auto-save (#61):** `.onChange(of: session.history.count) { onAutosave() }` fires once per
    ply — `history` grows by one per finished turn (human, AI, or forced pass) — so the
    in-progress game is persisted after **every move**, not just on background. `RootView`'s
    `persistAutosave` overwrites the single autosave slot (or clears it once the game is over).
    #171: a second `.onChange(of: session.rollRevision) { onAutosave() }` also writes it as soon
    as a roll exists (human tap / auto-roll, and the AI's roll), so the save
    carries `pendingRoll` and a crash mid-turn resumes with the same dice. Online passes no
    `onAutosave`, so both are no-ops there.
  - **Surrender / resign (#74):** one confirmation everywhere (iPad Resign button and the
    iPhone "⋯" menu both call `onSurrenderTapped`, which returns at once online). It captures
    `surrenderingColor = session.surrenderingColor` (the human vs the computer, the side on move
    two-player) and `surrenderChanceLine`: vs the computer "You still have a X% chance of
    winning." (or "The computer still rates your position at +0.52 points." for a 2-point variant
    via `EvalScale`) only when `session.humanWinProbability` is known **and** above
    `surrenderWarningThreshold` (10%), else `nil` — in a 2-point variant vs the computer the message
    starts with the price (#349: "You lose 1 point." / "You lose 2 points (mars)." from
    `session.resignPoints`, kept in `surrenderPoints`) on its own line; two-player always "%@ wins this game." (the
    other side's `ChromeTheme.displayName`) — then flips `showSurrenderConfirm`. One alert,
    titled `surrenderTitle` ("Give up this game?" vs the computer, "%@ gives up this game?"
    two-player), shows that line as its message (no message when `nil`) with "Keep playing"
    (cancel) and "Give up" (destructive). "Give up" calls `session.surrender(as: surrenderingColor, points: surrenderPoints)` then
    `onAutosave()` (or the tournament's `onGiveUp`) — surrender records no ply, so the per-move
    auto-save hook never fires; this clears the now-terminal game's auto-save slot, matching a
    played-out loss.
  - **Game-over overlays** are layered **last** whenever `session.phase` is `.gameOver` (or an
    online match's `showResultOverlay`): a `black.opacity(0.65)` scrim as a **direct ZStack
    child** (hosting it inside the overlay sized it to the board column in landscape, leaving
    the panel bright), then exactly one of `FullTavliLegOverlayView` / `MatchOverlayView` /
    `WinOverlayView` (win or draw). All three render through the shared **`GameOverCard`**
    (`GameOverCard.swift`), so they look identical — see below.
  - **Winner wording** comes from one `WinnerNaming(localColor:opponentName:)` built by
    `GameView.naming` and used by every overlay and `TurnIndicatorView`: vs the AI "You win" /
    "Computer wins", online "You win" / "`<opponent>` wins" (the online opponent's name), two-player
    "White wins" / "Red wins"; `doubleTitle` adds "a double game". (Tournament keeps its German
    verdict.)
  - **Review gating:** `hasReviewableMoves` (any ply in `session.history` with half-moves) — a
    game resigned before any move offers no "Review game" in any overlay. Full Tavli also needs
    the leg's model; the offline match overlay only vs the AI. **Online (#315)** the single-game
    and match overlays both offer Review through `onlineReview`, over `Online.finishedGames`
    (the controller's `finishedGameRecords`; the session may already be on the next game):
    games where something moved and whose variant's model is bundled. Mid-match it opens the
    game just finished; once a match of several games is decided, an alert "Review which
    game?" lists "Game 1" … first. The review opens on `onlineReviewRecord` with
    `humanColor: online.localColor`, `opponentName: online.opponentName` and
    `AnalysisService.app.agent(for: record.replayConfig)`.
  - Page background is `ChromeKit.pageColor` (`#ece6dc`; matches `RootView`'s picker).
- **`BackButton`** — chevron + "Back", `ChromeButton(role: .secondary)`, calling the
  injected `onBack`.
- **`SaveButton`** (#61) — download glyph + "Save", `ChromeButton(role: .secondary)`,
  calling the injected open-dialog action.
- **`FinishButton`** (#350) — forward-end icon + "Finish for me" (secondary role), beside Resign
  on the iPad (landscape side panel and portrait bar) and as a "Finish for me" entry in the
  iPhone "⋯" menu, offline only. It opens a confirmation alert (`showFinishConfirm`,
  "Finish this game for you?" / "Keep playing" / "Finish for me"), then `session.finishForMe()`.
  While `session.isFinishing`, `controlsArea` replaces Undo/Done with a calm line ("The computer
  is playing the game out…" + spinner) and a "Skip to result" button (`session.skipFinish()`);
  Save / Resign / Finish and the menu's game entries are hidden. The normal result overlay
  follows.
- **`SurrenderButton`** (#74) — flag + "Resign", `ChromeButton(role: .destructive)`.
- **`TurnIndicatorView`** — maps `session.phase` to a headline: `.awaitingRoll` →
  "`<Name>`'s turn" + "Tap dice to roll" caption; `.picking` → "Pick a checker";
  `.moving` → "Choose destination"; `.aiThinking` → "AI thinking…"; `.animating` →
  "`<Name>` moving…"; `.gameOver(w)` → `naming.title(w)` ("You win" / "Computer wins" /
  "Red wins", or `doubleTitle` for a 2-point result). `<Name>` and the player come from
  `ChromeTheme` + `session.currentPlayer`; the winner wording from the `WinnerNaming` passed in.
- **`BorneOffView(session:color:)`** — a horizontal chip (#101): checker-colored disc,
  `displayName` in secondary ink, bold monospaced-digit count, on an `ink.opacity(0.06)`
  rounded fill. Counts read straight off the board on each session publish: white =
  `board.points[board.boardSize + 1].count`, black = `board.points[0].count`. They
  refresh because `phase`/`selectableSources` republish on every transition.
- **`ControlsView`** — the Undo/Done pair is the shared `UndoDoneButtons` (also under the
  drill's actions), centred here with `.frame(maxWidth: .infinity)`. **Undo** is persistent (#59): always rendered (while the game is
  live; the call sites hide the whole row once terminal, #101), calling `session.undo()`,
  greyed (`.disabled` + `0.4` opacity) when `session.canUndo` is false. It peels the last
  committed half-move within the current turn (within-turn only; the engine's manual-dice step-back
  was removed in #174/#176 — whole-decision rewind stays in the debug overlay's
  `undoLastDecision`). **Done** (`session.confirm()`) is still
  contextual: shown only when `session.canConfirm` (`moveBuilder.canFinishNow && !built.isEmpty`
  while picking/moving, nothing held), and carries
  `ChromeButton(role: .primary)` — the one solid button on the board screen — while Undo is
  `.secondary`. The dice no longer live here — they moved to the board's center bar
  (`BoardDiceView`, #46). Decision-level undo lives in the debug pane (see below).
- **`GameOverCard`** (`GameOverCard.swift`) — the one game-over surface: a single centred
  solid card (`.chromeCard()`, padding 28 / 16 compact, `frame(maxWidth: 440)`, full width minus
  a 16 pt gutter on a phone) over `GameView`'s scrim, so its ink text never collides with the
  status text / dice / checkers behind. Top to bottom: the serif verdict (`ChromeType.winTitle`, ink, ≤ 2 lines, scales to 0.6), an optional
  subtitle (points / draw reason, `inkSecondary`), an optional `GameOverScore` block styled
  like the in-game scoreboard (names in callout, digits `title3.bold().monospacedDigit()` on an
  `ink.opacity(0.06)` inset, caption beneath), optional extra content, the full-width
  `.primary` action, "Review game" / "History" as `.secondary` full-width buttons side by side
  (stacked when they can't fit; Review omitted when `onReview == nil`), then an optional exit
  ("Back to menu") as `.quiet`. Wrapped in `FitOrScroll(enabled: compact)` so it scrolls only
  if a phone can't fit it. `GameOverAction` / `GameOverScore` are the plain value inputs.
  `WinnerNaming` (same file) is the shared winner wording.
- **`WinOverlayView`** (#101) — single-game win/draw on the `GameOverCard`: the verdict
  (`GameView.verdict(_:)` → `naming.title`), subtitle, the human's record as an embedded
  `StatsPanelView(stats:embedded:true)` (auto-shown after every vs-AI game, #64; condensed to
  the overall line in iPhone landscape so the card fits), primary "Play Again" (or "Back to
  lobby" online / the tournament exit), Review (hidden with nothing reviewable; online the
  finished game from the match log, #315) and History. The just-finished game is already counted: `session.onGameOver` records into
  `RootView`'s store, whose `@Published` change re-renders `RootView` → passes fresh `stats`
  down before the overlay paints.
- **`MatchOverlayView`** (#145) — best-of-three on the `GameOverCard`: per-game verdict (or the
  match verdict once decided), score block "You 0 – 1 Computer" with the caption "Game N of M"
  where **N is the game that just finished** (`state.results.count`, not `currentGameNumber`,
  which already points at the next game) or "Final", primary "Next game" / "Rematch" / "Back to
  lobby", Review / History, and "Back to menu".
- **`HistoryView(session:naming:)`** (#60, #178, #190) — the two-column "Moves" sheet: a title bar
  ("Moves" + a round xmark close button calling `@Environment(\.dismiss)`, 44 pt), a column
  header (checker dot + `naming.name(color)` per player), then a `ScrollViewReader` +
  `ScrollView` listing one `HistoryRow` per **full turn** separated by 1 pt ink hairlines (no row
  cards), auto-scrolling to the newest on appear and on `history.count` change. Empty history
  shows "No moves yet". Bound via `@ObservedObject`. `#ece6dc` background. Left column = the local
  player (`naming.localColor`, vs AI / online), else White; right = the opponent. `turns` builds
  `[Turn]` (`left`/`right: MoveNotation?` + `pendingLeft`/`pendingRight`): notation comes from
  `MoveNotation.game(session.history, startingPlayer:, config:)` (hits/pins/mother need the
  replay), the mover alternates from `session.startingPlayer`; if the right-hand player started,
  row 1's left cell is empty. Unless `session.phase` is `.gameOver`, the side still to move gets a
  "…" cell (a new row when it is the left player), and the last row is the "current" one.
  - **`HistoryRow(index:turn:current:)`** — number column (34 pt phone / 44 iPad) + two equal
    flexible cells; a cell = `NotationDice` (15 / 20 pt, high die first) + `MoveNotationLine`
    (subheadline on a phone, callout on iPad) that wraps inside the cell instead of truncating
    (fits iPhone 13 mini; "Mother pinned" tag stacks below the move). Current row has an
    `ink.opacity(0.08)` full-width background; side padding 16 / 24 pt.
- **`ChromeTheme`** — centralizes the engine-`Color` → display mappings so a future
  visual style swaps them in one place: `displayName` (`.white` → "White", `.black` →
  **"Red"**) and `checkerColor` (white → ivory `#fbeed1`, black → deep red `#a83a2a`),
  plus `ink`/button tints. Reuses `Color(hex:)` from `BoardView.swift`.
- **`ChromeType`** (#92) — centralizes the chrome's typography as fixed sizes one step
  larger than the SwiftUI text styles the chrome originally used (the app targets older
  players reading at arm's length). System-style mirrors: `title2` 26, `title3` 24,
  `headline` 22 semibold, `body` 20, `callout` 19, `subheadline` 18, `caption` 16,
  `caption2` 14. Display faces: `winTitle` 54 bold serif, `statsTitle` Cormorant 38 (never
  for digits — `scoreDisplay` 34 bold system is the big-score face),
  `wordmark` Cormorant 96. Debug pane: `debugMono` 12 monospaced, `debugLabel` 13.
  Cormorant Garamond is Latin-only, so `statsTitle` and `localizedWordmark` (the wordmark
  size for localized lines: "Play Online", "Full Tavli") switch to the system serif when
  the face lacks the UI language's script (#225, Greek) — probed once with the localized
  "Settings". Latin-script languages are unchanged; the "Tavtav" brand wordmark always
  stays Cormorant.
  Weight/design variants are applied at the use site (`.bold()`, `.monospaced()`,
  `.weight(:)`). Dynamic Type is a deliberate non-goal for now. Used by **all** chrome
  views (`GameView`, `OpeningRollView`, `RootView`, `StatsPanelView`, `DebugOverlay`);
  the board, dice faces and checkers keep their own geometry-scaled sizing.
- **Previews:** `"Landscape"` / `"Portrait"` on a fresh session, `"Undo/Done"`
  which scripts a half-move (`setDice` → `commitHalfMove`) to surface the
  contextual buttons without T7, and `"History"` which scripts a ply and shows
  `HistoryView` directly.

## MoveNotationViews.swift (#178 — move notation rendering)

Presentation of the engine's `MoveNotation` (see the engine reference), shared by the history
sheet, the review panel and the drill panel. Notation tokens (`bar`, `off`, point numbers,
`*`, `^`, `(n)`) are never translated; only "No move" and "Mother pinned" are localized
(DE/NL/EL in `Localizable.xcstrings`).

- **`MoveNotationText(notation:font:color:accent:)`** — one concatenated `Text` built from the
  structured segments (`from` + `/stop` per stop + `(count)`), monospaced in `font`/`color`; a
  pin `^` is `.heavy` in `accent` (default `ChromeTheme.undoTint`, the app tint), a hit `*` is
  bold in the text colour. A pass renders "No move" italic in `ChromeKit.inkSecondary`. Wraps
  vertically (`fixedSize(horizontal: false, vertical: true)`).
- **`NotationDice(notation:size:)`** — the roll as two `DieFace`s, high die first (a double
  shows two equal faces); one accessibility element reading the two numbers.
- **`MotherPinnedLabel`** — small amber capsule "Mother pinned" (`caption2` bold, undo-tint
  text on a 14% fill + 45% stroke).
- **`MoveNotationLine(notation:font:color:)`** — `MoveNotationText` with the
  `MotherPinnedLabel` stacked under it when `notation.motherPinned`.
- **Use sites:** `HistoryRow` (whole game via `MoveNotation.game`); the review's "You
  played"/"Best move" lines and its dice row (`NotationDice`, replacing "Dice a · b") and the
  drill's "You played"/"You tried"/"Best move" rows, both via `MoveNotation.describe(_:die1:
  die2:mover:stacks:config:)` on the evaluation's pre-move `boardStacks` — so played and best
  moves read identically however their halves were ordered.
- **Preview** `"Notation"`: a standard-Plakoto mother pin + a pass.

## ChromeKit.swift (#101 — chrome component kit)

The chrome's shared visual language: flat tinted surfaces, soft shadows, one button
system, one card style. Everything outside the board (picker, game chrome, overlays,
sheets, debug pane) builds on it; the board, dice and checkers keep their own Canvas
styling. Sized for older players: every button renders ≥ 44 pt tall and secondary text
never drops below 0.72 ink opacity.

- **`ChromeKit`** — tokens: `cardRadius` 16, `buttonRadius` 12, `pageColor` `#ece6dc`
  (every screen/sheet background), `cardColor` `#f6f0e3` (a touch brighter than the page so
  cards lift without borders), `cardShadow` (black @ 0.10), and `inkSecondary`
  (`ChromeTheme.ink` @ 0.72) — the single allowed dimmed text color (replaces the scattered
  0.5/0.6 opacities). **Dark mode (#191)** — every colour token is a `Color(light:dark:)`
  pair (light = the values above, unchanged; dark = "C3 · Espresso + warm text",
  `design/dark-mode/themes.js`):

  | Token | Light | Dark |
  |---|---|---|
  | `pageColor` | `#ece6dc` | `#0e0805` (espresso-black) |
  | `cardColor` | `#f6f0e3` | `#1d130b` |
  | `selectedSegmentColor` · `trackColor` | `#fdf9f1` · `#e6dccb` | `#2b1c10` (elevated) · `#0e0805` |
  | `cardShadow` · `cardEdge` | black 10 % · clear | black 35 % · `#ffbe6e` @ 8 % (1 px hairline instead of a shadow) |
  | `ChromeTheme.ink` | `#3a2510` | `#f4d7a4` (cream-caramel) |
  | `inkSecondary` · `inkDim(x)` | ink @ 0.72 · ink @ x | `#cf9f62` tan (≥ 7:1 on every surface) |
  | `iconInk` | ink @ 0.75 | `#d9ad72` |
  | `ChromeTheme.undoTint` (accent) · `onAccent` | `#a87a3e` · white | `#e09a42` · `#140a02` (dark label) |
  | `houseTagFill` · `houseTagEdge` · `houseTagInk` (#258 wolf tag) | `#f3e1bf` · `#a87a3e` · `#7a4f1e` | `#3a2413` · `#e09a42` · `#f2b866` (opaque, so the tag reads on the solid play button too) |
  | `secondaryFill` / `…Pressed` | accent @ 16 % / 34 % | `#ffbe6e` @ 11 % / 22 % |
  | `ChromeTheme.doneTint` · `surrenderTint` | `#6a8a4a` · `#b05a44` | `#86c46c` · `#ff8d72` |
  | `ChromeTheme.checkerColor` White / Red | `#fbeed1` / `#a83a2a` | `#f3e8cc` / `#e04a35` |

  `inkDim(x)` replaces `ChromeTheme.ink.opacity(x)` for dimmed **text** (review/drill
  captions): light is exactly the old opacity, dark is the solid tan so captions keep AA
  instead of fading. Low-alpha ink *fills* (chips, separators, bars at 0.06–0.12) stay
  `ink.opacity(x)` — over dark surfaces they read as warm veils. The view-local status
  colours (`DrillView` correct/close/wrong, `StatsPanelView`
  win/loss) follow the same light → dark mapping (olive → `#86c46c`, amber → `#e09a42`,
  red → `#ff8d72`).
- **`.chromeCard(padding:)`** (View extension) — pads content (default 20), card fill,
  `cardRadius` corners, a 1 px `cardEdge` border (clear in light, #191), soft drop shadow
  (radius 10, y 3).
- **`ChromeButton(role:fullWidth:)`** — the one button `ButtonStyle`: `ChromeType.callout`
  bold label, 12 pt vertical padding (≥ 44 pt total), `buttonRadius` corners, whole-shape
  hit area. Roles map to **intent, not screen**: `.primary` solid amber fill + white label
  (`onAccent` label in dark; the single most important action on a surface — e.g. Done, Play Again); `.secondary`
  flat caramel tint + ink (everyday actions); `.destructive` flat brick tint + brick label
  (Resign); `.quiet` no fill + secondary ink. (Game-over overlays use the normal roles on
  their solid `GameOverCard`; there is no on-scrim role.) Pressed states deepen the fill. On a compact
  screen (#109) the insets drop to 14 × 10 with an explicit 44 pt minimum height.

### Compact (iPhone) layout — #109

The iPhone/iPad split lives in one pure helper, **`ChromeLayout`** (package
`BoardGeometry`, unit-tested): from a container size + safe-area insets it returns the
`mode` (`.regular` / `.compactPortrait` / `.compactLandscape`), the square `boardRect`,
the chrome `panelRect`, `boardPadding` and `fontScale`. A container whose shorter side is
< 500 pt is compact (every iPhone, both orientations; never a full-screen iPad); `.regular`
reproduces the pre-#109 iPad numbers (8 pt board padding, 280 pt panel + 12 pt inset), so
**every iPhone change is a separate `if layout.isCompact` branch** and the iPad code paths
are untouched. Compact: portrait — board = full safe width, bottom of the safe area;
landscape — board = full safe height, leading safe edge, chrome in a rail (rail ≥ 220 pt).

App-side helpers in `ChromeKit.swift`:
- `ChromeLayout(proxy)` — builds the layout from a `GeometryReader` (size + insets).
- `\.chromeMode` environment value — set by `GameView` so overlays tighten up.
- `ChromeType.scale` / `ChromeType.isCompact` — set once in `App.init` from the screen
  (`ChromeLayout.fontScale(forScreen:)`: 1 on iPad, 0.86 on a phone ≈ −2…3 pt). Use
  `ChromeType.isCompact` for paddings on scrolling pages (start screen, lobby, settings,
  Full Tavli screens: 40 → 16 via `.compactPadding(_:compact:)`).
- `AdaptiveRow` (row → column when it doesn't fit; compact only), `FitOrScroll` (content
  as is, or in a `ScrollView` when too tall), `.compactSingleLine()` (wordmarks shrink
  instead of clipping DE/NL), `.chromeSecondaryButtonSurface()` (a `Menu` label that looks
  like a secondary button).

**No mascot anywhere** (#192): the AI opponent is simply "Computer" in all UI text; the former
train mascot (logo tile, avatar, locomotive art) was removed on every layout.

Per screen (compact only):
- **GameView** — portrait: icon nav bar (Back · ⋯ menu with Save/Resign or Leave, Move
  history, Settings (#236: moved from its own gear so a handicap game's tag fits a 13 mini),
  debug pane · the handicap tag in a handicap game; compact borne-off chips trailing: one line,
  `fixedSize`, two digits wide from the start via a hidden `"\(88)"` formatted like the count, so
  Persian digits reserve their own width and "12" never wraps), free space, then
  turn status + one-line scoreboard + win bar + Undo/Done
  right above the board, all in `FitOrScroll`. Landscape: the same pieces in the rail
  beside a full-height board. The debug pane floats over the board (by design); its
  ladybug closes it. Win / match / Full Tavli leg overlays: the `GameOverCard` at full
  width minus a 16 pt gutter, spacing 12, padding 16, in `FitOrScroll`; in landscape the
  vs-AI record is condensed to its overall line so the card fits a 13 mini without scrolling.
- **OpeningRollView** — same arrangement (Back, status, manual choice, board).
- **GameReviewView** — portrait (#259): two pages switched by a small "Game · Moves"
  control (`ReviewPageSwitch`, the new-game sheet's Caramel segmented look: `trackColor`
  track, raised `selectedSegmentColor` pill, 44 pt tall) centred on the top bar beside
  Close (`compactTopBar`, + the fair-dice note under it); opens on **Game** (`page`,
  `@State`): a `ScrollView` of the chart full width and taller (height = half the width,
  150…240 pt), the summary card, a full-width "Drill mistakes" and the mistakes list
  (`gamePage`). **Moves**: the edge-to-edge board, Prev/Next pinned under it, then the
  move card + filter in a `ScrollView`. The paging swipe is masked off on the Game page
  (`.gesture(_, including: .subviews)`). Landscape: board + rail (bar, scrolling detail,
  Prev/Next), unchanged. **iPad (#193) uses the same structure**:
  landscape = board + a 320 pt rail (`topBar`, scrolling `panelInfo`, `navRow`);
  portrait (`regularPortraitMode`) = `topBar`, the board (side = full width minus
  24 pt gutters, shrunk only to keep ~250 pt of detail visible — 340 pt below 700 pt
  width), Prev/Next, then the detail in a `ScrollView`, as two columns ≥ 700 pt wide
  (move + filter | chart + summary). Close is laid out in `topBar` on every
  review layout — it floats only on the analysing/message screens — so it can never
  cover the chart or board. **Detail order (#233): what changes as you page comes
  first** — `panelInfo` = `moveSection` (turn, mover + level badge, played/best
  rows, loss line; the dice are on the board, #259) + `filterPicker` + `overviewSection` (chart, then the summary card),
  in every rail and the iPad one-column portrait; the two-column iPad portrait puts move +
  filter in the leading column and chart + summary in the other. On a 13 mini in
  portrait (Moves page) the played/best rows, the loss line and the filter sit above the fold.
- **DrillView** — portrait: board edge-to-edge between the prompt and the feedback/
  actions; landscape: the header moves into the card's rail (`railHeader`).
- **Drill Undo/Done** — `DrillCard.controls(alignment:)` is the card's action row
  (`cardActions`: Show solution / Skip, Try again / Show solution, Next →) with the game's
  `UndoDoneButtons` beneath it, at the bottom of the column as in the game (leading in the
  iPad landscape panel and the iPhone rail, centred under the board in portrait). Undo takes
  back half-moves of the attempt being built (never graded, never a previous card) and is
  always shown, greyed with nothing built, while an attempt is held/graded (Try again resets
  that one) and during "Well done ✓". The attempt still submits itself when the last die is
  used — exactly as a game turn does (there is no auto-confirm setting; the game's Done is
  only the contextual `canConfirm` button), so Done shows in the drill only in the same rare
  case it does in the game.
- **Drill header (#256)** — one line, from the start of each card (before any attempt):
  "Drill · 2 of 5", the review's `SeverityBadge` ("?? Blunder" / "? Mistake") and what the
  game move gave up (`EvalScale.lossLabel(eval.absoluteGap)`: "−12% win chance" in house
  Plakoto, "−0.48 points" in a 2-point variant), caption, dimmed ink. A `ViewThatFits`
  steps down when the line is too narrow (13 mini portrait, the landscape rail, long
  German/Greek names): the loss without its unit ("−12%"), then the badge's mark alone
  (`SeverityBadge(showsName: false)`, "??"). VoiceOver reads "Blunder, −12% win chance".

**Review/drill board overlays (#232, #233).** The review always compares on your own
plies with a choice: `MoveHighlightView` gets the played move + best move (amber / blue,
both solid; both marks on shared points, blue only when you played the best). The
opponent's plies and forced plies pass no best move, so amber is just "the move played".
The move rows are the legend (see GameReviewView.swift below).
The **drill** board (`DrillCard.board`) shows, over the live
`PlayableBoardView`:
- **Before an attempt** — the move you played in the game as a **ghost**
  (`playedStyle: .ghost`, grey dashed). Your attempt is the normal amber in-game play
  highlight (`SourceRingView`/`TargetHighlightView`), unchanged.
- **Overlays only on the start position, never while picking** (`showsOverlay`): hidden while
  an attempt is held (`session.heldAttempt`), while half a move is built
  (`session.moveBuilder.built` non-empty — the board no longer matches the pre-move stacks),
  and while a checker is picked (`session.selectedPoint`, `session.routeChoice`, or a drag
  via `PlayableBoardView.onLiftChange`). Deselecting brings the ghost back.
- **"Show solution"** compares your **latest attempt** (`DrillModel.lastAttempt`, kept
  through "Try again" and replaced by the next graded attempt) in amber with the best in
  blue; with no attempt it compares the game move (amber). `revealSolution()` first returns
  the board to the start (rolls back a held attempt, cancels a route choice, undoes a
  half-built move, clears the selection) so the overlay lines up.
- **Panel rows** lead with a `MoveMarkSwatch` instead of coloured text (notation is plain
  ink) — **only while that row's mark is on the board**, else an empty swatch-sized gap so
  the rows stay aligned: "You played" grey dashed while the ghost shows, amber when the
  solution compares the game move (no attempt), nothing otherwise (picking, half move, held
  attempt, solution comparing your attempt); "You tried" amber only while the solution
  compares it (and it isn't identical to the best); "Best move" blue in the solution. The
  gap line under the solution is measured against the compared move: "−x win chance vs your
  try" / "−x points vs your try" after an attempt, "… vs your move" otherwise.
- **Correct attempt → the card stays (#346).** A graded-correct attempt (`gap ≤ max(0.01, 3 % of
  best)` — "Excellent — that's the best move!" / "Great — very close to optimal.") stays held
  on the board, counts as solved, and shows a "Well done ✓" capsule (`DrillTint.correct`,
  spring scale-in) over the board for `celebrationSeconds` (1.2 s; with VoiceOver it posts an
  `AccessibilityNotification.Announcement` and clears when
  `announcementDidFinishNotification` fires, capped at 6 s). **Nothing advances by itself**:
  the action row shows **Next →** (`advance()`; the last card goes to the summary) and the
  card explains the solution — "Why this beats the move you played" (the opponent's card:
  "…the move played") + the plain reason and "More detail ›", open at once on every layout.
  The explanation is always the **game move's** (`explainedMove == eval.playedMove`): when a
  close/wrong attempt had replaced it, `applyFeedback` re-explains the game move on solving.
  Variants/positions without an explanation (no explainer bundled, standard Plakoto, Portes)
  show just the verdict, the move rows and Next. On compact layouts a solved card puts the
  controls above the explanation so Next stays in view. Close/wrong keep Try again / Show
  solution. DEBUG `-screenshotDrill -screenshotDrillSolved` shows the last card solved.

## PointNumbersView.swift (#347 point numbers in the frame)

- **Where.** The frame strip is 40 of 900 design units at the top and bottom (`geo.frameInset`);
  the label's centre is `geo.point(i).center` pushed half a strip outward (`isTop` ? up : down), so
  it sits above the top row's / below the bottom row's points. The board keeps its size; the
  side-strip trays are untouched. Font = 0.6 × strip (≈ 10 pt on an iPhone 13 mini), rounded
  semibold monospaced digits; "engraved" = a lit lip (`pointNumberEdge`) a hair below the dark
  digit (`pointNumber`; cream on the dark-mode walnut). Tokens live on `CaramelPalette`.
- **Numbering.** `MoveNotation.number(ofPoint:mover:variant:)` = `boardSize + 1 − pathIndex`: from
  the mover's side, 24 → 1 along their path, so it equals the notation, the explanation texts
  (`ExplainPosition.toYou`, pinned by `PointNumberingTests`, Plakoto + Fevga, both colours) and
  the numbers in "your checker on point 12". Labels belong to engine points, so a flipped
  board (Red's view, an opponent card in the drill) carries them along. Portes' bar/off slots
  have no label. Review: the ply's mover (opponent plies are counted from their side, like the
  move card's notation); drill: the card's mover (the board is already seen from their seat).
- **Only analysis + drill.** `PlayableBoardView.pointNumbers` (nil = none; the game's boards never
  set it) and `GameReviewView.boardArea`. Nothing for live play, no Settings toggle.
- **"C" highlight.** `DrillCard.pointNumbering` passes `ExplanationPacket.mentionedPoints(solution:)`
  of the card's current explanation: before the solution only after "What's wrong?" is open and
  only what concerns the explained move (its costly part, a pinned point) — never the best move's
  parts; with the solution shown or the card solved also the best move's key part and the edit.
  The review has no explanation text, so no highlight there. One flag removes it:
  `PointNumbersView.highlightsMentioned = false`.

## GlossaryViews.swift + Explain/Glossary.swift (#348 tappable terms, Glossary)

- **Terms.** `Glossary.ruleTerms(language:)` = nine hand-written rule words (pin, point, lone
  checker, wall/prime, start point + mother checker, start lock, mars/double game, home board,
  bearing off), each with a title and a 1–2 sentence definition in en/de/nl/el/fa, plus the surface
  forms the explanation texts really use per language (German separable "setzt … fest",
  Dutch "vast te zetten", Greek πλάκωμα / πόρτα / μάνα / τείχος, Persian حبس / خانه / دیوار).
  `Glossary.conceptTerms(_:language:)` = the explainer vocabulary's concepts (plain name, else
  name; summary; example), matched by either name. Scores are not points: a point preceded by a
  number ("4.1 points") or "percentage" never links.
- **Matching.** `Glossary.matches(in:terms:)`: whole-word, case-insensitive `NSRegularExpression`s
  (compiled once, cached), longest match first, never overlapping ("starting point" is the start
  point, "pinned and exposed" the concept — not a pin). `GlossaryTests` pins sample sentences in
  all five languages, that every rule has its own text per language, and runs it over real
  explanations (about half of all explanation lines contain a term).
- **Drill.** `DrillCard.explainCard` shows one `GlossaryPopover` via `.popover(item:)` on the card
  (anchored to the card, arrow on top). Hit areas: a link's box is its line (`lineSpacing(5)`),
  so ~25 pt tall — comfortable for a fingertip but not 44 pt; use the Glossary page for lookups
  at leisure.
- **Glossary page.** Settings → Help → Glossary (`GlossarySettingsRow` → `GlossaryView`, a sheet):
  rules first, then every concept of both variants sorted by title. There was no Help area
  before; this card is it.

## GameReviewView.swift (#62 post-game review; reworked around your moves in #233)

Full-screen, board-centric review reached from the game-over card ("Review game"). Layouts
(iPhone portrait/landscape, iPad landscape rail / portrait one or two columns) are in
"Compact (iPhone) layout" above; this section is the content.

- **Data (#243).** `GameReviewModel.run` (the view's `.task`) takes
  `AnalysisService.app.job(for: record, agent:)` — the game's background job (attached in
  `RootView` during play; online in `OnlineGameView`, #315), or a new one seeded from the game log / autosave — sets
  `job.focused = true` while open (its units go first) and mirrors the job on every
  `revision` (`for await _ in job.$revision.values`): `chartEvaluations` = `job.result`,
  `luck` = `job.luck`, `firstPassComplete` = every moved ply has an evaluation; phase:
  no evaluations → `.analyzing(done,total)` (or `.unavailable` with no model,
  `.nothingToReview` when complete), else `.reviewing(finished: job.isComplete)`. Nothing
  is cancelled on close: the job keeps going and saves as it lands, so a reopened review or a
  relaunch shows the progress so far and continues. The drill gets `model.result` at launch.
  The DEBUG screenshot fixture bypasses the service.

- **Who's who.** `GameReviewView(record:agent:humanColor:opponentName:)`. `opponentName`
  (default `nil`) is the online opponent's name; offline it is "Computer" when the record
  has an `aiColor`. `localColor` = `humanColor` vs the computer or online, `nil` in a
  two-player game; the naming is `WinnerNaming` (You / Computer / name, or White / Red),
  the same as the game chrome and the Moves sheet. The reviewed side ("your" moves, the
  summary, the drill) is always `humanColor` (White in a two-player game, as before).
  Online (#315) `GameView` passes the local colour and the opponent's name, so the review
  reads You vs the name (`opponentCanErr` is true: their ? / ?? are marked). A record with
  any online weighted-dice stamp (`PlyRecord.weighted`) shows the fair-dice note
  (`showsFairDiceNote`, like a dice-bending handicap).
- **Board.** Always compare (no Your move / Compare toggle): on your plies with a choice the
  best move is drawn in blue next to yours in amber (`boardBestMove`); best played = blue
  only. Opponent and forced plies draw just the move played (amber). **Dice (#259):** the
  ply's roll sits on the board's centre bar in every layout (`ReviewBoardDice`: the live
  `BoardDiceView` placement — `BoardGeometry.diceCenters`/`diceSize` — roll order, four
  dice for a pasch, none greyed, display only; VoiceOver "6 3").
- **Move section.** "Turn N" — numbered like the Moves sheet (#190): one turn per pair of
  plies with `localColor ?? .white` first, so `turn = (ply+1)/2` when that side started,
  else `ply/2 + 1`. Then, on the same line, `MoverChip` (checker-colour dot + name, neutral
  capsule), a `SeverityBadge` (down to the mark alone via `ViewThatFits` where the name
  doesn't fit) and the small refining spinner while deeper passes run (the 1-/2-/3-ply chip
  is gone; the dice row went to the board, #259). The badge:
  `SeverityBadge` ("?? Blunder", "? Mistake", "?! Inaccuracy": the `MoveSeverity` symbol,
  LTR-isolated under RTL, + `MoveSeverity.localizedName` in a neutral ink capsule, a touch
  stronger for a blunder; `showsName: false` = the mark alone, the drill header's narrow
  form) — on your moves, and on the opponent's only when it can err
  (`record.opponentCanErr(of:)`, #231). Rows: "You played" / "Computer played" / "%@
  played" and "Best move", each label over a `MoveMarkSwatch` + notation + value; a swatch
  only while that mark is on the board (`MoveHighlightView.drawnMarks`), else a same-size
  gap. Status line (indented to the notation): "Best move played ✓" / "Computer played the
  best ✓", else `EvalScale.lossLabel` (ink from a mistake up, secondary ink below; a different
  move whose loss rounds to zero reads "0.00 points" / "0% win chance", never "−0.00"), or
  "Only move available" for a forced ply. No green, no red: amber and blue mean only your
  move / the best move.
- **Summary card** (`summaryCard`, a `.chromeCard(padding: 14)` at the end of the detail,
  under the chart; on the iPhone's Game page under the chart too), from
  `model.result.summary(for: humanColor, luck: model.partialLuck)` — **live (#259)**: from
  the plies analysed so far (`GameAnalysisJob.partialLuck`, the luck found so far in play
  order), updating in place on every job revision, with a small quiet spinner
  (`controlSize(.small)`, `inkDim(0.45)`, VoiceOver "Analysis still running") at the
  card's trailing top while the job isn't complete:
  "**Accuracy 91%** · 2 mistakes · 1 blunder" (one `Text` concatenation; counts only
  when > 0, plural variations in the catalog with a non-breaking space after the number;
  #257: no inaccuracy count — the filter, chart marks and drill cover only ? / ??, so
  nothing would let you find them; their "?!" badge still shows when paging); "No mistakes —
  nicely played!" under it once the analysis is finished with no ? / ?? (the only part
  that waits). Then one line as **per-move averages** (sums grow with game length and
  can pass 100 %): "Dice: +0.5% per roll for you · Your moves: −2.1% per move". Dice =
  `GameReviewSummary.netLuckPerRoll` (your mean `PlyLuck.luckPoints` over your measured
  rolls, passes included, minus the opponent's mean over theirs), shown once both sides
  have a measured roll (`luckCoversBothSides`) or the analysis is done; moves =
  `decisionLossPerMove` (`decisionLoss / choicePlies`, your mean loss over evaluated plies
  with a choice), shown from your first evaluated choice. Either part alone while the
  other isn't there yet. Both via `EvalScale.points(_:signed:decimals: 1)`: win-chance pp to one
  decimal ("2.1%"), or expected points = pp / 50 with three decimals ("0.042") for a 2-point
  variant; locale digits. Wording: "Dice: even" when |net| < 0.05 pp, "Dice: x per roll
  for %@" when it favoured the other side, "Moves by %@: x per move" in a two-player game.
  The separator is " · ", or the Persian comma "، " under RTL (a "·" next to a
  Persian digit reads like a zero). The card is omitted once the analysis is finished when
  there is neither accuracy (no choice plies) nor a line.
- **Mistakes list** (#259, iPhone portrait Game page, `mistakeList`): caption "Mistakes",
  then one 44 pt row per ? / ?? of yours in play order on a card surface (`cardColor` +
  `cardEdge`, hairline dividers): "Turn 14" (bold, numbered like the move card) +
  `SeverityBadge` + the loss right-aligned (`EvalScale.lossLabel`: "−12% win chance" /
  "−0.48 points") + a `DirectionalSymbol` chevron. Where a row doesn't fit the **whole
  list** steps down together (`ViewThatFits` over the list): the loss without its unit
  ("−12%" / "−0.48"), then the badge's mark alone — so the rows always match. A row opens
  Moves on that ply (`openMoves(at:)` sets `selectedPly`); VoiceOver reads "Turn 14,
  Blunder, −12% win chance" as one button. Hidden while you have none.
- **Chart** (`WinProbabilityChart`): every ply, `topColor` = `localColor ?? .white` up
  (your side up; White in a two-player game), labelled with the names (You / Computer).
  Band, trace and labels take the checker colour of the side they belong to. Markers by
  size + symbol in the board's ivory (`CaramelPalette.triangleFill`, not amber/blue): your
  ? = ring r 5 + "?", your ?? = heavier ring r 7 + "??" (the mark above the ring, below
  near the top edge); the opponent's ? / ?? = a small faint ring, only when it can err.
  Inaccuracies are not marked. Selected-move dot as before (none on the Game page until a
  move was opened). Scrub → the filter's nearest move. `height` 96 beside the board; on the
  iPhone's Game page taller and `tapOnly` (#259): a tap (`onTapGesture` location) picks the
  filter's nearest move and opens Moves there, a drag scrolls the page (the drag scrub
  stays everywhere else).
- **Filter** (`filterPicker`, segmented, right under the move): **My moves** (default; your plies
  with a choice, forced skipped) · **Mistakes** (your ? and ??; the segment shows only while
  you have one, and the filter falls back to My moves if they vanish) · **All moves**. The
  card is tracked by `selectedPly` (a `plyNumber`, so streamed-in plies don't shift it;
  `nil` = the filter's first move). Prev/Next, the swipe and the chart scrub step only
  within the filter (`navigable`); switching filter snaps to its nearest move. When the
  filter holds nothing yet (early streaming) every ply is navigable.
- **Chrome.** Close = a neutral 44 pt circle on `ChromeKit.secondaryFill`; Prev/Next =
  `ChromeButton(.secondary, fullWidth)`; "Drill mistakes" = `ChromeButton(.secondary)`
  in the top bar (full width on the iPhone's Game page instead, #259), shown when there is
  something to drill (`drillScopes`, below).
- **Whose mistakes (#315).** `record.drillScopes(for: humanColor, in: model.result)`: vs the
  computer only `.mine` (your ? / ??, exactly as before); with a person as the opponent
  (online, or two players) also theirs. One scope → the button goes straight in; several →
  `confirmationDialog` "Drill whose mistakes?" attached to the button (a popover from it on
  iPad): "Mine (3)" · "Alex (2)" · "Both (5)" (two players: "White (3)" · "Red (2)" ·
  "Both (5)"), Cancel. The choice goes to `DrillView(…, scope:, opponentName:)`. In the drill a
  card of the other side's move is seen **from the mover's seat** (`flipped` = mover is Red,
  per card; your own cards as before) and reads "Dice 6 · 5 — find a better move for Alex",
  "Alex played" (`moverName`; two players drilling both: "White played" / "Red played") and
  "… vs the move played"; "You tried" stays (you are the one trying). Strings:
  `ios/scripts/add_online_review_strings.py`.
- **Debug.** `-debugReviewSample` (+ `-debugReviewAs red`, `-debugReviewLevel N`,
  `-debugReviewVariant <id>`), see RootView. Its analysis runs live, so it also shows the
  live rating + spinner. The App Store scene `-screenshotReview` opens complete, on the
  Game page on an iPhone in portrait (`-screenshotReviewMoves` for Moves).

## DebugOverlay.swift (T11 — debug eval overlay)

A toggleable, off-by-default panel exposing the AI's evaluation of the current
position. Read-only with **no effect on gameplay**. The open/closed state lives in
`GameView` (`@State showDebugPane`, #101) so each orientation places the open pane
where it fits: floating under the button in portrait, docked into the side panel
flow in landscape (never covering other chrome).

- **`DebugToggleButton(isOn:)`** — a `ladybug.fill` bug-icon button on a card-colored
  circle: amber when on, secondary ink when off.
- **`DebugOverlay(session:onHistory:width:)`** — a caramel card (`ChromeKit.cardColor`,
  ink text; `width` 240 fixed when floating, `nil` = fill the container when docked)
  with these rows:
  1. **Win-probability meter** — an olive (`doneTint`) `Capsule` fill over an
     `ink.opacity(0.12)` track, width = `geo.size.width * session.winProbability`
     (always WHITE's view), plus the numeric `%`.
  2. **Top moves** — the top-3 candidate moves. `agent.evaluateMoves(board, legalMoves,
     color:)` zipped with `legalMoves` → `(move.description, score)`, sorted desc,
     `prefix(3)`. Cached in `@State`; recomputed on `onAppear` and
     `onChange(of: positionSignature)` (a string of player/dice/legal-count/built-count/
     phase) — never per render, so Core ML isn't re-run needlessly. Recompute is **guarded
     to a clean turn-start** (`session.agent != nil && moveBuilder.built.isEmpty &&
     !legalMoves.isEmpty`) so a full move is never applied onto a partially-built sequence;
     shows `—` otherwise. `evaluateMoves` apply/undoes on the shared board on the main actor
     (the same actor that owns the board), leaving it unchanged.
  3. **Status line** — `session.currentPlayer` + the two dice values.
  4. **"Move history"** (#60) — a clock-icon button calling the `onHistory` closure
     (injected from `GameView`); opens the move-log sheet. Replaces the former
     standalone bottom-leading `HistoryButton`.
  5. **"↩ Undo decision"** — calls `session.undoLastDecision()`; amber when
     `session.canUndoLastDecision`, dim otherwise. This is the only surface for
     decision-level undo (stepped back from `ControlsView` which now only peels half-moves).

## OpeningRollView.swift (#33 — opening roll ceremony)

Pre-game screen that resolves the starting player before creating a `GameSession`. Shown
between mode picker and game (and again after "Play Again"), so every game picks its own
starter. Calls `onStart(EngineColor)` with the winner; `onBack` returns to the mode picker.
The board is the main visual; chrome mirrors `GameView`'s layout and text style exactly.

- **Layout** — responsive, matching `GameView`:
  - *Landscape*: board fills the height (`maxWidth:.infinity, alignment:.leading`, 8pt pad),
    chrome side panel (260pt, 12pt trailing + vertical pad; top-padded 44pt to clear the Back
    button corner).
  - *Portrait*: `VStack` — status block at top, `Spacer`, manual-row just above the board,
    board at bottom with `.layoutPriority(1)` (same pattern as `GameView`'s `ControlsView`).
  - Floating Back button in top-leading corner, styled identically to `GameView.BackButton`
    (amber tint `.opacity(0.22)` background, `.opacity(0.6)` stroke, `CaramelPalette.frameText`
    foreground).
- **`OpeningRollView`** — `humanColor`, `onStart`, `onBack` injected. State machine:
  - `.idle` — empty dice (`DieFace(value: 0)` = no pips), halo pulsing, "Tap the board to roll".
  - `.rolling` — 0.42s tumble animation (4× 0.09s easeInOut, same as `BoardDiceView`); halo hidden.
  - `.tied(h, a)` — shows tied values, "Tie (X vs Y) — rolling again…"; halo reappears; auto
    re-rolls after 1 second. The `if case .tied = rollState` guard prevents double fire if the
    auto-timer and a board tap race.
  - `.resolved(humanDie, aiDie, winner)` — "You / AI go first!" caption; manual-override row
    hidden. Auto-starts the game via `startGame(winner)` after 1 s. Tapping the board is a no-op.
- **Auto-start** — `startGame(_ winner:)` guards with `@State private var started: Bool` so
  neither the auto-timer nor the manual-override buttons can call `onStart` twice.
- **Board overlay** — `BoardView()` + a `GeometryReader` overlay calling `openingDice(in:)`,
  `.aspectRatio(1,.fit)`, `.contentShape(Rectangle())`, `.onTapGesture { startRoll() }`.
  `openingDice` builds a `BoardGeometry`, sizes dice at `geo.diceSize` (identical to game dice),
  and places:
  - *AI die*: `(boardCenter.x, boardCenter.y − step)` where `step = dieSize + 12·scale`
    (the same spacing used between normal horizontal game dice).
  - *Human die*: `(boardCenter.x, boardCenter.y + step)`. Rendered with `isHighlighted: showHalo`.
  Both dice use `DieFace(value:, size:)` (value 0 = empty face = "not yet rolled"). Each die
  gets its own `.rotationEffect` / `.scaleEffect` so it tumbles around its own center.
  The human die reuses `DieFace.isHighlighted` (the same `CaramelPalette.hl` gold ring that the
  game dice show during `awaitingRoll`) rather than a bespoke overlay.
- **Chrome text** (`statusBlock`) — `ChromeType.headline` title plus the roll prompt at
  `ChromeType.body` in **full ink** (#101): "Tap the board to roll" is the screen's call to
  action, not a dimmed caption.
- **`manualRow`** — `@ViewBuilder`; "Or choose manually:" caption + "You start" / "AI starts"
  (`ChromeButton(role: .secondary)`) while not resolved; hidden (`EmptyView`) once resolved
  (game is auto-starting).
- **Layout (#101)** mirrors `GameView`: landscape = board leading + a 280pt panel (Back row,
  then the `statusBlock` in a `.chromeCard`, then `manualRow` directly beneath — nothing
  pinned to a far corner); portrait = a top bar (Back leading, `statusBlock` centered via
  `ZStack`) with `manualRow` right below, then the bottom-anchored board.

## RootView.swift (T10 — root navigation + mode picker; #61 save/load)

The app's top-level view: switches between the caramel **mode picker**, the opening roll,
and a live game. Owns all save/load wiring (#61) through a single `SaveStore.default()`.

**Variants (#143, #189).** The variant is chosen in the new-game sheet (`NewGameSheet`,
`settings.variant`); the start screen shows it in the play button's setup line.
When the setup's model is missing (`NewGameSetup.aiAvailable`) the play button is
replaced by a "The computer is still learning …" note (the adjust button stays, so another variant can
be picked); "Two players on this iPad" (`beginTwoPlayer`) is always offered with the remembered
variant + length — White-facing board,
starter from `variant.startingPlayer(default: .white)`, no match, no W/L record, review via the
variant's model if bundled. `makeSession(humanColor:startingPlayer:variant:vsAI:)` builds the
session with `GameConfig(variant:)` + `makeAgent(config:)`. Play Again / Next game / Rematch
keep the on-screen game's variant and mode (and colour — except Play as **Random**, #189, where
Play Again / Rematch draw a new side via `newGameColor`; Next game keeps the match's side). Resume (picker + cold launch) loads the agent for
the **save's** variant and refuses a vs-AI save whose model is missing (`SavedGameRow` shows it
disabled with the badge; subtitles name the variant / "two players"). The finish hook is
`onGameFinished(winner?, points)`: W/L only for decided vs-AI games, every game logged (draws
too), and `match.recordGame(winner:points:)`.

- **`RootView`** — `@StateObject statsStore: HumanStatsStore` (the human W/L history, #64) plus
  `@State` vars: `session: GameSession?`, `humanColor: EngineColor`,
  `pendingHumanColor: EngineColor?`, `autosaveName: String` (the current game's stable display
  name — a timestamped `"Game · <date>"` default via `newAutosaveName()` for a fresh game, or the
  resumed game's own name). Body is a three-way branch inside `Group { }.onChange(of: scenePhase)`:
  - `session != nil` → `GameView(session:stats:onBack:onNewGame:onSave:onAutosave:)` (`stats =
    statsStore.stats`, #64). `onBack` auto-saves then resets `session = nil`. `onNewGame` (Play
    Again) sets `session = nil` and `pendingHumanColor = humanColor`, routing through the opening
    roll. `onSave` writes a named manual save; `onAutosave` is `persistAutosave`.
  - `pendingHumanColor != nil` → `OpeningRollView`. On resolution mints a fresh `autosaveName`,
    stores `humanColor`, clears `pendingHumanColor`, and creates the session.
  - else → `ModePickerView`. Tapping a color sets `pendingHumanColor`.
  `makeSession(humanColor:startingPlayer:)` builds `GameSession(startingPlayer:, aiColor:
  humanColor.opponent)` and calls `start()`. The UI-test hook bypasses the opening roll and
  passes `startingPlayer: .black` explicitly.
- **Save/load lifecycle (#61).**
  - **Auto-save** (`persistAutosave`) fires after **every move** (`GameView`'s
    `.onChange(of: session.history.count)`) and **every roll** (#171, `.onChange(of:
    session.rollRevision)` — the snapshot then carries the turn's `pendingRoll`, and the resume
    paths' `start()` re-enter that turn with the same dice instead of rolling), as well as on `scenePhase == .background`
    (`@Environment(\.scenePhase)` + `.onChange`) and on Back. It writes the in-progress game to
    the single reserved autosave slot under the game's stable `autosaveName`
    (`store.writeAutosave(session.snapshot(name:))`), overwriting it each time so only the
    **last** in-progress game is kept. It **clears** the slot instead if `session.isTerminal`
    (finished games are never resumed), and no-ops on the picker (`session == nil`) so a prior
    autosave survives. IO is synchronous so it completes before the app suspends.
  - **`newAutosaveName()`** mints the timestamped `"Game · <date>"` name (medium date + short
    time, the same convention the manual-save dialog defaults to), generated once per game and
    kept stable across that game's per-move autosaves so the slot reads as one coherent identity.
  - **Auto-resume** (`autoResume`, called from `init`) loads a non-terminal autosave and replays
    it via `GameSession.resume(from:agent:)` + `start()`, landing the cold launch back in the
    game (acceptance criterion 1); a terminal autosave is discarded so launch shows the picker.
    The `-uiTestGame` launch arg still takes priority (deterministic Black-to-move game).
  - **`-debugReviewSample`** (DEBUG builds only, `DebugReviewSample.swift`, #232) opens a
    full-screen `GameReviewView` over the root at launch, on a seeded sample game (house
    Plakoto, you = White vs the computer, 24 plies of seeded random legal moves, then the
    computer wins by resignation) — straight into review/drill for checking their visuals,
    with plenty of blunders to drill. Nothing is saved or counted. #233 options:
    `-debugReviewAs red` reviews as Red (the computer plays White and starts), and
    `-debugReviewLevel N` records the computer's level (N < 8 makes its mistakes show on
    the chart and its cards carry level badges; unset = unknown = full strength); #256:
    `-debugReviewVariant <id>` (`portes`, `fevga`, `plakoto_standard`) plays the sample in that
    variant (its model analyses it), for the 2-point "points" wording. Combine with
    `-settings.appearance light|dark` and `-AppleLanguages "(fa)"` (argument-domain
    overrides) for screenshots, e.g.
    `xcrun simctl launch <udid> com.plakoto.TavliApp -debugReviewSample -settings.appearance dark`.
  - **`-debugOnlineDice`** (#272, DEBUG only, `DebugOnlineDice.swift`): a full-screen online
    `GameView` over an in-memory one-device match (`DebugOnlineService`: every write succeeds; you =
    White on turn vs "Alex", best of 3, house Plakoto unless `-debugOnlineDiceVariant <id>`), with
    the real `OnlineMatchController` + value net, so the shared-dice tag, the card and weighted rolls
    can be checked without the server. `-debugOnlineDiceLevel N` (−4…4 from your side) sets the dice
    first, `-debugOnlineDiceCard` opens the card over the game. Nothing is saved or sent.
    #282: `-debugOnlineDiceRatings 1350,1650` (yours, Alex's; both established) shows the
    "Fair game" note before the first roll.
  - **`-debugHandicapBearOff`** (#236, `#if DEBUG` only, checked first): you (White) vs the
    computer in a handicap game (you: head start 2, rerolls 2, hints 3; computer: moderate weighted
    dice) seeded straight into a bear-off with 12 White / 10 Red off — for checking the two-digit
    counters and the handicap card. Its board is set, not replayed, so it is never autosaved,
    logged or counted (`isDebugSeededGame`). Launch with
    `xcrun simctl launch <udid> com.plakoto.TavliApp -debugHandicapBearOff` (the same
    `-settings.appearance` / `-AppleLanguages` overrides work).
  - **App Store screenshot scenes** (#184, `#if DEBUG` only, `ScreenshotScenes.swift`), driven by
    `ios/scripts/appstore_screenshots.sh` (builds once, then per locale × device launches each scene and
    saves `<outdir>/<locale>/<device>/NN-name.png`, plus `iphone-medium/`: each iPhone shot scaled
    1320×2868 → 1206×2622, App Store Connect's required "iPhone with Dynamic Island (medium display)" size). Every scene runs on `ScreenshotFixture.swift`, a
    **generated** realistic house-Plakoto game (you = White vs the level-8 computer; you play 1-ply with
    some selection noise) with its complete review analysis + dice luck embedded as Swift literals —
    regenerate it with the env-gated `ScreenshotFixtureGenerator` test (command in its header). Scenes also
    force, in the volatile argument domain (never persisted), the win-probability bar on and level 4.
    - `-screenshotGame`: the fixture's mid-game game (`playPlies`) replayed to just before one of your
      turns with both sides pinning and the game still open (`gamePly`, `darkGamePly` in dark appearance,
      or `-screenshotGamePly N`), that ply's dice already rolled (via `pendingRoll`). Never autosaved,
      logged or counted (`isDebugSeededGame`).
    - `-screenshotReview`: `GameReviewView` on the fixture's review game, opening on your worst move (or
      `-screenshotReviewPly N`); `GameReviewModel` shows the fixture's analysis + luck as is (no
      background job, so no spinner). On a phone in portrait it opens on the Game page (chart, summary,
      mistakes, #259); add `-screenshotReviewMoves` for the Moves page (board + move card) on that move.
    - `-screenshotDrill` (+ `-screenshotDrillSolution`): `DrillView` on the fixture's mistakes, opened on
      its last card (so not the review scene's position); with the second flag on its solution (your move
      amber vs best blue).
    - `-screenshotHandicap`: the handicap builder sheet (page-sized on iPad) over the start screen with a
      preset (you: head start 2, moves first, 2 rerolls, 3 hints). `-screenshotNewGame`: the new-game sheet
      over the start screen.
    - The ladybug debug-pane toggle is hidden in every scene.
  - **Resume from the list** (`resume(_:)`) loads the chosen `SaveMetadata`, derives `humanColor`
    from `save.aiColor.opponent`, carries `save.name` forward into `autosaveName` (so continued
    play keeps the same identity), and switches into the replayed session.
  - Human color is recovered from `save.aiColor` (the human is the AI's opponent); a save with no
    AI color defaults the human to White.
- **Win/loss recording (#64).** A `.task(id: session.map(ObjectIdentifier.init))` modifier on the
  branch arms each live session's game-over hook: `session.onGameOver = { winner in
  store.record(humanWon: winner == humanColor) }` (capturing the `statsStore` + color by value).
  Keying on session identity means it covers **every** entry point uniformly — opening roll,
  resume from the list, and cold-launch auto-resume — rather than wiring at the (static) creation
  sites; it skips the `-uiTestGame` session so test runs never write stats. It runs synchronously
  (no `await`) well before any game can end, so the hook is always armed in time. Observing
  `statsStore` re-renders `RootView` when a game is recorded, so the win overlay and picker read
  fresh `stats`.
- **`ModePickerView(store:stats:onPlay:onTwoPlayer:onResume:onReviewGame:onPlayOnline:)`** (#101, slimmed
  in #174, quick play #189) — `#ece6dc` background. Top to bottom:
  - **Top bar** — three 44 pt icon buttons, trailing: My Record (`chart.bar.fill` → the fitted
    `statsSheet`: "My Record" header + **Done** around `StatsPanelView`, `.height(480)` detent),
    My games (`tray.full.fill` → `MyGamesSheet`, game history), Settings (`gearshape.fill` → `SettingsView`).
  - The Cormorant Garamond **"Tavtav"** wordmark (the app's name, #192).
  - **`ContinueCard`** — only while an autosave exists (`saves.first(where: \.isAutosave)`):
    one tappable `.chromeCard()` — amber `arrow.clockwise.circle.fill`, "Continue last game",
    the mode line (variant, "· two players", "Full Tavli ·" prefix) and a date · moves line;
    chevron, or `AIUnavailableBadge` + disabled when its vs-AI model is missing.
  - **`playPair`** (#189) — an `HStack` (`.fixedSize(vertical)` so both are one height) of:
    - **`playCard`** — one full-width primary button: "Play the computer" + a `PlayAsChecker`
      (ivory / red / split for Random) over the remembered setup as a subtitle
      (`NewGameSetup.summary`: "Level 3 · Plakoto · Best of 3", Full Tavli "Level 3 · Full
      Tavli"). #258 `summaryLine`: with `showsHouseRulesTag` the wolf tag goes beside the
      subtitle when it fits (`ViewThatFits`, iPad) or on its own line under it (a phone; the
      button grows ~20 pt, still fits a 13 mini without scrolling). Tapping starts at once (`onPlay` → `RootView` resolves the colour with
      `PreferredColorSetting.resolve()` and calls `beginGame` / `beginFullTavli`). No model →
      the "The computer is still learning …" note in its place (a card on a phone).
    - **`adjustButton`** — a square `.secondary` `slider.horizontal.3` button ("Game setup")
      presenting `NewGameSheet`. The sheet's Play sets `playAfterSheet` and dismisses; the
      sheet's `onDismiss` then calls `onPlay`, so the game starts only after the sheet is gone.
      On iPad the sheet is form-sized (`FormSheetSizing`: `.presentationSizing(.form)` on iOS 18+).
    On iPad the play pair sits in its own `.chromeCard()`.
  - **Secondary rows** — "Two players on this iPhone/iPad" (`onTwoPlayer`, remembered variant +
    length) and "Play Online" (`onPlayOnline`, #134), full-width `.secondary` buttons with a
    leading icon + chevron.

  The match-length pill and the "<variant> · change in Settings" line were removed in #189 (the
  sheet is the single source for variant, level, Play as and length).

  **Layout.** Phone: one column (≤ 440 pt), spacing 14, inside `FitOrScroll` — fits a 13 mini
  without scrolling; big Dynamic Type / landscape scrolls. iPad: same order in two 380 pt
  columns 32 pt apart — left `leadColumn` (Continue + play card), right `trailColumn` (the two
  secondary rows) — centred under the wordmark. Loads
  `store.list()` into `@State saves` on appear and again when the "My games" sheet closes.
- **`MyGamesSheet(saveStore:onResume:onReview:)`** (`GameHistoryViews.swift`; was
  `SavedGamesSheet`, which listed only manual saves and so was empty for most players) — "My
  games" header + **Done**, then two sections in one `ScrollView`/`LazyVStack`: **In progress**
  (the autosave as "Continue last game" first, then the manual saves, `SavedGameRow`) and
  **Finished** (every logged game, newest first, `HistoryGameRow`; the list is read off the main
  thread), or the empty state "No games yet" / "Every game you finish is kept here, with its
  review and drill." Tapping a save dismisses and resumes; tapping a finished game sets
  `reviewAfterSheet` and dismisses, and the sheet's `onDismiss` calls `onReviewGame(id)` →
  `RootView.historyReview = GameHistory.reviewItem(gameId:)` → a root `.fullScreenCover(item:)`
  with `HistoryReviewScreen` (`GameReviewView` with the game's local colour, the online opponent's
  name, `AnalysisService.app.agent(for:)`). The same cover shows the review / drill restored at
  launch (`GameHistory.restoredReview()` in the root `.task`, followed ~4 s later by
  `GameHistory.catchUpAnalysis()`).
- **`HistoryGameRow(meta:onOpen:)`** — leading result icon (`trophy.fill` amber = won,
  `flag.fill` lost, `equal.circle.fill` draw, `person.2.fill` two players), title "You won ·
  Plakoto" / "Red wins · Fevga" (+ "· Double game · 2 points"), ⚖ `scalemass` when a handicap was
  on, the opponent line ("Computer · Level 6", "Two players", the online name; + "· Best of 3 ·
  Game 2" / "· Full Tavli · Game 3") and "date · n moves" (`HistoryCopy`). Disabled (no chevron)
  when no ply moved.
- **`SavedGameRow(meta:onResume:onDelete:)`** (#61) — `doc.fill` icon (the autosave: amber
  `arrow.clockwise.circle.fill` + "Continue last game"), the save's name, its mode line and date
  · moves line (`SaveCopy.mode`/`detail`), a trailing 44 pt trash button (manual saves only).
  Disabled + `AIUnavailableBadge` when a vs-AI save's model is missing (`SaveCopy.resumable`; a
  Full Tavli save needs every leg's). Flat card row: `ChromeKit.cardColor` fill, small shadow.
- `EngineColor` is a `private typealias` for `TavliEngine.Color` to disambiguate from
  `SwiftUI.Color` (mirrors `GameView`'s `SColor`).

## Full Tavli (#144 — `FullTavliViews.swift` + `RootView` wiring)

- **Mode choice.** `ModePickerView`'s match-length pill offers "Full Tavli"
  (`MatchLengthSetting.fullTavli`; the online lobby iterates `onlineCases` without it), captioned
  with the leg order "Portes → Fevga → Plakoto" (#174). In Full Tavli mode the play card is gated on
  every leg's model (`FullTavliSession(...).isAIAvailable()`) with a "still learning some of the
  Full Tavli games" note; "Two players on this iPad" always works.
- **Running it.** `beginFullTavli(humanColor:)` (`nil` = two players) creates the session via
  `AppSettings.newFullTavli` (Plakoto leg per the House rules switch, #258), names every leg
  `"Full Tavli · <date>"`, and `startFullTavliLeg` builds each leg's session for the leg's
  variant (its own agent). Starter = single-game rules: vs AI the starting-player setting or the
  opening-roll ceremony (`pendingVariant`/`pendingHumanColor`; backing out of leg 1 cancels the
  session, later legs return to the transition screen), two players
  `variant.startingPlayer(default: .white)`. `onGameFinished` records the leg (game log + W/L as
  for any game) and immediately autosaves the finished leg with the updated session.
- **Handicap (#246).** `beginFullTavli` resolves the builder once
  (`HandicapPreferences.setupForFullTavli`: weighted dice, rerolls, hints, moves first) into
  `FullTavliSession.handicap`; every leg (`startFullTavliLeg`, and the opening-roll completion)
  plays `ft.setupForCurrentLeg` (fresh tokens). "Moves first" makes that side start **every leg**
  with no opening roll (vs AI the forced starter skips the ceremony; two players
  `ft.startingPlayer(default:)`). `onGameFinished` calls `ft.carryHandicap(from: session.record)`
  before recording the leg, so a mid-leg change on the handicap card (#236) runs on to the next
  legs. The session (with its handicap) is in every leg's autosave, so it survives a relaunch mid-leg
  (the leg's tokens from `GameSave.handicap`) and between legs; changing the builder afterwards
  doesn't touch a running session. Each leg shows the review note / lands in My Record's handicap
  block like any handicap game.
- **Screens.** During play `GameView.FullTavli` shows `FullTavliScoreboardView`; at game over
  `FullTavliLegOverlayView` on the shared `GameOverCard` (verdict + points, score, Continue /
  Review if the leg's model is bundled and the leg has moves / History / Back to menu). The
  between-legs and result screens' score card sets the digits in `ChromeType.scoreDisplay`
  (system face, bold, monospaced — lining figures like the in-game scoreboard; the Cormorant
  display face's old-style numerals read "o — ɪ"). Continue sets `fullTavliScreen` to `.transition`
  (`FullTavliTransitionView`) or `.result` (`FullTavliResultView`, "New Full Tavli").
- **Persistence.** `persist(session:fullTavli:name:store:)` writes `snapshot(name:fullTavli:)`;
  a terminal game is cleared only when there is no unfinished session. Manual saves carry the
  session too. `prepareResume` (picker + cold launch) reconciles via
  `FullTavliSession.resume(savedGame:)`: mid-leg → the replayed session, between legs → the
  transition screen, complete → the result screen (cold launch then clears the autosave). A
  vs-AI session save needs every leg's model (`resumeAgent`, `SaveCopy.resumable`); its row
  subtitle is prefixed "Full Tavli ·".

## NewGameSheet.swift (#189 — "Play the computer")

The new-game sheet, opened by the start screen's adjust button. Background
`ChromeKit.cardColor`; a `FitOrScroll` column (≤ 560 pt; 20 pt gutters on a phone, 32 on iPad)
that fits a 13 mini without scrolling. Every control writes its `@AppStorage` key as it is
tapped (defaults equal the `AppSettings` accessors), so the start screen's subtitle and "Two
players" pick the choices up immediately — there is no Cancel/commit step.

- **Header** — "Play the computer" (`ChromeType.title2` bold) + a 44 pt `xmark` close.
- **Variant** — `SegmentedChoice` over `GameVariantSetting.pickerCases` (#258: Plakoto · Portes ·
  Fevga, Plakoto = standard rules; a stray stored house `plakoto` shows as Plakoto) by `shortLabel`
  + the one-line `rulesReminder` of `NewGameSetup.played` (the choice with the House rules switch
  applied). With House rules on and a Plakoto game in the setup (`showsHouseRulesTag`: Plakoto, or
  Full Tavli for its Plakoto leg) the wolf tag (`HouseRulesTag`) sits between the picker and the
  caption. In Full Tavli the row is dimmed (0.45) + disabled and the caption reads "Full Tavli
  plays all three variants in turn." (its Plakoto leg follows the House rules switch).
- **Level** — four number chips 1…4 (44 pt phone / 50 pt iPad; selected = solid amber
  `ChromeTheme.undoTint`, others `ChromeKit.trackColor`) + "Level N · <description>"
  (`AILevelCopy`).
- **Play as** — three tiles White · Random · Red with a `PlayAsChecker`; selected = raised
  `ChromeKit.selectedSegmentColor` fill + 2 pt amber stroke.
- **Length** — `SegmentedChoice` over `MatchLengthSetting.label` (Single game · Best of 3 · Full
  Tavli) + `caption`.
- **Handicap** — a compact row (`handicapSection`): the current `HandicapPreferences.summary` ("Off" / items) + chevron on a `trackColor` pill (44/50 pt), id `newGameHandicapRow`; opens the same `HandicapSettingsView` sheet as Settings (nested sheet), editing the same `settings.handicap`. Sits between Length and Play.
- **Play** — full-width `.primary` `ChromeButton` (`title3` bold) → `onPlay`. Disabled (0.45)
  with the "The computer is still learning …" message above it when `NewGameSetup.aiAvailable` is false.

Helpers in the file: `NewGameSetup` (variant/level/playAs/length/houseRules → `played`,
`showsHouseRulesTag`, `aiAvailable`, `summary` ("Level 4 · Plakoto · Best of 3", the tag is drawn
beside or under it by the start screen), `unavailableMessage`; shared with the start screen), `SheetSection` (quiet label over content),
`SegmentedChoice` (recessed `trackColor` track, the selected option on a raised
`selectedSegmentColor` pill — the mockup's look, which the system segmented picker can't take),
`PlayAsChecker` (also on the start screen's play button).

## SettingsView.swift (#77, regrouped in #174, trimmed in #189)

A sheet (from the start screen's gear and the in-game gear), Caramel-styled — not a stock
`Form`: a "Settings" title + **Done**, then `.chromeCard` sections (uppercase headline) inside
a `ScrollView` capped at 560 pt. Every control binds to `@AppStorage`; each default equals its
`AppSettings` accessor.

- **Game** — *Play as* (`PreferredColorSetting` White / Random / Red, default **White**; also in
  the new-game sheet), *Auto-roll* (default **on**), *House rules* (#258, `SettingsKey.houseRules`,
  default **off** for everyone; `houseRulesRow`: title + a head-only `HouseRulesTag`, caption
  "Only for Plakoto: bear off with exact rolls only, you don't have to use both dice, pinning the
  mother checker wins at once, and every win counts one point." — the differences of house
  Plakoto from the standard rules, `docs/variants/plakoto-standard.md`). On: every *new* Plakoto
  game (single, Best of 3, Full Tavli's Plakoto leg, vs the computer and two players, online
  invites) is house Plakoto; games already started / saved / resumed keep their own rules.
- **Advanced** — *First move* (`StartingPlayerSetting`: opening roll / I start / Computer
  starts). (*Analyze during play*, #146, was removed in #243: the background analysis pauses
  while the computer thinks, so it no longer slows it and always runs; the key
  `settings.inPlayAnalysis` is deleted once at launch.)
- **Display** — *Appearance* (#191, `AppearanceSetting` System / Light / Dark, key
  `settings.appearance`, default **System**), *Animate computer moves* (default on),
  *Win-probability bar* (default off).

Row builders: `choiceRow` (title + segmented picker + caption), `toggleRow`. Variant, match
length and the AI level moved to `NewGameSheet` (#189); the #108 strength slider is gone (its
stored value is migrated to a level at launch). Manual dice entry (`DiceModeSetting`) was
removed in #174; a stale `settings.diceMode` value in `UserDefaults` is simply never read.

## StatsPanelView.swift (#64 — human W/L panel)

The iPad analogue of the CLI's post-game summary box. A **pure** view of a
`HumanGameStats` (from `TavliEngine`) — no persistence or game logic; the store lives in
`RootView`. Hosted in two places: inside `WinOverlayView` (auto-shown after every game,
`embedded: true` — a tinted inset instead of a second card; `condensed: true` in iPhone
landscape shows only a caption header + the overall line) and from the mode picker's
"My Record" sheet.

- **`StatsPanelView(stats:)`** — a flat `.chromeCard` (#101; max content width 352) with a
  Cormorant Garamond "Human vs AI" header. When `stats.total == 0` it shows a "No games yet"
  empty state; otherwise three sections:
  1. **Overall** — `{wins}W – {losses}L (NN%)` over a thin win-rate `Capsule` bar
     (`width = proxy.width * stats.winRate`).
  2. **Sparkline** — a `Last 20` / `All N` label over a row of dots for `stats.recent`
     (oldest→newest): filled **green** (`#6a8a4a`) for a win, **brick-red** (`#b0563f`) for
     a loss.
  3. **Streak** — `"{n} wins/losses in a row ↑/↓"`, tinted to the streak color.
- Reuses `CaramelPalette` + `Color(hex:)` (same target) via a local `SColor` typealias (so a
  bare `Color` stays unambiguous against `TavliEngine.Color`); a small private `Palette`
  enum holds the panel-local colors. Carries `accessibilityIdentifier("statsPanel")`.
- `#Preview`s: a mixed record over the light picker background, and the empty state over the
  dark scrim.

## Handicap views (#148 — `HandicapSettingsView.swift`, `HandicapViews.swift`, `HandicapSettings.swift`)

Tier-1 and tier-2 handicaps (engine: `ios/REFERENCE.md` "Handicaps, tier 1" / "Handicaps, tier 2"). **Hidden unless used**
(concept §7): nothing on the start screen or new-game sheet; the game, review and stats change
only when a handicap is active / exists.

- **Settings (`HandicapPreferences`, target root).** One JSON value under `settings.handicap`
  (`@AppStorage` string): `enabled` + per item a value and a favoured **role** (`HandicapRole.a` =
  "You"/"White", `.b` = "Computer"/"Red"); weighted dice as `dice` (the level, a
  `HandicapDiceStrength` step Off … Very strong) → `weightedDice`, always **fixed gain** (#282: the
  only mode; g = 0.1 / 0.2 / 0.4 / 0.7 pp per roll from `WeightedDiceMode.fixedGain.strengths`).
  A stored `diceMode` (lean / hybrid) is no longer a field and is ignored on decode, so such a save
  loads as fixed gain at the same level. Prefs saved before #261 (no `diceMode`, `dice` = a step of
  the old β grid 0.3 / 0.6 / 1.2 / 2.0) migrate on decode to fixed gain via
  `WeightedDice.migrating(beta:)` (Slight/Moderate → level 1, Strong → 2, Very strong → 3). `setup(humanColor:)` resolves roles into a
  per-colour `HandicapSetup` (vs the computer `.a` = the human, hints always the human's; two
  players `.a` = White). **Per variant (#246):** offline, vs the computer or two players, in every
  variant — `setupForNewGame(humanColor:variant:)` (a single game or every game of a
  best-of-three) = load + resolve + `HandicapSetup.restricted(toVariantID:)` (outside house Plakoto
  the head start and rule changes are dropped; nothing left → `nil`, a normal game);
  `setupForFullTavli(humanColor:)` = the same restricted for Full Tavli (weighted dice, rerolls,
  hints, moves first), stored in `FullTavliSession.handicap` when the session starts (so the
  preference no longer matters for that session). `isSet(_:)` / `leftOut(variant:fullTavli:)`
  feed the builder's warning. `HandicapTableResource`
  loads the bundled `HandicapTable.json`; `HandicapCopy` words the tag sheet ("You: 2 checkers start
  6 points ahead", "Dice favour Red moderately").
- **Settings card.** `HandicapSettingsRow` is a standalone `.chromeCard` at the end of
  `SettingsView` ("Handicap" + "Off"/summary + chevron) presenting `HandicapSettingsView` as a sheet.
- **Builder.** `HandicapSettingsView`: header + intro, a card with the master toggle, the label
  switch (`@State vsComputer`, labels only) and the applicability note (#246, three caption lines:
  "Plakoto with House rules, single game or Best of 3: every item." / "Every other game and Full
  Tavli: weighted dice, rerolls, hints and moves first." / "Offline games only."; plus a brick
  warning when the next game — the remembered variant + length — leaves set items out: "Your next
  game is Fevga: the head start and rule changes are left out.", or "… so it will be played without
  a handicap." when nothing set applies). Items the next game can't use stay **visible but
  disabled** (dimmed controls) with a 🔒 reason from `HandicapSetup.availability` ("Off in Full
  Tavli: only in a Plakoto single game or Best of 3 with House rules." / in Plakoto without the
  switch "Needs House rules: turn them on in Settings." / "Off in Fevga: only in Plakoto with House
  rules (turn them on in Settings)." — #258: house Plakoto is the switch, never a game of its own;
  the next game = the picked variant + length + the switch, `@AppStorage` live): the head start card (reason under its caption) and the whole "Rule changes"
  group (reason under the heading). "Moves first" reads "Starts every game of Full Tavli; no opening
  roll." for Full Tavli. Then one `itemCard` per item (title, segmented side picker ≤ 210 pt — on a phone only, a
  `ViewThatFits` drops the picker below the title when the row can't fit it, e.g. Greek "Υπολογιστής", #225 — an integer
  `Slider` with its value label or a toggle, a caption), dimmed/disabled while off, then the estimate
  card. The estimate evaluates side A as White (colour-symmetric) with the start rule the app would
  use: two players → White starts; vs the computer → Settings "First move" (opening roll = roll-off).
- **Estimate.** `HandicapEstimateModel.update(setup:rule:variant:)` (`variant` `nil` = Full Tavli):
  only house Plakoto is measured (#246, `HandicapEstimator.isMeasured`); anything else publishes
  `notMeasured` ("Not measured yet for Fevga." / "… for Full Tavli.") and `HandicapEstimateView`
  shows that line under "Estimated win chance" instead of a number (builder, in-game card). The
  model (`@MainActor`) caches one Plakoto `Agent`, recomputes
  `HandicapEstimator.positionWhiteWinChance` off the main actor when the setup/rule key changes, and
  combines with the table. `HandicapEstimateView` prints "Estimated win chance (approx.)" /
  "You 57% · Computer 43%", the unmeasured line ("Weighted dice and rerolls: not measured yet, so
  not in the number."), the hints note, and "If both played at the computer's full strength."
- **Game.** `HandicapTagButton` (icon-only `compact` in the iPhone nav bar and iPad portrait top
  bar; labelled under the status card in the iPad landscape panel) shows ⚖ plus the favoured
  side's checker dot (`HandicapSideDot`, #236; none when even; VoiceOver "Handicap, favours You" /
  "Handicap, even"): `HandicapEstimator.favouredSide` — a one-sided setup needs no net; a two-sided
  one runs its own `HandicapEstimateModel` (start position, `.fixed(session.startingPlayer)`) and
  shows the table-only favourite meanwhile. It opens `HandicapInfoSheet` as a **card**
  (`.presentationDetents([.medium, .large])` on a phone; the iPad keeps its `.large` sheet): header "Handicap" + "● Favours You" / "Evenly
  balanced" + Done; one card per side (You first vs the computer, White first for two players) with
  the weighted dice (`WeightedDiceEditor`, below), a "Rerolls left" stepper
  (0…4) and, for a human side only, a "Hints left" stepper (0…5) — each change calls
  `session.adjustHandicap` (from the next roll; dice/hints disabled without a `handicapAgent`, all
  disabled once the game is over); the caption "Changes count from the next roll and carry over to
  the next games of a Best of 3 or Full Tavli." (#246: a Full Tavli leg's final setup runs on to the
  next legs, `FullTavliSession.carryHandicap`); a read-only "Set at the start" card (`HandicapCopy.lines(...,
  adjustable: false)`: head start, moves first, overshoot, safe point, checkers, home size — they
  can't change mid-game because replays and the review rebuild the game from them); the estimate
  only before the first move (`record.plies.isEmpty`; it is a start-position number); the fair-dice
  caveat when `setup.altersDice`. The tokens' change autosaves through the existing
  `.onChange(of: session.handicap)`. `ControlsView` shows
  `HandicapActionsRow` above Undo/Done only in a handicap game: "Reroll (n left)" / "Hint (n left)"
  for the human on move (disabled when not allowed), side by side or stacked (`ViewThatFits`), then
  "Best move shown in blue" or "Computer used a reroll (n left)". `PlayableBoardView` draws
  `session.hint` as a blue `MoveHighlightView` over the checkers. `GameView` autosaves on a token
  change, hides the vs-Computer record in the win overlay of a handicap game, and passes
  `record.handicap` to the history notation.
- **Weighted dice (#261, fixed gain only since #282).** `WeightedDiceEditor(level:)` (in
  `HandicapViews.swift`, used by the builder's "Weighted dice" card and by each side of the
  handicap card): the strength slider with its label (Off → Very strong) and one caption line from
  `weightedDiceExplanation(level:)` (`HandicapSettings.swift`): "About +0.4% win chance per roll on
  average, steady through the game." (the level's g, first step when off; a win-chance-equivalent pp
  in 2-point variants too; since #271 the bend is mirrored, so every roll — the favoured side's and
  its opponent's — moves the favoured side's chance by about g). There is no mode picker: lean and
  hybrid were dropped from the app (the Lean / Hybrid / mode strings are gone from
  `Localizable.xcstrings`). The builder keeps its general caption under it. Checked on an iPhone 13
  mini (en/de, light/dark): nothing cut off. **Estimate:** weighted dice are never in the number
  (no mode is measured): in house Plakoto the estimate keeps the other levers and adds "Weighted
  dice: not measured yet, so not in the number." (`unmeasuredLine` maps every `weighted_*` kind to
  "Weighted dice"); elsewhere the whole estimate already says "not measured yet". The favoured-side
  dot still counts weighted dice roughly (`WeightedDice.approximateLogOddsShift`).
- **Tier 2 (P3b).** `HandicapPreferences` adds `overshoot`/`overshootSide`, `safePoint`/
  `safePointSide`, `checkersA`/`checkersB` (a count per role, neutral: more is the advantage) and
  `homeSize`/`homeSizeSide` (default side `.b`); `hasTier2`; summary parts "Overshoot bear-off · Safe
  point 6 · Checkers 17–15 · Home 4 points". The builder adds a "Rule changes" heading and four cards
  in the tier-1 style: Overshoot bear-off (side + toggle), Safe point (side + segmented Off/2…12),
  Checkers (one `Stepper` row per role, 13…17), Home size (side + segmented 6/5/4/3). The estimate
  model reuses its last net position estimate when only tier-2 items change (they come from the
  table), so those edits update instantly. `HandicapCopy.lines` adds "You: may bear off with a higher
  die", "safe point 6 (a lone checker there can't be pinned)", "plays with 17 checkers", "bears off
  from the last 4 points only".
- **Board cues (`HandicapBoardCuesView`).** A `Canvas` overlay between `BoardView` and the
  highlights/checkers, drawn only when the board's `config.handicapRules` is set: a shield SF Symbol
  in the side's checker fill/edge colours on the frame strip at the base of its safe point, and for
  a smaller home the non-counting points of its home quadrant tinted with
  `CaramelPalette.homeCueShade` (light/dark pair) plus a line in its checker colours along the frame
  under the counting points. Used by `PlayableBoardView` (game + drill) and the review board
  (`record.replayConfig`). Stacks of 16/17 use the existing count label; `CheckerStyle` is no longer
  `fileprivate` (the cues reuse it). The review notation and drill use `record.replayConfig`.
- **Review.** `GameReviewView.topBar` adds `HandicapReviewNote` ("Handicap game: win chances
  assume fair dice") when `record.handicap.altersDice`.
- **Stats.** `RootView` records a finished vs-Computer handicap game with its setup
  (`statsStore.record(humanWon:handicap:)`) — every game of a handicap match too, never the
  vs-Computer record (the match overlay shows no record at all); My Record shows `HandicapRecordBlock` under
  `StatsPanelView` only when `handicapStats.total > 0` (the sheet grows from 480 to 680 pt then),
  with "n adjusted during the game" when any had their handicap changed mid-game
  (`statsStore.adjustedHandicapGames`, #236).
- **Starting games.** `RootView.beginGame` / opening-roll completion / `beginTwoPlayer` call
  `HandicapPreferences.setupForNewGame`; a forced starter ("moves first") skips the opening roll;
  `makeSession(handicap:)` gives a two-player game a `handicapAgent` when the setup needs the net;
  `prepareResume` does the same for a two-player handicap save. A best-of-three's next game
  (`startNextMatchGame`) reuses the finished game's `record.handicap?.forNextGame` (the setup the
  match started with, or its final values if adjusted mid-game, #236; fresh tokens, not marked
  adjusted; adjusted down to nothing = a normal game) and its starter is `HandicapSetup.startingPlayer(for:default:)` ("moves
  first" beats the alternation); "Rematch" re-reads the settings via `beginGame`. Full Tavli legs
  never get one.
- **Online: the shared weighted dice (#272, `HandicapOnlineViews.swift`).** The only handicap
  online; everything else above stays offline (the card says "Other handicaps are only for games
  on this device."). `GameView.Online.controller` (set by `OnlineGameView`) makes
  `GameView.handicapTag(compact:)` show `OnlineDiceTagButton` in all three tag places (iPad panel
  label form, iPad portrait bar and the phone's nav bar compact) instead of `HandicapTagButton`. The
  tag is **always** there online (fair = the scale alone on a phone, "⚖ Fair dice" in the iPad
  panel) because it is how either player turns the dice on; when not fair it carries the favoured
  side's `HandicapSideDot` + the level digit (compact, `ChromeDigits`) or "You · Strong" /
  "<name> · Slight" (panel), plus an `arrow.up.circle` while your change is on its way
  (`isDiceChangePending`). VoiceOver: "Weighted dice: Favours you · Strong". It opens
  `OnlineDiceSheet` (`[.medium, .large]` detents): title "Weighted dice" (`statsTitle`) + "Shared
  with <name>" + Done; one card with the summary line (dot or `equal.circle` + "Fair dice" /
  "Favours you · Strong" / "Favours <name> · Slight", `OnlineDiceCopy.summary`), the slider
  (−4…+4 from **your** side, step 1; the opponent's end leading, yours trailing, so it mirrors with
  the layout in Persian; `ChromeKit.trackColor` tint so there is no fill from one end, a 2 × 16 pt
  `inkSecondary` tick behind the middle; labels "<name> · Fair · You"), the caption "Good rolls for
  one side are bad rolls for the other. Either of you can change it; it counts for both players
  from the next roll." and a status line: "Sent to <name>. It counts from their next roll once it
  arrives, and from your next roll at the latest." (pending) / "Last changed by you." / "Last
  changed by <name>." / "Weighted dice need the computer’s model for this variant." (no net; the
  card is disabled, also once the match is over). The slider edits a local `draft` and commits on
  drag end (one change = one message to the opponent, not one per step); a value change without a
  drag (VoiceOver adjust) commits at once; a change from the other device moves the draft unless
  you are dragging. `ControlsView` shows no reroll/hint row for an online session (it has neither;
  `session.recordsDiceWeighting`). Strings: `ios/scripts/add_online_dice_strings.py` (de/nl/el/fa;
  the two Game Center exchange push keys were removed with GameKit, #288). Checked (DEBUG `-debugOnlineDice`, see
  `DebugOnlineDice.swift`) on an iPhone 17 Pro light + dark and an iPad Pro 13" light.
- **Online: the "Fair game" note (#282, `FairDiceSuggestionButton` in `HandicapOnlineViews.swift`).**
  Before the match's first roll, a quiet `ChromeButton(role: .quiet)` with `equal.circle` +
  "Fair game: Level 3 for <name>" / "Fair game: Level 3 for you" (`OnlineDiceCopy.fairGame`, the
  level digit via `ChromeDigits`; VoiceOver hint "Sets the shared dice to this level."). One tap =
  `controller.setDiceHandicap(levelTowardsMe:)`; either player can still change the slider. The
  view only asks the engine: `controller.fairDiceSuggestion(myRating:opponentRating:levelLogOdds:)`
  with both ratings from `OnlineRatingInfo` (`mine` / `opponent`, the snapshot participants'
  ratings when they took their seats) and `EloHandicap.sliderLogOdds` of
  `HandicapTableResource.table` for `controller.matchVariantID`; `nil` = nothing rendered (after
  the first roll, the dice not changeable, either rating provisional or missing, best level 0, or
  the slider already there). It observes the session too, so it goes when the first roll starts.
  Places (`GameView.fairDiceNote`, nothing offline, so offline stays pixel-identical): the iPad
  panel under the tag (a leading `VStack`), the iPad portrait bar right after the tag, the
  phone's portrait status stack (top; no room in the icon bar) and the phone landscape rail under
  the nav bar; also in `OnlineDiceSheet` under the slider (the tag passes `rating` through).
  **Not checked on a simulator yet** (the user's call): wrap / fit on a 13 mini and in Persian.

## Localization (`Localizable.xcstrings`)

One string catalog (source language English) with German (de), Dutch (nl), Greek (el,
#225) and Persian (fa, #185 — right-to-left, see the next section). XcodeGen picks the languages up from the catalog into `knownRegions`; no `project.yml`
entry is needed. Eight keys are deliberately untranslated in every language ("%@", "—",
"Tavtav", "DEBUG", "W", …).

**Greek.** Generated by `ios/scripts/add_greek_strings.py` (translations as a dict; it checks
every German-translated key has a Greek value with the same format specifiers, keeps
Xcode's formatting so the diff only adds lines, and can be re-run after a catalog
conflict). Machine-quality first pass — a native speaker must review before release.
Conventions: informal εσύ register; Greek's question mark is ";", so never use ";" as a
semicolon; player colours are neuter plural ("Λευκά"/"Κόκκινα"), so templates that take a
side or player name use a "Label: %@" shape ("Νίκη: %@", "Σειρά: %@") instead of a verb
that would need agreement. Glossary:

| English | Greek |
|---|---|
| Plakoto / Portes / Fevga | Πλακωτό / Πόρτες / Φεύγα |
| Full Tavli | Πλήρες Τάβλι |
| House rules (#258 switch + wolf tag) | Κανόνες σπιτιού (in a sentence: κανόνες σπιτιού) |
| checker | πούλι |
| point (on the board) / home board | θέση / σπίτι |
| start point | αφετηρία |
| pin / pinned | πλακώνω / πλακωμένο (πλάκωμα) |
| mother checker | μάνα |
| bear off / bearing off | μαζεύω / μάζεμα |
| hit / bar | χτυπάω / έξω |
| double game / single game | διπλό / μονό |
| dice / a roll / reroll | ζάρια / ζαριά / νέα ζαριά (ξαναρίχνω) |
| opening roll | ζαριά έναρξης |
| move / game / match | κίνηση / παιχνίδι / παρτίδα |
| Computer (the AI opponent) | Υπολογιστής |
| White / Red | Λευκά / Κόκκινα |
| blunder / drill / review | γκάφα / εξάσκηση / ανάλυση |
| inaccuracy / mistake / accuracy (review levels, #233) | ανακρίβεια / λάθος / ακρίβεια |
| turn (a full turn, review) | γύρος |
| win chance / expected points (#256, was "equity") | πιθανότητα νίκης / αναμενόμενοι πόντοι |
| Best of 3 | 2 στα 3 |
| handicap / hint / weighted dice / head start / safe point | χάντικαπ / βοήθεια / ευνοϊκά ζάρια / προβάδισμα / ασφαλής θέση |
| Off / On | Όχι / Ναι |

**#285 strings** (the Server v1 account sheet + Settings row + error copy) come from
`ios/scripts/add_account_strings.py` (de/nl/el/fa; Greek and Persian await review). The DEBUG
Developer card is verbatim English. The system "Sign in with Apple" button localizes itself.

**#287 strings** (server lobby, new online game, invite + join sheets, invite/push error copy)
come from `ios/scripts/add_lobby_strings.py`, which also removes the #286 developer lobby's
challenge-by-id strings. It adds the **push texts** `PUSH_YOUR_TURN`, `PUSH_INVITE_RECEIVED`,
`PUSH_INVITE_ACCEPTED`, `PUSH_MATCH_WON` / `_LOST` / `_ENDED`, `PUSH_OPPONENT_LEFT`: the
server's APNs `loc-key`s, rendered by iOS with the other player's name as `%@` — so they carry
an **English value** too and `extractionState: manual` (never extracted from code; keep them
when cleaning stale keys). Greek push/lobby lines avoid gendered articles before a name
("Πρόσκληση από %@…", "%@: μπήκε στην παρτίδα σου."). The share message has two arguments
(`%1$@` game, `%2$@` code) in translations.

## ServerLobbyView.swift (#286; the real lobby #287)

Online play through our server — the only online mode since #288 (Game Center removed): Play
Online, an invite link or a tapped push all lead here. Presentation only over the
coordinator and the engine's `ServerLobby`.

- **`ServerOnlineRootView`** → `ServerOnlineContent`: the controller's `session` → the shared
  `OnlineGameView`, else `ServerLobbyPage`. `OnlineGameView` attaches each game's session to
  `AnalysisService.app` (`.task(id:)` on the session, #315) and passes the match's finished
  games (`finishedGameRecords`) to the chrome for the post-game review.
- **`ServerLobbyPage`**: page colour; header (Back · account button → `AccountView` sheet) and
  the "Play Online" wordmark inside the list; signed out → `LobbySignIn`: the sign-in card itself
  (`OnlineSignInCard` = Sign in with Apple / Google, #288), with "Sign in to your online account
  to join your friend’s game." above it while a link waits; a spinner between sign-in and the
  lobby being built; no server configured → "The online server isn't available yet." One `.sheet(item:)` for `ServerLobbySheet` (`account`, `newMatch`, `join(code:)`,
  `invite(InviteShare)`); a pending link code (`coordinator.pendingJoinCode`) opens the join
  sheet once signed in.
- **`ServerLobbyList`**: a plain `List` (for swipe actions) styled as the Caramel column
  (`ServerLobbyMetrics.column` 460 pt, centred on iPad; rows transparent, no separators):
  New game (primary) + Join with a code (secondary), error / controller status lines, then
  `lobby.sections` — **Your turn** (incl. challenges to you and your own open-seat matches you
  may start), **Their turn** (incl. waiting for a friend / random opponent once you moved),
  **Finished** — each a `ServerMatchRow`; empty → "No games yet. Invite a friend or play a random
  opponent." (spinner until the first load). Row actions from `row.lobbyActions`, as
  **trailing swipe** and **context menu**: Share invite (opens the invite sheet again / a
  `ShareLink` in the menu), Cancel invite / Stop looking (destructive), Decline (a challenge),
  Remove (finished; full swipe). Pull to refresh; while on screen the list reloads every 20 s
  (a friend joining, turns elsewhere).
- **`ServerMatchRow`**: card (`cardColor`, `cardShadow`, `cardEdge`, radius 16, ≥ 64 pt):
  `OpponentBadge` (initial in a caramel disc, person-plus while the seat is open, muted when
  finished) · name (or "Waiting for a friend" / "Random opponent") over "Plakoto · Best of 3 ·
  Code K7Q4MZ" (+ head-only wolf tag for house Plakoto) · status (`ServerLobbyCopy.status`:
  Your turn / Invites you in `doneTint`; Their turn, Waiting for opponent, Invite sent, Looking
  for an opponent…, You won / You lost / Draw / You left / Finished in `inkSecondary`) · chevron.
  Tap → `lobby.open(matchID:)`.
- **`NewOnlineMatchSheet`** ("New online game"): Variant (`SegmentedChoice` over
  `GameVariantSetting.pickerCases`, wolf tag with House rules on, `rulesReminder`), Length
  (`SegmentedChoice` Single game · Best of 3; `settings.onlineMatchLength`), Opponent: two
  `OpponentChoice` tiles — **Invite a friend** (primary; "Send a link or a code. You can make
  your first move while you wait.") → `lobby.createInvite` → the invite sheet; **Random
  opponent** ("Play someone who is looking for the same game.") → `lobby.autoMatch` → the game
  opens (joined, or waiting with the first move yours). Spinner + error line.
- **`InviteSheet`**: explanation, the code big and spaced ("K7Q 4MZ", monospaced, selectable;
  VoiceOver spells it), the link (LTR, middle-truncated), **Share invite link** (`ShareLink`,
  subject "Play tavli with me", message `ServerLobbyCopy.shareMessage` with the code), Copy code
  (→ "Copied") · Start playing (opens the match) side by side or stacked, "Open until <date> · one
  friend can join."
- **`JoinCodeSheet`**: field (monospaced, upper-case keyboard, LTR) for a code or a pasted
  link (`InviteCode.normalize`), Find game → `lobby.preview` → card "<name> invites you to
  play." + variant · length (+ wolf tag) with **Join game** (→ `lobby.join`, sheet closes, the
  game opens) and Decline; a closed invite says so. Opened by a link with the code filled in
  and looked up at once.
- Sheets use `ChromeKit.cardColor`, `FitOrScroll`, `SheetSection` / `SegmentedChoice` (shared
  with `NewGameSheet`, now internal), a local `SheetHeader` (title + 44 pt close).
- DEBUG `DebugServerLobby.swift`: `-debugServerLobby` (dev sign-in with
  `-debugAccountDevSubject` / `-debugAccountName`, then the lobby), `-debugServerLobbySheet
  newMatch|join|invite` (`invite` makes a real invite; `-debugInviteVariant`),
  `-debugJoinURL <link>` (as an opened universal link). Screenshots: light/dark × iPhone/iPad.

## Right-to-left / Persian (#185 — `RTLSupport.swift`, `BoardGeometry/BidiText.swift`)

Persian (`fa`) is the first right-to-left language. SwiftUI mirrors the whole layout under an RTL
locale (HStacks reverse, leading/trailing swap, sheets, menus, toggles and sliders flip). The rules:

**What never mirrors (pinned LTR with `.boardLayoutDirection()` = `.environment(\.layoutDirection,
.leftToRight)`).** It is a physical board: `BoardGeometry` point numbering, hit-testing, drag gestures,
the AI flight and hit animations all assume LTR coordinates, and without the pin `DieFace`'s
absolutely positioned pips (`.position`) land mirrored/off the die. Pinned at:
`PlayableBoardView.body` (covers board, cues, highlights, checkers, dice, drag/flight overlays and the
gesture), `GameReviewView.boardArea`, `DrillView.board` (its `MoveHighlightView` overlays sit outside
`PlayableBoardView`), `OpeningRollView.boardArea`, `DieFace` (so notation dice / opening dice are
right outside a board too) and `WinProbabilityChart` (time runs left→right, scrub x matches). Verified
in the simulator: tap-select, tap-destination and drag land on the right points under `fa`.

**What mirrors (on purpose).** All chrome: icon bars, the back button (now top-right), the start
screen, cards, Settings rows (switches flip), the new-game sheet (segments, level chips 1…4 run right→left),
the history sheet's two columns (You on the right), the game-over card, the handicap builder (sliders
grow leftwards), the online lobby, and the landscape/iPad side panel (board on the right, rail on the
left). The in-game win-probability bar fills from the right. The review's Prev/Next row mirrors (Next on
the left) and its paging swipe follows it: under RTL a swipe to the **right** pages forward.

**SF Symbols.** `chevron.left/right` and `arrow.left/right` do **not** flip by themselves; use
`DirectionalSymbol(name)` (= `Image(systemName:)` + `.flipsForRightToLeftLayoutDirection` when
`BidiText.isDirectionalSymbol(name)`) for every back/forward/next glyph, including the `GameOverCard`
action icons. Symbols with a built-in RTL variant (`arrow.uturn.backward`, undo) already flip — don't
flip them again; physical glyphs (dice, board, `arrow.clockwise`, `house`, `xmark`) stay.

**Bidi of mixed text.** Move notation (`13/7^ 8/4`, `bar/22*`) is wrapped in an LTR isolate
(LRI…PDI, `BidiText.isolatedLeftToRight`) inside `MoveNotationText` — only under RTL — otherwise the
bidi algorithm reorders its number groups. Running scores use `ScoreLineText(left:right:)`: LTR renders the
exact old `"1 – 0"`; RTL wraps the same logical string in an RTL isolate so it reads `0 – 1` visually and
each number stays beside its (mirrored) player. Persian strings that need different word order use
positional specifiers (`%1$@`, `%2$lld`). Forward arrows inside Persian copy point left
("بعدی ←", "پورتس ← فوگا ← پلاکوتو").

**Digits.** Prose follows the locale: interpolated `%lld` already formats as Persian digits (۱۲۳) under
`fa_IR`, and literal digits in the Persian strings are Persian too. Values the code pre-formats as
Western-digit strings (win chance `63%`, equity `+0.52`, the stats win-rate, the handicap estimate) go
through `ChromeDigits.localized` (locale zero digit ≠ "0" → map 0–9 and LTR-isolate so a sign stays in
front; byte-identical for en/de/nl). **Board-bound numbers stay Western:** move notation, checker
counts drawn on the board stacks / trays, and the chart. The Persian zero (۰) looks like a dot, so
Persian copy avoids "·" between two numbers (dice are "تاس ۴ و ۵").

**#229 polish.** Every pre-formatted signed/decimal number goes through `ChromeDigits.localized` (digits +
the locale's decimal separator "٫" + one LTR isolate around the whole token, built by the pure
`BidiText.localizedNumber`; en/de/nl byte-identical, so de/nl equity keeps "." as before). The loss lines
use `EvalScale.lossGap` (the "−" is inside the isolate) with keys "%@ win chance" / "%@ points" (+ "vs your
move/try"), no literal minus in the template. Summary lists (new-game subtitle, handicap summary, review)
join with `ChromeDigits.listSeparator` (" · " / Arabic comma). The Continue card's "date · moves" is the
template key "%@ · %@" (fa: "%1$@، %2$@"). The "%@-ply" key is a stale leftover (no user-facing ply text
remains since #233). `ChromeType.localizedWordmark` is 68 pt (not 96) where the display serif lacks the UI
script (Persian), so "بازی آنلاین" no longer spans the screen.

**Fonts.** Chrome uses the system font, which has Arabic-script glyphs, so Persian renders in SF
Arabic. The display face Cormorant Garamond has no Arabic glyphs; `ChromeType.statsTitle` /
`localizedWordmark` detect that (the Greek #225 probe) and switch to the system serif design, which
falls back to the system Arabic face — no tofu, no mixed weights. The "Tavtav" wordmark stays Latin
(`ChromeType.wordmark`, never localized). Inter is not used for chrome.

**#236 strings** (handicap button + card, My Record tag) come from `ios/scripts/add_handicap_card_strings.py`
(de/nl/el/fa in one dict; Greek and Persian await review like the rest).

**Strings.** `ios/scripts/add_persian_strings.py` holds every `fa` translation as a dict and writes them
into `Localizable.xcstrings` (idempotent; re-run after a catalog conflict). Glossary (informal-polite
register, تو):

| English | Persian |
|---|---|
| backgammon | تخته‌نرد |
| checker | مهره |
| point | خانه |
| die / dice | تاس |
| doubles | جفت |
| bear off | بیرون بردن (مهره) |
| pin (Plakoto) / pinned | حبس کردن / حبس شد |
| hit | زدن |
| bar | بار |
| mother checker | مهرهٔ مادر |
| double game (gammon) | مارس |
| home board | منطقهٔ خودی |
| Plakoto / Fevga / Portes | پلاکوتو / فوگا / پورتس |
| Full Tavli | تاولی کامل |
| Computer | کامپیوتر |
| You | تو |
| White / Red | سفید / قرمز |
| win chance / expected points (#256, was "equity") | شانس برد / امتیاز مورد انتظار |
| blunder | اشتباه بزرگ (the review's level badge and counts: اشتباه فاحش, #233) |
| inaccuracy / mistake / accuracy (#233) | بی‌دقتی / اشتباه / دقت |
| turn (a full turn, review) | دور |
| review / drill | بررسی / تمرین |
| resign / forfeit | تسلیم / انصراف |
| handicap / hint / reroll | هندیکپ / راهنمایی / تاس دوباره |
| match / Best of 3 | مسابقه / بهترین از ۳ |

A native speaker must review the Persian strings before release.

## App.swift

`@main`. Minimal — `WindowGroup { RootView().modifier(AppearanceOverride()) }`; `init` sets
`ChromeType.scale` from the screen size (#109, compact type on a phone), runs the settings
migration, and styles dark segmented controls. **Appearance (#191):** the app follows the iOS
appearance by default; Settings → Display → *Appearance* (System / Light / Dark) overrides it.
`AppearanceOverride` reads the `@AppStorage` key and sets every window's
`overrideUserInterfaceStyle` (`.unspecified` for System) on appear and on change — a
window-level override (not `.preferredColorScheme`) so sheets, alerts and system
controllers follow it too and System restores cleanly. (Until #191 the app was light-only:
`.preferredColorScheme(.light)` + `UIUserInterfaceStyle = Light` in `Info.plist`; both are gone.)
**#287:** `@UIApplicationDelegateAdaptor(AppDelegate.self)` (`Online/PushRegistrar.swift`) —
the notification delegate is set in `didFinishLaunching` (a push that launches the app is
routed) and the APNs token callbacks reach `PushRegistrar`. `RootView` handles invite links
(`onOpenURL` + `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` →
`ServerOnlineCoordinator.handle(url:)`) and tapped pushes (`PushRegistrar.tappedMatchID` →
`openFromPush`), both opening the server lobby.
`styleDarkSegmentedControls()` restyles `UISegmentedControl` via
`appearance(for: UITraitCollection(userInterfaceStyle: .dark))` only — espresso track
`#0e0805`, warm selected segment `#4a3320`, tan / cream titles — so the stock grey control
doesn't clash with the dark chrome, and light mode keeps the system look unchanged. (Earlier the T7 sign-off bootstrap
hosted `PlayableBoardView` on a fixed scenario here; T10 moved the entry to `RootView`.)
