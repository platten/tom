# TOM website Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A single static GitHub Pages site (`site/`) where a general user learns what TOM is and installs it via Homebrew or a DMG download.

**Architecture:** One hand-written page: `site/index.html` + `site/style.css` + `site/main.js`, no build step, no dependencies. Theme is CSS custom properties driven by `prefers-color-scheme` with an explicit user override in `localStorage`. The download button is a static link to the releases page that `main.js` upgrades to the newest release's exact DMG URL via the GitHub API.

**Tech Stack:** HTML5, CSS custom properties, vanilla JS (ES2020, one `<script defer>`), `node --test` (Node is a dev tool on this machine only — the site ships no JS of its own beyond `main.js`).

**Spec:** `docs/superpowers/specs/2026-12-06-tom-website-design.md`

## Global Constraints

- No dependencies, no bundler, no lockfile, no build step. The site is three text files plus three icon PNGs.
- The only image on the page is the real app icon, copied from `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/` (16px, 32px, 512px).
- Copy is plain language for general users. No developer jargon (no "local-first DB", no "FTS", no "ICS").
- The page must not need edits when a new release ships: no version strings anywhere in `site/`.
- System requirement stated on the page: **macOS 26**.
- Homebrew commands, verbatim: `brew trust platten/cask` (once) and `brew install --cask platten/cask/tom`.
- Site folder is `site/` (NOT `docs/` — `docs/superpowers/` holds private plans/specs and must never be published).
- GitHub Pages source (set in GitHub UI, documented in the PR): branch `main`, directory `site`.

## Review Focus

1. **GitHub API unreachable or rate-limited** → the Download button still works: it keeps its static fallback href (`https://github.com/platten/tom/releases/latest`). Pinned in Task 4 (test: `pickDownloadUrl(null)` returns `null`; step: static href in the HTML).
2. **Latest release has no `.dmg` asset** → same fallback, no empty or `null` href. Pinned in Task 4 (test: fixture with no dmg asset → `null`).
3. **User picks a theme, then flips the OS theme** → the user's pick wins; the media query must not fight `data-theme`. Pinned in Task 3 (test: `resolveTheme('light', true)` → `'light'`; CSS: `data-theme` rules have equal-or-higher specificity than the media query).
4. **`localStorage` throws** (private browsing) → no visible error, page follows the system theme. Pinned in Task 3 (test: `readStored` with a throwing getter → `null`).
5. **JS disabled** → page is fully readable; Download button is the static releases link; no unstyled broken layout. Pinned in Task 4 (step: button authored as a plain `<a>` with the static href) and Task 2 (step: page renders with correct text and no layout break with the JS file deleted).

---

### Task 1: Skeleton, icons, theme baseline

**Files:**
- Create: `site/index.html`
- Create: `site/style.css`
- Create: `site/main.js` (empty placeholder, so `<script>` tag works)
- Copy: `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_16.png` → `site/icon-16.png`; `app_icon_32.png` → `site/icon-32.png`; `app_icon_512.png` → `site/icon-512.png`

**Interfaces:**
- Consumes: nothing
- Produces: HTML ids later tasks fill — `#hero`, `#features`, `#local-first`, `#get-tom`, `#footer`, `#theme-toggle`. CSS custom properties on `:root` / `:root[data-theme=…]`: `--bg`, `--fg`, `--card-bg`, `--accent`, `--border`.

- [ ] **Step 1: Copy the three icon PNGs into `site/`**

```bash
cp app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_16.png site/icon-16.png
cp app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_32.png site/icon-32.png
cp app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png site/icon-512.png
```

- [ ] **Step 2: Write `site/index.html`**

Skeleton only, sections empty or placeholder text:

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light dark">
  <title>TOM — your 1:1s, remembered</title>
  <link rel="icon" href="icon-32.png" sizes="32x32">
  <link rel="apple-touch-icon" href="icon-16.png">
  <link rel="stylesheet" href="style.css">
  <script src="main.js" defer></script>
</head>
<body>
  <header id="hero">…</header>
  <main>
    <section id="features">…</section>
    <section id="local-first">…</section>
    <section id="get-tom">…</section>
  </main>
  <footer id="footer">…</footer>
  <button id="theme-toggle" aria-label="Switch between light and dark mode">☀︎/☾</button>
</body>
</html>
```

`#theme-toggle` is fixed top-right. Hero contains the 512px icon, an `<h1>` with the name, and an `<h2>` tagline slot.

- [ ] **Step 3: Write `site/style.css`**

Layout: centered column, `max-width: 44rem`, generous spacing. Theme via custom properties — system preference is the default (no JS needed):

```css
:root {
  --bg: #ffffff; --fg: #1c1c1e; --card-bg: #f5f5f7;
  --accent: #0a84ff; --border: #e5e5ea;
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme]) {
    --bg: #000000; --fg: #f2f2f7; --card-bg: #1c1c1e;
    --accent: #0a84ff; --border: #2c2c2e;
  }
}
:root[data-theme="dark"] {
  --bg: #000000; --fg: #f2f2f7; --card-bg: #1c1c1e;
  --accent: #0a84ff; --border: #2c2c2e;
}
:root[data-theme="light"] {
  --bg: #ffffff; --fg: #1c1c1e; --card-bg: #f5f5f7;
  --accent: #0a84ff; --border: #e5e5ea;
}
```

Note the `:not([data-theme])` guard on the media query: once the user picks a theme, the OS setting stops overriding it (Review Focus 3). `body { background: var(--bg); color: var(--fg); }` plus system font stack, cards as `var(--card-bg)` blocks with `var(--border)`.

- [ ] **Step 4: Verify**

Run: `open site/index.html`
Expected: page renders white or black following the system setting; icon visible in hero; toggle button top-right. Flip the OS appearance (System Settings → Appearance) — the page follows with no reload interaction.

- [ ] **Step 5: Commit**

```bash
git add site/
git commit -m "site: page skeleton, real icons, light/dark baseline"
```

### Task 2: Page copy

**Files:**
- Modify: `site/index.html` (fill all sections)

**Interfaces:**
- Consumes: Task 1 ids and CSS variables
- Produces: final copy — later tasks must not reword it

- [ ] **Step 1: Fill every section with this exact copy**

Hero:

```
<h1>TOM</h1>
<h2>Your 1:1s, their action items, and your calendar — in one app, on your Mac.</h2>
<p class="sub">TOM is a meeting companion for the people you see on a schedule.
Everything it stores stays on this computer.</p>
```

`#features` — heading "What it does", four cards (title + one sentence each):

1. **People you see regularly** — Add the people you meet on a cadence — weekly, every other week, monthly — and TOM keeps track of when each of them is next.
2. **Record the meeting** — When you meet, write a few lines about it and the action items that came out of it. Thirty seconds, no forms.
3. **See what's due** — A daily list of who you're due to meet, who you've missed, and the open items you've agreed to.
4. **Your calendar, in the loop** — Connect your calendar feeds and see your 1:1s alongside everything else. Search finds any note, meeting, or item.

`#local-first` — heading "Everything stays on your Mac":

> TOM keeps your data in a file on your computer. There's no account to create, no cloud to sync to, and no one else's copy of your meetings. You can save and restore backups whenever you like.

`#get-tom` — heading "Get TOM". Two install paths, then the requirement line:

- Subheading "With Homebrew" (the easy way), two code lines, each with a copy button (`<button class="copy">` next to a `<code>`):

```
brew trust platten/cask
brew install --cask platten/cask/tom
```

  A one-line note under the first command: `only the first time`.
- Subheading "Or download it directly", one button:

```html
<a id="download-btn" class="btn"
   href="https://github.com/platten/tom/releases/latest">Download TOM for macOS</a>
```

- Requirement line: `Requires macOS 26.`

`#footer`: `TOM — a local-first 1:1 meeting recorder.` + a link `GitHub →` to `https://github.com/platten/tom`.

- [ ] **Step 2: Verify with JS unavailable**

Run: temporarily rename `site/main.js`, then `open site/index.html` (hard reload)
Expected: full text renders, no layout break, Download button is a working link to the releases page (Review Focus 5). Restore the file.

- [ ] **Step 3: Commit**

```bash
git add site/index.html
git commit -m "site: page copy for general users"
```

### Task 3: Theme toggle

**Files:**
- Modify: `site/main.js` (all of it — it was a placeholder)
- Test: `site/main.test.js`

**Interfaces:**
- Produces (module exports, used by Task 4 and by `node --test`):
  - `readStored(get: () => string | null): string | null` — calls `get()`, returns `null` if it throws
  - `resolveTheme(stored: string | null, systemDark: boolean): 'light' | 'dark'`

- [ ] **Step 1: Write the failing tests in `site/main.test.js`**

```js
const { readStored, resolveTheme } = require("./main.js");
const test = require("node:test");
const assert = require("node:assert");

test("readStored returns the stored value", () =>
  assert.equal(readStored(() => "dark"), "dark"));

test("readStored returns null when storage throws", () =>
  assert.equal(readStored(() => { throw new Error("denied"); }), null));

test("resolveTheme: stored choice wins over system", () => {
  assert.equal(resolveTheme("light", true), "light");
  assert.equal(resolveTheme("dark", false), "dark");
});

test("resolveTheme: follows system when nothing stored", () => {
  assert.equal(resolveTheme(null, true), "dark");
  assert.equal(resolveTheme(null, false), "light");
});
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `node --test site/main.test.js`
Expected: FAIL — `require("./main.js")` finds an empty module / exports undefined.

- [ ] **Step 3: Implement in `site/main.js`**

Shape: a UMD-style wrapper so the browser gets a plain script and Node gets exports —

```js
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.TomSite = factory();
})(typeof self !== "undefined" ? self : this, function () {
  function readStored(get) { try { return get(); } catch { return null; } }
  function resolveTheme(stored, systemDark) {
    return stored === "light" || stored === "dark" ? stored : (systemDark ? "dark" : "light");
  }
  // …DOM glue (below)…
  return { readStored, resolveTheme };
});
```

DOM glue (browser only, guarded by `typeof document !== "undefined"`): on load, `stored = readStored(() => localStorage.getItem("tom-theme"))`, `theme = resolveTheme(stored, matchMedia("(prefers-color-scheme: dark)").matches)`; if `stored` is null and the theme came from the system, do not set `data-theme` at all (let the CSS media query drive it — cheaper, and OS changes keep working live); otherwise set `document.documentElement.dataset.theme = theme`. `#theme-toggle` click: flip the current effective theme, `localStorage.setItem("tom-theme", next)` (wrapped in `try {}`), set `data-theme`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `node --test site/main.test.js`
Expected: PASS, 4 tests.

- [ ] **Step 5: Verify manually**

Run: `open site/index.html`
Expected: click toggle — theme flips instantly, no reload. Reload — the pick persists. DevTools → Application → clear `tom-theme` → the page follows the OS appearance again (Review Focus 3).

- [ ] **Step 6: Commit**

```bash
git add site/main.js site/main.test.js
git commit -m "site: theme toggle with system default and persistence"
```

### Task 4: Download link + copy buttons

**Files:**
- Modify: `site/main.js` (add exports + glue)
- Modify: `site/index.html` (give the two brew `<code>` lines a `.copy` button; the download button already exists from Task 2)
- Test: `site/main.test.js` (append)

**Interfaces:**
- Produces:
  - `pickDownloadUrl(releases: object | null): string | null` — from a GitHub `/releases/latest` response object, returns the `browser_download_url` of the first asset whose `name` ends with `.dmg`, else `null`

- [ ] **Step 1: Append failing tests to `site/main.test.js`**

```js
const { pickDownloadUrl } = require("./main.js");

test("pickDownloadUrl finds the dmg among other assets", () =>
  assert.equal(
    pickDownloadUrl({ assets: [
      { name: "checksums.txt", browser_download_url: "u1" },
      { name: "tom-1.4.0.dmg", browser_download_url: "u2" },
    ]}),
    "u2"));

test("pickDownloadUrl returns null with no dmg", () =>
  assert.equal(pickDownloadUrl({ assets: [{ name: "checksums.txt", browser_download_url: "u1" }] }), null));

test("pickDownloadUrl returns null for a failed or missing response", () =>
  assert.equal(pickDownloadUrl(null), null));
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `node --test site/main.test.js`
Expected: FAIL — `pickDownloadUrl` is not a function.

- [ ] **Step 3: Implement in `site/main.js`**

Add to the factory:

```js
function pickDownloadUrl(releases) {
  const asset = releases && releases.assets &&
    releases.assets.find(a => a.name && a.name.endsWith(".dmg"));
  return asset ? asset.browser_download_url : null;
}
```

Export it. Browser glue: `fetch("https://api.github.com/repos/platten/tom/releases/latest")` → `ok` response → `pickDownloadUrl(await res.json())` → if non-null, set `#download-btn`'s `href`. On any failure (network error, `!ok`, `null`) leave the static href untouched (Review Focus 1–2).

Copy buttons: each `.copy` button copies its sibling `<code>`'s text via `navigator.clipboard.writeText` (in a `try {}`, with `execCommand` fallback not required — log nothing, just no-op on failure), and shows "Copied" for 1.5 s.

- [ ] **Step 4: Run tests to verify they pass**

Run: `node --test site/main.test.js`
Expected: PASS, 7 tests.

- [ ] **Step 5: Verify end-to-end**

Run: `curl -s https://api.github.com/repos/platten/tom/releases/latest | head -20` (confirms the repo has releases and the asset naming), then `open site/index.html`
Expected: Download button's href in the DOM inspector is the live `…/releases/download/<tag>/tom-<version>.dmg`. Block the API in DevTools (Network → offline the fetch, or block the host), reload — href stays the static releases URL, no console errors (Review Focus 1). Click a copy button — command lands in the clipboard.

- [ ] **Step 6: Commit**

```bash
git add site/main.js site/main.test.js site/index.html
git commit -m "site: live download link and copy buttons"
```

### Task 5: Docs landing + README note

**Files:**
- Create: `docs/superpowers/specs/2026-12-06-tom-website-design.md`
- Create: `docs/superpowers/plans/2026-12-06-tom-website.md`
- Modify: `README.md` (Layout section, one new bullet)

**Interfaces:**
- Consumes: the spec and plan currently at `/Users/paul/.opencode/plan/2026-12-06-tom-website{,-design}.md`

- [ ] **Step 1: Land the spec and plan in the repo**

Copy the design doc to `docs/superpowers/specs/2026-12-06-tom-website-design.md` and this plan to `docs/superpowers/plans/2026-12-06-tom-website.md`. In both, fix the folder paths that were revised after approval: site folder `docs/` → `site/`, Pages source `main` / `docs` → `main` / `site`, and remove the "final home" note (it's now home).

- [ ] **Step 2: Add one bullet to the README Layout section**

After the `app/` bullet:

```
- `site/` — the GitHub Pages site (`https://platten.github.io/tom/`): one
  hand-written HTML page plus a small CSS file and a small JS file (theme
  toggle, live download link, copy buttons). No build step, no dependencies;
  `node --test site/main.test.js` checks its logic. Served by GitHub Pages
  from `main` / `site`.
```

- [ ] **Step 3: Verify**

Run: `node --test site/main.test.js && test -f docs/superpowers/specs/2026-12-06-tom-website-design.md && grep -n "site/ —" README.md`
Expected: tests pass, spec exists, README bullet present.

- [ ] **Step 4: Commit**

```bash
git add docs/superpowers/ README.md
git commit -m "docs: website spec and plan, README layout note"
```

- [ ] **Step 5: Post-merge note for the human**

In the PR description, list the one manual step: GitHub repo Settings → Pages → Build and deployment → Source "Deploy from a branch", branch `main`, folder `/site`. Nothing else needs doing; the site updates on every push to `main`.
