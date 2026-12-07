# TOM App Icon "Duet" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the drawn "T + amber shelf" app icon with the approved "Duet" design: a frost glass sphere over an amber glass sphere (a colon) on the navy liquid-glass tile.

**Architecture:** One file changes: `tool/make_icon.swift`. Its drawing section is replaced with plate + two spheres, every effect rendered as a plain gradient (no Core Image), matching the current NSBitmapImageRep render path. The generated PNGs in `AppIcon.appiconset` are regenerated and committed. No asset catalog, code, or test changes elsewhere.

**Tech Stack:** Swift, AppKit (NSBitmapImageRep, NSGradient, NSBezierPath, CGContext radial/linear gradients)

**Spec:** `docs/superpowers/specs/2026-12-06-tom-icon-duet-design.md`

## Global Constraints

- All geometry as fractions of the canvas side `s`; reference canvas 512.
- Plate corner radius: `0.2237 * s` (unchanged from today).
- Plate vertical gradient: `#344155` → `#1B2434` at 55% → `#0C111D`.
- Plate top sheen: white, 16% opacity at top edge, 0 at 50% height.
- Plate inner edge: 2-unit inset stroke, white at 10% opacity.
- Spheres: diameter `0.24 * s`; centers at 34% (top, frost) and 66% (bottom, amber) of height, horizontally centered.
- Radial gradient focus at 36% x, 30% y of each sphere (light from top-left).
- Frost stops: `#FFFFFF` → `#EAF0F8` (40%) → `#C4CEDD` (75%) → `#8C99AE`.
- Amber stops: `#FFE9C8` → `#FFC468` (35%) → `#EE9430` (70%) → `#A65C10`.
- Glow per sphere: radial, center ~50% opacity falling to 0 at 1.47× sphere radius (`#FFB54D` amber, `#DCE9FF` frost).
- Contact shadow per sphere: squashed ellipse, 46×8 units at 512 scale, centered 8 units below the sphere bottom, black 40% opacity, soft (gradient falloff, not blur).
- Rim light per sphere: squashed ellipse near the ball's bottom (30×10 units at 512 scale), `#FFD9A0` for the amber ball, white for the frost ball, 0.20/0.25 alpha, radial fade.
- Specular per sphere: small white ellipse, center 20 units left and 24 units up from sphere center (512 scale), 85–90% opacity, soft edge.
- Draw order per sphere: glow, shadow, ball, rim light, specular.
- Script CLI, sizes list `[16, 32, 64, 128, 256, 512, 1024]`, and output paths unchanged.
- No image assets; no Core Image; no new files.

## Review Focus

1. **Vertical gradient flipped.** AppKit draws with a bottom-left origin; an inverted plate gradient reads as a different icon. Pinned by the pixel probe step: top-center pixel must be the light stop, bottom-center the dark stop.
2. **Frost/amber dots swapped.** Swapped spheres keep the silhouette but break the design. Pinned by the pixel probe step: 34% height sample is near-white, 64% height sample is amber.
3. **Glow or shadow painted over the ball.** Wrong z-order muddies the sphere centers. Pinned by the same probe: ball-center samples stay inside the spec stop ranges.
4. **Corner radius drift.** A different `xRadius` changes the whole plate shape. Visual check of the 1024px output against the approved mockup; code must keep `0.2237`.
5. **16px legibility.** If the spheres or their glows merge at 16px the icon fails. Visual check of the generated `app_icon_16.png`.

---

### Task 1: Draw the Duet icon in `make_icon.swift`, regenerate the iconset

**Files:**
- Modify: `tool/make_icon.swift` (replace the letter/shelf drawing, lines ~41-56, and the header comment lines ~41-42 that describes the old design)
- Regenerate (output, committed): `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_{16,32,64,128,256,512,1024}.png`

**Interfaces:**
- Consumes: nothing (standalone script, `swift tool/make_icon.swift <appiconset dir>`).
- Produces: seven PNGs in the given directory, named `app_icon_<side>.png` — same names the asset catalog's `Contents.json` already references.

- [ ] **Step 1: Rewrite the drawing in `tool/make_icon.swift`**

Replace everything between the `NSGraphicsContext.current = …` line and the `NSGraphicsContext.restoreGraphicsState()` line with a drawing that follows the spec exactly, in this order:

1. Plate: rounded rect `xRadius: s * 0.2237` filled with a vertical `NSGradient` (`#344155` → `#1B2434` at 0.55 → `#0C111D`), angle `-90` as today.
2. Sheen: same plate path, `NSGradient` white 0.16 → white 0, drawn over the top half only (clip to a rect from the plate top down to `s/2`).
3. Inner edge: plate path inset by 2 units, stroked white at 0.10 alpha, 2 units wide.
4. For the top sphere (center `(s/2, 0.34*s)` from the bottom — AppKit origin is bottom-left, so 0.34 height from the bottom is the top sphere) and the bottom sphere (center `(s/2, 0.66*s)` from the top, i.e. `0.34*s` from the bottom):
   - Glow: filled circle of radius 1.47× the ball radius (≈ `0.176 * s`), using a `CGContext` radial gradient from the sphere center: `#FFB54D`/`#DCE9FF` at 0.5 alpha → same color at alpha 0 at the gradient's outer radius.
   - Contact shadow: squashed ellipse 0.09*s × 0.016*s, centered 0.016*s below the sphere's bottom edge, filled with a radial gradient black 0.40 → black 0.
   - Ball: circle radius `0.12*s`, radial gradient with focus at 36% x / 30% y of the ball (top-left light), stops per Global Constraints (frost for top, amber for bottom).
   - Rim light: small squashed ellipse near the ball's bottom, white `#FFD9A0`(amber ball)/white (frost ball) at 0.20/0.25 alpha, radial fade.
   - Specular: small ellipse centered 0.039*s left and 0.047*s up from the ball center, white at 0.85/0.90 alpha, radial fade.

Radial gradients with off-center focus: use `CGContext.drawRadialGradient` with `startCenter` at the focus and both circles concentric, or `NSGradient.draw(fromCenter:…)` — implementer's choice; the visual spec is what binds.

Update the script's header comment (lines 1-9 area is fine as-is; the in-function comment "A bold T lifted slightly above centre…" must be rewritten to describe the colon design in the script's comment style).

- [ ] **Step 2: Run the script**

```bash
swift tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset
```

Expected: `wrote app_icon_16.png (16px)` … `wrote app_icon_1024.png (1024px)`, no errors.

- [ ] **Step 3: Verify dimensions**

```bash
for f in app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_*.png; do sips -g pixelWidth -g pixelHeight "$f" | tr '\n' ' '; echo; done
```

Expected: each file's dimensions equal its filename size (16×16, 32×32, …, 1024×1024).

- [ ] **Step 4: Pixel probe (pins Review Focus 1–3)**

```bash
cat > /tmp/tom_icon_probe.swift <<'EOF'
import AppKit
let path = CommandLine.arguments[1]
let img = NSImage(contentsOfFile: path)!
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
func px(_ x: Int, _ y: Int) -> String {
    let c = rep.colorAt(x: x, y: y)!
    return "(\(Int(c.redComponent*255)), \(Int(c.greenComponent*255)), \(Int(c.blueComponent*255)))"
}
// y measured from the top edge
print("plate-top    \(px(512, 4))")     // expect ~ (52, 65, 85)
print("frost-center \(px(512, 348))")   // expect near-white: R,G > 190, B > 200
print("amber-center \(px(512, 676))")   // expect amber: R > 200, 120 < G < 210, B < 130
print("plate-bottom \(px(512, 1020))")  // expect ~ (12, 17, 29)
EOF
swift /tmp/tom_icon_probe.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png
```

Expected: all four lines inside the ranges above. Any miss means a flipped gradient, swapped sphere, or wrong z-order — fix the drawing and re-run steps 2–4.

- [ ] **Step 5: Visual check**

Open `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png` and `app_icon_16.png`. Compare against the approved mockup (frost sphere top, amber sphere bottom, navy plate). Confirm: spheres do not merge at 16px; plate corners match the old icon's corner radius.

- [ ] **Step 6: Commit**

```bash
git add tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset/
git commit -m "Redraw app icon: Duet colon (frost over amber glass spheres) on navy plate"
```
