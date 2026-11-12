# Flutter Removal (Stage 2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete every surviving Flutter thread from the repo — the Dart app and its frozen spec suite, the flutter_rust_bridge surface and its codegen ritual, the Runner's Flutter fossils — leaving `ffi/` + golden fixtures as the only bridge surface and the native stack as the only UI, with README and CLAUDE.md telling that story; `main` receives all of it as exactly one commit.

**Architecture:** One surgical pass down three roots — the Dart tree under `app/` (carefully excluding the live SwiftUI shell in `app/macos` and the derivedDataPath `app/build/macos`), the frb surface in `rust/bridge` plus its root codegen config, and the three orphan/fossil files in the Runner (one of which still has pbxproj references) — then the two ritual files (`tool/dev.sh`, `.gitignore`), then the writing (README, CLAUDE.md, surviving doc-comments). Nothing lands on `main` until every suite that survived the deletion is green.

**Tech Stack:** Rust (cargo workspace), Swift 6.2 / SPM + XCUITest via xcodebuild (`DEVELOPER_DIR=` prefix on this machine), bash, git. Flutter, Dart and flutter_rust_bridge 2.13.0 exit: nothing in the repo needs either SDK after this commit.

**Spec:** `docs/superpowers/specs/2026-11-10-swift-ui-migration-design.md` §"Stage 2 — deleting Flutter (gated)" (lines 299–319) is the verbatim deletion list and this plan's checklist; §Acceptance items 1, 2, 4 are the final gate (item 3 dies here by design; item 5 — user dogfood "everything works" — is satisfied). Its constraints §321–333 carry into the Global Constraints below. `docs/superpowers/**` is a dated archive: its Flutter sentences are history, never edits.

## Global Constraints

- **`main` receives exactly one commit** (spec: "the deletion and the writing are one commit"). All work happens on branch `stage2-flutter-removal` cut from clean `main` (HEAD ≥ 70bbd80); intermediate commits are allowed on that branch only as checkpoints; integration is a squash so the landed history is one commit (Task 7).
- Every user-facing toolchain sentence that dies here must have its replacement written in the same commit: after this commit a fresh clone builds with `cargo build` and zero codegen ritual — that is a promise README/CLAUDE.md will make.
- Wire shapes unchanged: `rust/bridge/tests/fixtures/*.json` are never regenerated in this plan; `UPDATE_FIXTURES=1` is forbidden. rusqlite/libsqlite3-sys pins untouched. Swift 6 strict concurrency / macOS 26 floor untouched.
- `app/build/macos` is the derivedDataPath `dev.sh` passes and `release-macos.sh`/`signing-lib.sh` read (`app/build/macos/Build/Products/Release`); `app/build/` and the user's built Release `TOM.app` are never deleted. `app/` itself survives containing exactly `macos/` (live shell) + `build/` (disposable derived data).
- Never `git add -A`; stage the exact paths each step names. Root `/.build/` (untracked SPM scratch) becomes ignored in Task 5 and is never staged.
- Machine rules for verification runs: never two of {xcodebuild, `swift test`} concurrently (`pgrep -f` first, expect rc=1); the UI suite runs only with the screen unlocked (`ioreg -l -w0 | grep -o 'CGSSessionScreenIsLocked"=[A-Za-z]*'` → rc=1), one run at a time, and nothing ever `open`s or kills the user's TOM.app. Every xcodebuild carries `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Suite baselines entering the plan: cargo 70/70, swift 146/146, UI 48/48 (all green on main = 70bbd80). `flutter test`'s 67 exit by design — no surviving suite may still invoke Flutter.
- Commit style: one long lowercase narrative subject + trailer `-m "Co-Authored-By: Claude Code <noreply@anthropic.com>"`. Doc-comments keep their engineering claims and lose only their Dart/frb pointers — they are Stage 1 artifacts with deliberate prose.
- No merge, squash onto main, or push without the user's explicit choice at the finishing menu (Task 7 ends there).

## Review Focus

Inputs/conditions no task's happy path exercises but a person using this repo hits within a week; each line is pinned by the named task:

1. **A fresh clone on a machine with no Flutter SDK and no codegen binary** — pre-Stage-2 README said `cargo build` fails there without the gitignored glue; after this commit it must succeed. Pinned by Task 7 Step 2 (`git clone` to /tmp, plain `cargo build -p tom-bridge`).
2. **Wire bytes drifting while the bridge is operated on** — Swift and Rust pin the same fixture files; a fixture "fix" here would be a silent contract change. Pinned by Task 1 Step 4 (`cargo test --workspace` runs `dispatch_test` against the untouched fixtures — `UPDATE_FIXTURES=1` never appears in this plan) and Task 2 Step 3 (`swift test`'s FixtureTests decode the same bytes).
3. **pbxproj surgery leaving dangling references** — Stage 1 Task 2 lived through exactly this failure mode; `MainMenu.xib` still has three pbxproj objects and is not a bare file delete. Pinned by Task 3 Steps 2–3 (ref-count grep + clean xcodebuild Debug).
4. **The release pipeline going quiet-but-broken** — dev.sh green does not prove the embed check, hook gate, or signing paths after whole directories vanish. Pinned by Task 7 Steps 4–5 (`release-macos.sh` full run + notarize/distribute dry-runs).
5. **`.gitignore` surgery over-deleting** — the Flutter block currently also ignores the Xcode derivedDataPath; delete it whole and `git status` drowns in build noise on the next build. Pinned by Task 5 Step 2 (`git check-ignore` probes on `app/build/macos`, `swift/.build`, `/.build/`).

## File Structure

- Deleted: `app/lib`, `app/test`, `app/ios`, `app/macos/Flutter`, `app/pubspec.yaml`, `app/pubspec.lock`, `app/analysis_options.yaml`, `app/.metadata`, `app/README.md`, `app/.gitignore`, `app/.idea`, `app/tom.iml`, `app/.dart_tool` (untracked), `flutter_rust_bridge.yaml`, `rust/bridge/src/api/`, `rust/bridge/src/frb_generated.rs` (gitignored, rm from disk), `app/macos/Runner/AppDelegate.swift`, `app/macos/Runner/MainFlutterWindow.swift`, `app/macos/Runner/Base.lproj/MainMenu.xib`.
- Modified: `rust/bridge/src/lib.rs`, `rust/bridge/Cargo.toml`, `Cargo.lock` (regenerated), `rust/bridge/src/ffi/dispatch.rs`, `rust/core/src/lib.rs`, `rust/core/src/service/mod.rs` (comments), `app/macos/Runner.xcodeproj/project.pbxproj`, `tool/dev.sh`, `.gitignore`, `README.md`, `CLAUDE.md`, ~12 doc-comment lines in `swift/Sources/TomKit` + `swift/Tests/TomKitTests`, `app/macos/Runner/Configs/AppInfo.xcconfig` (comments).
- Created: this plan file only.

---

### Task 1: Take the frb surface out of the bridge

`rust/bridge` ships two surfaces; the Dart one goes first because everything else's verification runs `cargo build`. Delete `rust/bridge/src/api/` (mod.rs + mirrors.rs) and `rust/bridge/src/frb_generated.rs` from disk, delete the root `flutter_rust_bridge.yaml`, remove `pub mod api;` and `mod frb_generated;` from `src/lib.rs:16-19` plus the two sentences of two-surface history in its doc comment (:5,:7-8), remove the `#![allow(unexpected_cfgs)]` and its frb-macro rationale (:13-14 — if cargo then warns about cfgs, restore the attribute with a one-line honest reason; expect it not to), and drop `flutter_rust_bridge = { version = "=2.13.0", features = ["chrono"] }` + pin comment from `rust/bridge/Cargo.toml:12-14`, updating the crate description at :3 to the one-surface truth. Neutralize the Dart/frb sentences in `src/ffi/dispatch.rs:3`, `rust/core/src/lib.rs:3,5`, `rust/core/src/service/mod.rs:4` — keep each claim, drop only the dead pointer. `Cargo.lock` updates itself on the first cargo run (~48 packages become unreachable); it gets committed.

**Files:**
- Delete: `rust/bridge/src/api/`, `rust/bridge/src/frb_generated.rs`, `flutter_rust_bridge.yaml`
- Modify: `rust/bridge/src/lib.rs`, `rust/bridge/Cargo.toml`, `Cargo.lock`, `rust/bridge/src/ffi/dispatch.rs`, `rust/core/src/lib.rs`, `rust/core/src/service/mod.rs`
- Test: existing `rust/bridge/tests/{dispatch_test.rs,ffi_test.rs}` (nothing tests `api/` — confirmed by inventory)

**Interfaces:**
- Consumes: clean `main`; branch creation (Step 1).
- Produces: a `tom-bridge` that compiles with zero frb deps; a shrunk `Cargo.lock`; Tasks 2–6 run their cargo legs without ever needing `flutter_rust_bridge_codegen` on PATH.

- [ ] **Step 1: Branch.** `git checkout -b stage2-flutter-removal` from clean `main` (`git status --short` shows only `?? .build/`).
- [ ] **Step 2: Structural check (the failing test).** `grep -rn "flutter_rust_bridge" rust/bridge/Cargo.toml flutter_rust_bridge.yaml` → hits exist now; they must be gone by Step 5.
- [ ] **Step 3: Do the deletion and edits** exactly as described above, in this order so the crate never sits broken longer than one command: edit lib.rs and Cargo.toml first, then `git rm -r rust/bridge/src/api`, `rm rust/bridge/src/frb_generated.rs`, `git rm flutter_rust_bridge.yaml`.
- [ ] **Step 4: Verify.** `cargo test --workspace` → 70/70 green (this run rewrites `Cargo.lock`). `cargo build -p tom-bridge` → debug dylib builds. `grep -c flutter_rust_bridge Cargo.lock` → 0. Fixtures untouched: `git status --short rust/bridge/tests/fixtures/` → empty.
- [ ] **Step 5: Commit** (checkpoint on the branch): the seven paths above — "tear the flutter_rust_bridge surface out of tom-bridge so ffi/ and its fixtures are the only bridge, and Cargo.lock drops forty-eight dart-shaped packages with it".

### Task 2: Delete the Dart app tree and everything scaffolded around it

`app/` keeps only `macos/` (live shell incl. 15 tracked `RunnerUITests` files) and `build/` (derivedDataPath — **never delete**, the user's Release TOM.app lives inside). Delete: `app/lib`, `app/test`, `app/ios`, `app/macos/Flutter` (leftover xcconfigs + GeneratedPluginRegistrant.swift + ephemeral), `app/pubspec.yaml`, `app/pubspec.lock`, `app/analysis_options.yaml`, `app/.metadata`, `app/README.md`, `app/.gitignore` (the Flutter-create scaffold), plus the JetBrains cruft `app/.idea` + `app/tom.iml` (beyond the spec's list but plainly inside "remove the flutter code") and untracked `app/.dart_tool`.

**Files:**
- Delete (tracked, via `git rm -r --ignore-unmatch`): all paths above except `.dart_tool`
- Delete (untracked, via `rm -rf`): `app/.dart_tool`, `app/.idea`, `app/tom.iml`

**Interfaces:**
- Consumes: Task 1 (nothing cargo-side still needs the frb glue).
- Produces: no `pubspec.yaml` anywhere tracked → `cd app && flutter test` is structurally impossible; Tasks 4 and 6 rewrite the two files that still invoke it.

- [ ] **Step 1: Structural check.** `git ls-files app | grep -v '^app/macos/' | head` → the Dart tree listed; empty by Step 3's check.
- [ ] **Step 2: Delete.** One `git rm -r --ignore-unmatch` over the tracked list, one `rm -rf` over the untracked three.
- [ ] **Step 3: Verify.** `ls -A app` → exactly `build` and `macos`. `git ls-files app | grep -v '^app/macos/'` → empty. `cargo test --workspace && (cd swift && swift test)` → 70 + 146 green (nothing referenced Dart). `git status --short` → only staged deletions.
- [ ] **Step 4: Commit** — "delete the frozen Dart spec suite along with its scaffold, its iOS runner for a macOS-only product and even its IDE files, so app/ holds only the live shell and the derived data it builds into".

### Task 3: Bury the Runner's Flutter fossils

`AppDelegate.swift` and `MainFlutterWindow.swift` are true orphans (0 pbxproj refs) — plain `git rm`. `MainMenu.xib` is not: remove its `PBXFileReference` (~line 55), its group child entry (~line 152 in the Runner group), and the whole `PBXVariantGroup` for `Base.lproj/MainMenu.xib` (~lines 417–423), then `git rm app/macos/Runner/Base.lproj/MainMenu.xib`. `Info.plist`'s `NSMainNibFile` is already `""` (Stage 1 Task 2) — confirm, don't re-set. No build-file entries exist for the xib (it was never in a Resources phase) — if a dangling id appears after the surgery, that is the bug; chase the id, don't guess.

**Files:**
- Delete: `app/macos/Runner/AppDelegate.swift`, `app/macos/Runner/MainFlutterWindow.swift`, `app/macos/Runner/Base.lproj/MainMenu.xib`
- Modify: `app/macos/Runner.xcodeproj/project.pbxproj` (three object removals)

**Interfaces:**
- Consumes: Task 2 (`app/macos/Flutter` already gone, so no xcconfig ref can dangle).
- Produces: a pbxproj whose only sources are `TomApp.swift` + the UI-test target; the last file that could make a fresh Xcode open complain about Flutter.

- [ ] **Step 1: Structural check.** `grep -c -E "MainMenu|MainFlutterWindow|AppDelegate" app/macos/Runner.xcodeproj/project.pbxproj` → nonzero (the xib's three objects).
- [ ] **Step 2: Surgery + deletion.** `git rm` the three files; excise the three pbxproj objects. `grep -nE "MainMenu|MainFlutterWindow|AppDelegate" project.pbxproj` → empty; `plutil -extract NSMainNibFile raw app/macos/Runner/Info.plist` → empty string.
- [ ] **Step 3: Verify build.** `pgrep -f "xcodebuild|swift test"` → rc=1 (nothing else building). `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/build/macos build` → succeeds; `otool -L` on the built binary shows no FlutterMacOS.
- [ ] **Step 4: Commit** — "put the three Runner fossils in the ground, MainMenu.xib with its last three pbxproj references, so the shell's project file describes only TomApp.swift and the tests".

### Task 4: Rewrite tool/dev.sh without Flutter legs

The spec's new loop is `cargo test --workspace` → `cargo build -p tom-bridge` → `swift test` → the UI tests; the settled machine rule (spec Risks, README since Stage 1) keeps the ~35-minute UI suite outside the loop as its documented next command, so the loop ends with the native Debug build exactly as today, minus the codegen gate/run and the flutter test+analyze leg. Final file, whole:

```bash
#!/usr/bin/env bash
# The full dev loop from a clean checkout: run the Rust tests, build the debug
# dylib TomKit's tests dlopen, test TomKit, and build the native macOS app last
# so the loop ends having built the app that actually runs.
# The UI suite is deliberately not here: it drives a launched app for ~35
# minutes and needs the screen unlocked — run it on its own, like its briefs
# always did:
#   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
#     xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
#     -destination 'platform=macOS' test -only-testing:RunnerUITests
set -euo pipefail
cd "$(dirname "$0")/.."

cargo test --workspace
cargo build -p tom-bridge
(cd swift && swift test)
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
echo "dev loop green"
```

**Files:**
- Modify: `tool/dev.sh` (replace with the above)

**Interfaces:**
- Consumes: Task 1 (no codegen needed), Tasks 2–3 (the app it builds is what's left).
- Produces: the loop Task 7 runs end-to-end; README's Dev-loop section describes this file so it must match after Task 6.

- [ ] **Step 1: Replace the file** with the block above; `chmod +x` if the mode drifted.
- [ ] **Step 2: Verify.** `pgrep -f "xcodebuild|swift test"` → rc=1. `./tool/dev.sh` → ends `dev loop green` (cargo 70, dylib, swift 146, Debug build).
- [ ] **Step 3: Commit** — "cut the codegen gate and the Dart leg out of the dev loop until what remains is cargo, dylib, swift test and a Debug build of the app that runs".

### Task 5: Split the .gitignore's Flutter block, keep what Xcode still needs

The block at lines 6–17 is Flutter-labeled but `app/build/`, `app/macos/build/` and `app/**/DerivedData/` are now the Xcode build dirs the scripts use — they stay under a truthful header. Drop line 4 (`rust/bridge/src/frb_generated.rs` — file no longer exists), the Dart-specific entries (`.dart_tool`, `.flutter-plugins*`, `Pods`, `.symlinks`, windows/linux ephemeral, `app/lib/src/rust/`), and add `/.build/` (the root SPM scratch that has ridden untracked for weeks). `swift/.build/` already exists — spec's "add if not already ignored" is satisfied by keeping it. Final file, whole:

```
# Rust
/target/
**/*.rs.bk

# Coverage & artifacts
coverage/
*.lcov
*.dmg
dist/

# Signing: tool/signing.example.env is the template; the real file holds the
# identity name and a keychain profile name, never a secret.
tool/signing.env
tool/AuthKey*.p8

# Misc
.DS_Store
.env

# Swift & Xcode build output — app/build/macos is the derivedDataPath dev.sh
# and the release scripts hand to xcodebuild; /.build/ is SPM scratch from
# running swift at the workspace root.
swift/.build/
/.build/
app/build/
app/macos/build/
app/**/DerivedData/
```

**Files:**
- Modify: `.gitignore` (replace with the above)

**Interfaces:**
- Consumes: nothing live; Tasks 1–4 removed the things whose entries died.
- Produces: a `git status --short` that stays empty after any build, through integration.

- [ ] **Step 1: Replace the file** with the block above.
- [ ] **Step 2: Verify.** `git check-ignore -v app/build/macos swift/.build .build` → three hit lines; `git status --short` → only the staged/unstaged `.gitignore` itself (root `/.build/` now invisible); `git ls-files | grep -E 'dart_tool|flutter'` → empty.
- [ ] **Step 3: Commit** — "split the Flutter half of .gitignore away from the Xcode build directories it had been sheltering and finally ignore the root .build scratch".

### Task 6: Write it down — README, CLAUDE.md, and the surviving doc-comments

Repo doctrine makes this task load-bearing, not cosmetic: README is *the* design document. Rules for every edit below: keep the engineering claim and the section's structure, delete only sentences that point at Dart, frb codegen, or a deleted file; no restructuring, no rewriting paragraphs that don't mention Flutter.

**README.md** (inventory line refs are from HEAD; re-grep before editing — earlier tasks shifted nothing in README, but trust the grep): title/intro (:9) drops the pending-removal Flutter clause; `## Layout` (hits ~23-24, ~55-57) describes `app/` as the shell's home (macos shell + disposable build dir), no Dart tree, no frb; `## Menus & keys` (hits ~191-193) loses its Dart sentences; `## Dev loop` (hits ~242-266) becomes Task 4's actual loop — the 2.13.0 pin sentences at ~242-245 and every codegen/flutter step die, the fresh-clone story flips to "`cargo build` needs nothing before it," and the UI-suite command + screen-lock rule stay documented; `## Running the macOS app` (hits ~325, ~331) same rule. `## Dates` and `## Signing & notarization` are already clean — hands off.

**CLAUDE.md**: `## What this is` (:7) names the native app as the app, full stop — the Flutter-pending-removal clause dies; Commands: dev.sh blurb becomes Task 4's loop, the 2.13.0 toolchain-pin sentence and the "REQUIRED before any cargo build on a fresh clone" frb codegen block (:13, :24) are deleted, both `flutter` command blocks and the "or the bundle path when one exists" dylib sentence that mentions Flutter are deleted (`cargo test -p tom-core due` and the UI-suite/release/signing commands all stay exactly as they are); `### rust/bridge` becomes the one-surface story — delete its intro clause and the whole `api/` bullet, keep `ffi/`, wire-conventions and fixtures bullets verbatim; `### app/macos`: rewrite nothing except deleting the orphan note (its files are now deleted); the entire `### app/ (Flutter — pending removal)` section is deleted; `### macOS runtime facts` (:92) drops `flutter test` from the un-sandboxed list, keeping cargo and swift.

**Doc-comments**: one-clause surgery, same rule, on exactly these lines — `swift/Sources/TomKit/{TestFeedServer.swift:12, Support.swift:5+14, CommandRouter.swift:5, TomService.swift:4+14, AppModel.swift:43+402, Domain.swift:9, Bridge.swift:4}`, `swift/Tests/TomKitTests/{FixtureTests.swift:5, SupportTests.swift:7}`, and `app/macos/Runner/Configs/AppInfo.xcconfig` comments (:5,:7,:16-17). Leave `tool/release-macos.sh:14`'s "flutter build macos --release used to" comment alone — it is honest lineage, and Task 7's grep whitelists exactly it.

**Files:**
- Modify: `README.md`, `CLAUDE.md`, the 13 swift comment lines, `app/macos/Runner/Configs/AppInfo.xcconfig`
- Commit addition: this plan file, `docs/superpowers/plans/2026-11-12-flutter-removal.md`

**Interfaces:**
- Consumes: Tasks 1–5 for the true state of every file it describes.
- Produces: a repo whose two load-bearing documents make promises that are all true; the only remaining Flutter words in tracked files (outside `docs/superpowers/`) are release-macos.sh's one lineage comment.

- [ ] **Step 1: Edit README.md** section by section per above; `git grep -in -E 'flutter|dart|pubspec|frb' README.md` → empty.
- [ ] **Step 2: Edit CLAUDE.md** per above; `git grep -in -E 'flutter|dart|pubspec|frb' CLAUDE.md` → empty.
- [ ] **Step 3: Edit the doc-comment lines** (each keeps its claim, loses its Dart pointer); `git grep -in -E 'flutter|dart' swift app/macos/Runner` → empty.
- [ ] **Step 4: Repo-wide sweep (the acceptance grep).** `git grep -iln -E 'flutter|dart|pubspec' -- ':!docs/superpowers'` → only `tool/release-macos.sh`. Whole-repo frb sweep: `git grep -iln 'flutter_rust_bridge\|frb' -- ':!docs/superpowers'` → empty. This is the failing test that has now passed: every one of these hits existed at plan time.
- [ ] **Step 5: Cheap re-verify** (comment/doc edits only): `cargo test --workspace && (cd swift && swift test)` → 70 + 146.
- [ ] **Step 6: Commit** — README, CLAUDE.md, the comment files, and this plan doc: "and write it down: README and CLAUDE.md now describe the one UI stack and the codegen-free loop that the deleted files finally make true".

### Task 7: Full acceptance and the finish menu

The spec's Acceptance list, native-stack half plus item 4. Order matters for the machine rules: every xcodebuild/swift run alone, screen unlocked through the whole UI suite.

- [ ] **Step 1: Re-run the loop.** `./tool/dev.sh` → `dev loop green`.
- [ ] **Step 2: Fresh-clone proof (Review Focus 1).** `rm -rf /tmp/tom-fresh-check && git clone -q . /tmp/tom-fresh-check && cd /tmp/tom-fresh-check && cargo build -p tom-bridge && cargo test --workspace` → both green with zero codegen invoked; `ls /tmp/tom-fresh-check/app` → only `macos` (build/ is clone-invisible); `rm -rf /tmp/tom-fresh-check`.
- [ ] **Step 3: The UI suite, once.** Lock probe → rc=1; `pgrep -f "xcodebuild|swift test"` → rc=1. Run (~37 min, unlocked until done): `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' test -only-testing:RunnerUITests`. Verdict grep on the log: `Executed 48 tests, with 0 failures` and `** TEST SUCCEEDED **`.
- [ ] **Step 4: Release pipeline (Review Focus 4).** `./tool/release-macos.sh` → rc 0: icon regen, embed check, the hook gate's honest silence (its only output form is a refusal), sign/verify. Then prove spec acceptance item 4's "no Flutter inside": `strings app/build/macos/Build/Products/Release/TOM.app/Contents/MacOS/TOM | grep -i flutter` → empty; same over `Contents/Frameworks/libtom_bridge.dylib`.
- [ ] **Step 5: Dry-run legs.** `TOM_DRY_RUN=1 ./tool/notarize-macos.sh && TOM_DRY_RUN=1 ./tool/distribute-macos.sh` → both complete.
- [ ] **Step 6: Hygiene.** `git status --short` → clean (`/.build/` invisible). Masked-only check on signing: no `tool/signing.env` value ever printed in any log.
- [ ] **Step 7: Report and hand the decision to the user.** Summarize green counts (cargo 70, swift 146, UI 48, release verified, fresh clone clean), list the intentionally-unchanged (`docs/superpowers/` archive, release-macos.sh lineage comment), then invoke **superpowers:finishing-a-development-branch** — fresh menu, explicit user choice required. If the branch carries more than one checkpoint commit, integrate via squash so `main` gains the single narrative commit the spec demanded ("…the deletion and the writing are one commit"); candidate story for the squashed subject: *"delete flutter, finally: the dart spec suite and scaffold, the frb wire surface and its codegen ritual, the runner's three fossils with MainMenu.xib's last pbxproj anchors, and every sentence README or CLAUDE.md still spent describing them — dev.sh is cargo-dylib-swift-build now, .gitignore keeps the build dirs the block was sheltering, and a fresh clone builds with nothing installed but rust — verified by cargo 70, swift 146, UI 48 of 48, a release bundle that strings no flutter, and a pristine /tmp clone"*.

---

## Deferred minors (not this plan's; carried for the final report)

- Hook-gate `find` in release-macos.sh widen to `$bundle/Contents` if a helper/XPC target ever exists.
- `meetingRow` (PersonDetailView.swift:509) / `SearchView.hitRow` (SearchView.swift:271) VoiceOver-activation gap — any fix must use the settled two-node row pattern.
- The "simply record the sessions themselves" design conversation — only if the user raises it again.
