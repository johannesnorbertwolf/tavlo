# BoardGeometry

Pure index↔screen math for the square **Caramel** Tavli board, plus hit-testing.
No drawing, gestures, or SwiftUI — only `CoreGraphics` (`CGRect`/`CGPoint`/
`CGSize`/`CGFloat`). Lives in its own SwiftPM target so the parity-verified
`TavliEngine` target stays untouched; it has no dependency on the engine (a slot
is just an `Int` index).

This is a faithful port of the design reference
`docs/design/tavli/project/Tavli Board.html` — the `pointGeom(n)` function and
the module constants near the top of its `<script>`. That reference renders in a
fixed **900×900** viewBox; `BoardGeometry(rect:)` generalizes it to any rect.

## Coordinate model

The reference's 900×900 viewBox is the **design space**. `init(rect:)`:

1. Fits a centered square of side `min(rect.width, rect.height)` inside the
   input rect (`boardRect`); the leftover margin is split evenly so a
   non-square rect centers the board on its long axis.
2. Sets `scale = boardRect.width / 900`.
3. Computes every quantity in design space, then maps to screen via
   `screen = boardRect.origin + designPoint * scale`.

Consequence: at `rect = (0, 0, 900, 900)` every output equals the reference math
exactly (scale 1, origin 0) — which is what the tests pin.

## Design constants (900-unit space)

```
designSide = 900
frame      = 40
bar        = 90
inner      = 820            // designSide - 2*frame
halfW      = 365            // (inner - bar)/2
pointW     = 60.833…        // halfW/6
pointH     = 328            // inner * 0.40
checkerR   = pointW * 0.42
barCenterX = 450            // frame + halfW + bar/2
leftDiamondCX  = 222.5      // frame + halfW/2
rightDiamondCX = 677.5      // frame + halfW + bar + halfW/2
diamond size   = 78 × 138, centered at y = 450
diceFace       = 56         // die edge length (design)
diceGap        = 12         // gap between adjacent dice in the row
```

Exposed (scaled) on the struct: `boardRect`, `scale`, `frameInset`,
`pointWidth`, `pointHeight`, `checkerRadius`, `barTop`/`barBottom` (bar line
endpoints), `leftDiamondCenter`/`rightDiamondCenter`, `diamondSize`,
`boardCenter` (the bar/board midpoint, `(450, 450)` in design space), and
`diceSize` (the scaled die edge).

## Point layout — `point(_ index: Int) -> PointGeometry`

Slots are 0…25. 1–24 are playable triangles; 0 and 25 are bear-off trays.

`rawPoint(n)` (design space) reproduces `pointGeom`, returning `(cx, baseY, top)`:

| Points | Quadrant | `i`      | `cx`                                  | `baseY`        | `top` |
|--------|----------|----------|---------------------------------------|----------------|-------|
| 1–6    | BR       | `n-1`    | `frame + inner - pointW*(i+0.5)`      | `designSide-frame` | false |
| 7–12   | BL       | `n-7`    | `frame + halfW - pointW*(i+0.5)`      | `designSide-frame` | false |
| 13–18  | TL       | `n-13`   | `frame + pointW*(i+0.5)`              | `frame`        | true  |
| 19–24  | TR       | `n-19`   | `frame + halfW + bar + pointW*(i+0.5)`| `frame`        | true  |

- **Quadrant mapping** is exactly what issue #5 calls out: 1–6 bottom-right,
  7–12 bottom-left, 13–18 top-left, 19–24 top-right.
- **Row:** points 1–12 sit on the bottom frame (`isTop == false`, triangles
  point up); 13–24 on the top frame (`isTop == true`, triangles point down).
- **Within a row:** BR and BL run right→left as the index increases (point 1 is
  the rightmost point on the board); TL and TR run left→right.

`PointGeometry` fields:
- `center` — baseline midpoint `(cx, baseY)`.
- `tip` — apex at `baseY ± pointH` (`+` for top points, `−` for bottom).
- `baselineLeft`/`baselineRight` — baseline endpoints at `cx ± (pointW/2 - 1.5)`
  (the `-1.5` is the reference's stroke inset).
- `hitRect` — the tappable **lane**: `pointW` wide, `pointH` deep, anchored at
  the baseline and extending toward the tip.
- `quadrant` — `nil` for bear-off slots.

## Bear-off trays (slots 0 and 25)

The Caramel reference never draws bear-off, so this is a project convention,
placed by bearing direction (refined now that #31 renders borne-off checkers):

- The right frame strip, `x ∈ [frame+inner, designSide]` (i.e. `[860, 900]`),
  width = `frame`.
- **Slot 25** (White; home 19–24/TR) occupies the **top half**, `y ∈ [40, 450]`.
- **Slot 0** (Black; home 1–6/BR) occupies the **bottom half**, `y ∈ [450, 860]`.
- `center` is the tray's midpoint, `tip == center`, `quadrant == nil`,
  `isTop == (index == 25)`.
- **Split trays (#270, Fevga).** Both colours run counter-clockwise, so the homes are
  diagonal (White TR, Black BL = points 7–12). `BoardGeometry(rect:flipped:splitTrays:)`
  with `splitTrays == true` (callers: `BoardLayout.splitTrays(variant:)`, i.e. Fevga only)
  puts **slot 0 (Black) on the left strip** `x ∈ [0, 40]` bottom half, slot 25 stays
  top-right; `flipped` rotates the pair 180° (White bottom-left, Black top-right).
  Checker centres, `hitRect`, gold target box all follow the tray. Plakoto/Portes: unchanged.

## Bar slots (26 and 27, #143)

Checkers on the centre bar (Portes' hit checkers). `lowerBarSlot = 26` stacks up from the
bottom frame, `upperBarSlot = 27` down from the top frame, both centred on the bar
(`x = 450`); they use the playable-point stacking formula, so five checkers stay clear of the
dice row at the board centre. `hitRect` is the bar's width (90) × `pointH`. `flipIndex` swaps
26 ↔ 27; `quadrant == nil`. The engine-side `BoardLayout` assigns White's bar to 26, Black's to 27.

## Checker stacking — `checkerCenter(point:slot:)`

Mirrors `Stack()` in the reference. `slot 0` is the base checker (closest to the
baseline); each subsequent checker steps inward by `2*checkerR + 0.5`:

```
cy = top ? baseY + r + 1 + slot*(2r+0.5)
         : baseY - r - 1 - slot*(2r+0.5)
```

Bear-off trays stack down from the top (slot 25) / up from the bottom (slot 0).
A full-size checker is wider than the 40u strip, so the stack center is pulled
in from the strip center (`880`) only as far as needed to keep the disc within
the board square: `stripX = min(880, designSide - r - 1)` (≈ 873.5). The checker
floats over the strip and the play-surface edge rather than being clipped at the
board edge.

## Dice layout — `diceCenters(count:)`

The dice live on the **center bar** (#46 — the traditional placement, freeing
the side rails), laid out **horizontally in a single row centered on
`boardCenter`**, adjacent centers `step = (diceFace + diceGap)·scale` apart:

- **2 dice** (a normal roll): two side-by-side, `±0.5·step` about center →
  design `(416, 450)` / `(484, 450)`.
- **4 dice** (a Pasch): all four in one row, `±0.5·step` and `±1.5·step` about
  center → design `(348, 450)` / `(416, 450)` / `(484, 450)` / `(552, 450)`.

Offsets are symmetric about center (`(i − (n−1)/2)·step` for `n` dice), so the
row stays centered. Same `y` for every die (the dice sit in the clear vertical
band between the top and bottom triangle tips, so they never overlap checkers).
Callers pass `count` (2 normal, 4 pasch) and lay a `diceSize`-wide die at each
returned center; the math is pure geometry, the engine decides the count.

## Hit-testing — `hitTest(_ location:candidates:)`

Iterates `candidates` (slot indices the caller deems selectable) and returns the
first whose `hitRect` contains `location`, else `nil`. Taps in the bar gap, on
diamonds, or on non-candidate slots fall through to `nil`. Candidate order is
respected, so callers control precedence when regions could overlap.

**Move targets — `targetHitTest(_:targets:)` + `bearOffZone(_:)` (forgiving bear-off).**
The tray is only the 40-unit frame strip (~17 pt on an iPhone 13 mini), too thin to hit
reliably. For a *target* (a tap with a checker picked, or a drop) `targetHitTest` first runs
the exact `hitTest` over the targets (sorted, so the result is deterministic), and only on a
miss gives each tray target (0 / 25) its `bearOffZone`: the tray's half of its strip widened
to everything outward of the playing surface on that side — the strip, the frame corner
above / below it, and past the board's edge (±1,000,000 screen units, i.e. unbounded: a drag
started on the board keeps reporting locations beyond it). Inward it stops at the playing
surface's edge (design x 860 right / 40 left), vertically at the centre line (y 450) where the
strip's other half begins. No point or bar lane reaches into a zone (pinned for all four
flipped × splitTrays combinations), so a tap or drop on a point is never read as a bear-off; a
non-target tray gets no zone. Follows `flipped` / `splitTrays` like the tray itself. The board
looks the same; only hit testing changed.

**Bear-off pad — `bearOffPadRect(_:)`.** Where the app's big gold "Bear off" pad sits for tray
0 / 25: design rect 138 × 156 centred vertically (y 372…528, inside the 368…532 band between
the top and bottom point tips, so it straddles the centre line and touches both strip halves),
on the tray's side between the diamond and the strip — x 720…858 (right) / 42…180 (left).
Follows `flipped` / `splitTrays` (`trayOnLeft`). No point or bar lane, no drawn checker (≤ 5 a
point), no diamond and no die (four in a row reach x 320…580) overlaps it; ≈ 57.5 × 65 pt on a
375 pt board. `targetHitTest(_:targets:bearOffPad:)` with `bearOffPad: true` (the app passes it
while the pad shows) also maps a hit in a tray target's pad rect to that tray (checked after the
exact lane hit, like the zones).

## Screen layout — `ChromeLayout` (#109, `ChromeLayout.swift`)

Where the board and the chrome go on a whole screen (iPhone vs iPad), as pure math so the
views never branch on device type. `ChromeLayout(container:safeArea:)` takes the window size +
`SafeAreaInsets` and returns `mode`, `safeRect`, square `boardRect`, chrome `panelRect`,
`boardPadding`, `fontScale` (all in container coordinates):

- **Compact** iff the container's shorter side `< compactThreshold` (500): every iPhone in
  both orientations, never a full-screen iPad. Padding 0.
  - `compactPortrait` (safe width < safe height): side = `min(safeW, safeH − 180)`, centred
    horizontally, bottom on the safe bottom; panel = the band above.
  - `compactLandscape`: side = `min(safeH, safeW − 8 gap − 8 inset − 220 min rail)`, on the
    leading safe edge, centred vertically; panel = the rail to its right (to `safe.maxX − 8`).
- **Regular** reproduces the pre-#109 iPad layout: landscape side =
  `min(safeW − 280 − 12 − 16, safeH − 16)` at `(safe.minX + 8, vertically centred)`, panel 280
  wide inset 12; portrait side = `safeW − 16` at `(safe.minX + 8, safe.maxY − 12 − side)`.
- `fontScale(forScreen:)` — 1 regular, `compactFontScale` (0.86) compact; per screen, so
  it doesn't change with rotation.

## Right-to-left text — `BidiText` (#185, `BidiText.swift`)

Pure string helpers for the Persian (RTL) chrome; the views apply them only under a right-to-left
layout. `isolatedLeftToRight` wraps move notation in LRI…PDI so `13/7^ 8/4` keeps its order;
`score(_:_:rightToLeft:)` returns `"1 – 0"` unchanged for LTR and in an RTL isolate for RTL (each number
stays beside its mirrored player); `isDirectionalSymbol` names the SF Symbols that must mirror
(`chevron.left/right`, `arrow.left/right`); `replacingASCIIDigits(in:zero:)` maps Western digits to a
locale's native run (Persian ۰…۹), identity for `"0"`.

## Tests

`Tests/BoardGeometryTests/BoardGeometryTests.swift` (run via `swift test`,
headless on macOS — no simulator). Covers quadrant mapping, row mapping, exact
baseline centers + within-row ordering, tip direction & baseline width, bear-off
slot placement, bear-off checker stacking, dice layout (`boardCenter`,
`diceSize`, the horizontal two-dice row + the four-in-a-row pasch, and that both
scale with the board), scaling/centered-square fit, hit-testing (playable
point, bar-gap miss, bear-off; forgiving bear-off zones: outward/corner hits, never a
point lane, flipped/split, offset board; the bear-off pad: clear of lanes, checkers, diamonds and dice in every flip × split, beside its tray, ≥ 44 pt on a 375 pt board, counted only when shown), and the bar slots (stacking, dice clearance, hit, flip).
`BidiTextTests.swift` pins the isolates, the score line in both directions, the directional-symbol list
and the digit mapping. `ChromeLayoutTests.swift` pins the board rect / mode for 375×812, 812×375, 390×844,
844×390, 430×932 (board maximal, inside the safe area, clear of the chrome) and that
iPad sizes reproduce the pre-#109 values.
