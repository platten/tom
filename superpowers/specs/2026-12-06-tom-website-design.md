# TOM website — design

Short design (small change). Date: 2026-12-06. Status: approved, implemented.

Revision 2026-12-06: at the user's call the site folder moved `site/` → `docs/`
(the GitHub Pages folder dropdown), and the plans/specs moved `docs/superpowers/`
→ `superpowers/` at the repo root, so nothing but the page is published. All
`site/` references below mean `docs/`, and `docs/superpowers/` references mean
`superpowers/`.

Revision 2026-12-09: the page was redesigned at the user's call. Real app
screenshots — a light and a dark capture of the Due view — now lead the page
in a framed window whose image swaps with the theme toggle, and the layout is
fluid from 375px to 1920px in stepped bands instead of one fixed column. The
icon-only imagery non-goal below is superseded by this revision.

Revision 2026-12-10: the feature grid grew with the product — "Take your
notes with you" now also carries the recap email, and a new wide card, "It
lives in your menu bar", carries the menu-bar residency; the quick-record
card names the markdown notes. The section order, the plain-language copy,
and the no-versioned-copy rule are unchanged.

## Intent

General (non-developer) users land on `https://platten.github.io/tom/`, learn what TOM is in a minute, and install it if they want: Homebrew (primary, lowest friction) or direct DMG download.

## Goals

- One page, static, no build step, no backend.
- Light and dark mode: follows the system setting, manual toggle available.
- Install section at the bottom: Homebrew instructions with a copy button, and a Download button that always points at the newest release's DMG.
- Plain-language copy; no developer jargon.

## Non-goals

- Multi-page docs, blog, i18n, analytics, JS framework, bundler, form of any kind.
- Generated mockup imagery — every image is real: the app icon, and the light and dark app screenshots the 2026-12-09 revision put at the top.
- Versioned copy: the page must not need edits when a new release ships.

## Constraints

- GitHub Pages serves the `docs/` folder of `main` (branch `main` / directory `docs`): `superpowers/` moved to the repo root, so `docs/` holds nothing but the page and its assets.
- Release DMGs are named `tom-<version>.dmg` (version from `Info.plist`), so no stable `latest/download/<name>` URL exists. The download button resolves the asset's `browser_download_url` client-side from `https://api.github.com/repos/platten/tom/releases/latest`.
- Homebrew install (from README, already live): `brew trust platten/cask` once, then `brew install --cask platten/cask/tom`.
- System requirement to state: macOS 26.
- Real icon assets exist in `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/` (16–1024px PNGs). Copy the needed sizes into `site/` (favicon 16/32, a 512 for the hero).

## Approaches

- **A — hand-written single page (chosen):** `site/index.html` + one CSS file + one small JS file. No dependencies, no lockfile, every edit is a normal PR. Styling is hand-rolled but the page is one screenful of content.
- **B — static-site generator (Astro):** components and DX comfort; rejected because node, build, and lockfile cost more than the page they serve will ever justify.
- **C — `gh-pages` branch:** rejected; site edits would require branch-switching. `site/` on `main` keeps the site in every PR's reach.

## Decisions fixed by the conversation

- Audience: general users; the page teaches, then offers install at the bottom.
- Section order: hero (icon, name, one-line pitch) → what it does (3–4 plain cards) → local-first (data stays on your Mac) → "Get TOM" (Homebrew commands with copy button, Download button, macOS 26 requirement) → footer (GitHub link).
- Light/dark: `prefers-color-scheme` with a manual toggle.

## Left to the builder

- Exact copy of the hero line and the four feature cards, in plain words (people you meet regularly, recording a 1:1 with its action items, the due queue, calendar feeds + search).
- Visual polish: spacing, type scale, toggle placement.
- JS fallback if the GitHub API is unreachable: link the button to `https://github.com/platten/tom/releases/latest` directly.
- GitHub Pages setup (repository settings: source `main` / `site`) — done in the GitHub UI, documented in the PR.
