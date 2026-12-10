# TOM app icon — "Duet" colon

Date: 2026-12-06
Status: awaiting approval
Size: small change (one file rewritten: `tool/make_icon.swift`)

## Intent

Replace the letter-based icon (white "T" with an amber shelf bar) with the
approved "Duet" design: two glass spheres stacked vertically — a colon — on
the deep-navy tile. The colon plays on 1:1 three ways at once: two equal
people, one meeting; the clock colon nods at time and recording. Top dot
frost white, bottom dot amber (the existing brand accent).

Chosen in a visual brainstorm (companion tab, 2026-12-06) over:

- **A — Tandem** (both dots amber): warmest, but the "two different people"
  reading is weaker.
- **C — Amber glass** (frost dots on an amber plate): loudest, but abandons
  the navy plate the app's UI is built on.

And over the rejected earlier concepts: back-to-back face silhouettes (soften
at 16px) and a letterform-T play (the 1:1 reads too weak).

## Goals

- Reads as 1:1 at every rendered size, down to 16px.
- Liquid-glass look: frosted gradient plate, top sheen, inner edge light,
  soft glow and contact shadow per sphere, top-left specular highlight.
- Brand continuity: navy plate, amber accent, frost white.

## Non-goals

- No true translucency or refraction. A macOS app icon is a full-bleed
  opaque squircle; "liquid glass" is the design language, not a material.
- No image assets. The icon stays 100% drawn in code by
  `tool/make_icon.swift`; the asset catalog keeps referencing the same
  generated PNGs.

## Constraints

- Every effect must be expressible with plain vector drawing in AppKit /
  Core Graphics. All effects in the design are radial or linear gradients
  (soft edges come from gradient alpha falloff), so no Core Image blur is
  needed and the current script structure (NSBitmapImageRep + NSGraphicsContext,
  same CLI, same output sizes) is preserved.
- Plate corner radius stays 22.37% of the side (matches today's 0.2237).

## Design spec

Values are fractions of the canvas side `s` (reference canvas 512 units).

Plate (navy, full-bleed squircle):

- Vertical gradient: `#344155` → `#1B2434` at 55% → `#0C111D`.
- Top sheen: white overlay, 16% opacity at the top edge falling to 0 at 50%
  height.
- Inner edge: 2-unit inset stroke, white at 10% opacity.

Spheres (the colon):

- Diameter 24% of `s`; centers at 34% and 66% of the height, horizontally
  centered.
- Light source top-left (gradient focus at 36% x, 30% y).
- Frost sphere (top): radial `#FFFFFF` → `#EAF0F8` (40%) → `#C4CEDD` (75%)
  → `#8C99AE`.
- Amber sphere (bottom): radial `#FFE9C8` → `#FFC468` (35%) → `#EE9430`
  (70%) → `#A65C10`.
- Glow per sphere: radial halo, amber `#FFB54D` / frost `#DCE9FF`, falling
  to 0 at 1.47× the sphere radius. Three stops, matching the approved
  mockup: amber 0.50 → 0.18 at 60% → 0; frost 0.45 → 0.15 at 60% → 0.
  (A two-stop linear falloff renders the halo too hot; ruled at
  implementation, 2026-12-06.)
- Contact shadow per sphere: squashed ellipse (46 units wide × 8 units tall
  at 512) centered 8 units below the sphere's bottom, black at 40% opacity,
  soft via gradient falloff.
- Rim light per sphere: squashed ellipse (30×10 units at 512) near the
  sphere's bottom, `#FFD9A0` for the amber sphere and white for the frost
  sphere, 0.20/0.25 opacity, soft via gradient falloff.
- Specular per sphere: small white ellipse at the top-left of the sphere
  (center 20 units left, 24 units up from the sphere center at 512), 85–90%
  opacity, soft edge.

## The build

- Rewrite the drawing in `tool/make_icon.swift` to this spec. Keep the
  script's CLI, sizes list, and output paths unchanged; replace the letter
  and shelf drawing with plate + two spheres. Update the script's header
  comment (it currently describes the "T" design).
- Regenerate `app/macos/Runner/Assets.xcassets/AppIcon.appiconset` with the
  script. Verify the 1024px output against this spec and the approved
  mockup. No code, tests, or wire changes anywhere else.

## Menu-bar variant (built 2026-12-10)

The residency work (2026-12-09) left the status item an SF Symbol and named
a duet-mark template as its follow-up. This is that follow-up: the brand up
there, in monochrome.

- `tool/make_menubar_icon.swift` mirrors the icon script's CLI and renders
  the colon flattened to its silhouette — two filled circles, pure alpha, no
  plate, no glass. Geometry holds the app icon's colon proportions:
  center-to-center-to-diameter ≈1.35 against the icon's 1.33, with ~10%
  margins top and bottom, so the mark reads as the same colon at 18pt.
- The PNGs (18px and 36px @2x) land in `MenuBarMark.imageset`; the shell
  paints them through `MenuBarExtra`'s label with the image flagged
  `isTemplate`, so the bar tints it like any system item. The catalog's own
  `template-rendering-intent` is declared per image in Contents.json, but
  actool reads it back "automatic" on this toolchain — the runtime flag in
  `TomStatusMark` is the one place certain, and the pixels keep their one
  home in the tool.
- The status item's accessibility label is "TOM", set on the label view:
  the item's AX identity was the image's resource name before, and a
  monochrome mark should not make a VoiceOver user hear an asset name.
