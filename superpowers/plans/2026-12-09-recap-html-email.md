# Recap HTML Email Plan — the mail client receives rendered Markdown

> **For agentic workers:** one implementation task through the build lane (implementer → reviewer gate → validator proof), then rebuild and hand to Paul's eyes.

**Goal:** The email handed to the mail program is pre-formatted: the three note fields render through TOM's markdown block parser to HTML, so Mail opens a formatted draft — headings, lists, quotes, rules, bold/italic/code/links — instead of the plain-text projection's stripped lines.

**Why:** Paul: "make sure that the email that is sent to the email program is pre-formatted (rendered Markdown to HTML) and not plain text." The recap shipped with `NSItemProvider(object: draft.body as NSString)` — and the body was `recapBody`'s stripped plain projection — so Mail received the writer's markdown already flattened to plain text. The formatting the writer typed was the point; the email must carry it.

**Spec:** `superpowers/specs/2026-12-08-recap-email-design.md`, amended by this plan. The exposure plan (`2026-12-09-recap-exposure.md`) settled the topology; this plan changes only the body's format.

## Global Constraints

- Swift-only: no Rust, schema, wire, or fixture changes. The recipient never reaches the model; Other Notes stays out of both projections.
- macOS 26 floor; zero new dependencies. No new renderer library — the HTML render walks the existing `parseMarkdownBlocks` output, the same block parser the plain projection and `MarkdownText` use.
- **One tokenizer, two projections.** The plain projection's inline walk (verbatim zones for link targets and code spans, depth-counted parens, flanked delimiter runs) is the token source; the HTML renderer emits tags from the same tokens instead of stripped text. No second copy of the flanked-run logic — where the two walks live is the implementer's call, but the token walk has one home and exact-output tests pin both projections against the same inputs. The one deliberate asymmetry: the token walk recognizes both delimiter characters (`*` and `_`), the plain projection's rendering is star-only — star delimiters strip, underscore ones stay literal, the base Copy contract — and the HTML projection styles both (`<strong>`/`<em>`). One shared exemption from the flanking rules: an intraword `_` (between two word characters) is neither opener nor closer — CommonMark's rule, matching the viewer — so `snake_case` stays literal in both projections; an intraword `*` still styles (TOM's own contract). A crossing underscore pair (one that crosses a star span, `**a _b** c_`) is rejected — its underscores stay literal in both projections — so the kept pairs never cross; and one id allocator shared across the whole parse and its link-label recursion feeds every emphasis pair and every code span an identity, which the HTML matches open tags against, never tag name — a label's new `<em>` never inherits an ended outer span's, nor a label's `<code>` an outer `<code>`'s.
- **Copy Recap stays plain.** The pasteboard keeps `.string` with `recapBody` — Paul's ask names the email, not the copy. If the pasteboard should carry rich text too, that is a separate ask.
- Subject, recipient, gate, report sentences, stale rule, and the hand-off's lifetime rules are unchanged. The closed-door gate is unchanged.
- User-visible sentences stay byte-tested. No new sentences are expected; if the HTML path needs a report line, it gets one, byte-tested.
- HTML fragment, not a full document — mail clients render fragments; no `<head>`, no CSS beyond what semantic tags need. TOM owns the headings: the three field headings render as the email's headings (pin one level, e.g. `<h2>`, and use it everywhere — a writer's own heading block at the same level is a different element, TOM's field heading per section vs the writer's heading block per parsed block, so they stay structurally apart rather than colliding).
- Commits: `area: lowercase sentence`, on main as the work completes. DESIGN.md is the load-bearing design doc: the email-format paragraph lands in the same work, at its deliberate-detail register — the recap email section's "The body is plain text, not markdown" sentence is what changes.

## The Task

### The HTML body: render, hand off, test, write it down

**Files:**
- Create (or extend `RecapDraft.swift` — implementer's call, one home): `swift/Sources/TomKit/` — the HTML projection: `recapHTML(roses:thorns:helpNeeded:) -> String` (or the draft struct's body becomes HTML at the `makeRecapDraft` seam; `recapBody` stays for Copy). Block mapping: field heading → pinned heading level; `heading(level:inline:)` → its own level; `unorderedItem`/`orderedItem` → `<ul>/<ol>` + `<li>`; `quote` → `<blockquote>`; `rule` → `<hr>`; `paragraph` → `<p>`. Block separation preserved (the finding-2 lesson: no merged adjacent blocks). Inline: `**bold**`/`__bold__` → `<strong>`, `*em*`/`_em_` → `<em>`, `` `code` `` → `<code>`, `[text](url)` → `<a href="url">text</a>`. Everything escaped (`&`, `<`, `>`); outside-subset input degrades to escaped paragraph text, the projection's degradation rule.
- Modify: `swift/Sources/TomKitUI/MeetingView.swift` — `openEmail` hands the HTML over: the item provider registers as HTML (primary: `NSItemProvider(item: html, typeIdentifier: UTType.html.identifier)`; fallback if the SDK fights: `NSAttributedString(html:documentAttributes:)` as the object). Witness which registration the SDK vends (`registeredTypeIdentifiers` or the load path) in the report; Mail's rendering is the hand check. `Copy Recap` untouched.
- Test: `swift/Tests/TomKitTests/` — exact-output HTML tests: every block kind, inline kinds, escaping (an ampersand and an angle bracket survive as entities), degradation, block separation at mixed boundaries, the same inputs the plain projection's tests use (drift guard). `makeRecapDraft`'s body carries HTML (assert the shape, not the whole byte string, where the plain tests already pin the content).
- Docs: `DESIGN.md` (the recap email section's body-format paragraph — why HTML, what renders, Copy stays plain), the spec's amendment, `CLAUDE.md`'s file lists if a new file lands. README is the user-facing face: its email sentence stays format-agnostic unless the behavior changes.

**Verification:**
- `cd swift && swift test` full suite green (229/229 at base, ± new tests).
- App target `build` + `build-for-testing` SUCCEED.
- RecapFlowTests re-run (the copy path must be untouched; the compose path is not asserted — Mail never opens in the test).
- Rebuild, relaunch, Paul's eyes: open the viewer, Open Email Draft, and Mail shows the formatted draft (hand check — recipient, subject, formatted body; and the empty-recipient path).

## Non-Goals

- No change to the editor's cleanup, the model seam, the stale rule, or the flow test's mechanics.
- Rich-text Copy Recap is not in scope.
- The parked paladin lows and the older cleanup-wave pair stay parked.
- The signed-build composeEmail hand check stays a hand check (now also the HTML witness).