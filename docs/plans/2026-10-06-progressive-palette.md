# Progressive Palette Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Show usable palette defaults and Recents immediately, then enrich results without blanking the list or changing the action the user is selecting.

**Architecture:** Reuse the existing synchronous search seam for cheap in-memory rows and extend the asynchronous search seam to publish progressively. Preserve context/query/session guards and off-main Git preparation. Keep current-context results visible while their slower sources refresh.

**Tech Stack:** Swift 6, SwiftUI/AppKit, SwiftPM/XCTest, runtime traces.

**Source Spec:** User request in this chat and `/Users/asyl/Pictures/screenshots/Screen Recording 2026-10-06 at 10.28.13.mov`.

## Evidence and scope

- Baseline commit: `7e534ea` on `fix/palette-git-snapshot`. The recording shows an empty palette before default options appear.
- `CommandPaletteController.open` clears results, the async search bypasses its synchronous provider, and runtime supplies an empty synchronous provider. All rows await Git preparation and file evaluation.
- This is application behavior, not stale configuration; restart or cleanup cannot make ready rows publish before the awaited work.
- Recents is derived by `RootSearchEngine` from ready rows and cached usage scores. Reuse existing ranking and category semantics.
- Do not broaden into the unresolved action-menu Escape focus issue or change Git/file discovery, search matching, persistence, or usage scoring.
- Keep this branch and original checkout. No commit or push for this new work unless requested. The preceding commit authorization covered the completed change.

## Task 1: Immediate results with safe progressive enrichment

**Ownership:** One implementation worker owns `IbudoAppShell/CommandPalette` search lifecycle; `Ibudo/RuntimeComposition` palette source assembly/evaluator/cache; directly related controller/component tests and project membership. Create cohesive files only if necessary. Root owns this plan and live verification.

**Contract:**

- Opening publishes inexpensive current-context defaults and existing Recents before yielding to slow work. No disk/network/Git preparation or large branch scan in this immediate path. Clearing a query also restores defaults immediately. Ready nonempty-query matches must not wait for slower sources.
- Continue using cached usage/profile/snippet data. Warm usage scores asynchronously during bootstrap rather than on first palette search. On a truly cold cache, show defaults immediately and publish Recent independently when scores arrive, without waiting for Git/files. Cover delayed usage loading; do not add blocking reads.
- Git and file enrichment can complete independently: one source must not hold ready results from the other. Reuse existing off-main Git snapshot work and materialize only returned branch matches.
- Retain usable same-query/same-context results during source refresh, including when a source fails or is cancelled. Authoritative successful empty results may remove obsolete rows. Never display or execute rows retained from another repository/endpoint/context or a different query.
- Preserve explicitly selected row identity as enrichment inserts/reorders rows, including navigation that stays on the first row and opening its action list. Before user interaction, let the implicit default selection follow the best-ranked result; a weak immediate match must not remain selected over a better arriving branch/file match. Preserve open action lists when selected row/action payload is unchanged. If a selected row disappears, handle fallback explicitly; do not silently redirect a pending activation to another action.
- Immediately published rows are interactive. Enter/click on a ready row dispatches that row with existing live validation, without waiting for unrelated enrichment. If no valid current-query result exists yet, preserve safe pending-Enter semantics. Cancellation, close/reopen, context changes and normalized query guards apply to every partial and final publication.
- Prefer small changes to current seams, not a general search orchestration framework. Keep synchronous-only callers working. Adapt API shapes as needed and update callers/tests.
- Add bounded traces to distinguish immediate publication, enrichment publication/completion and discarded work, with result counts, trigger/phase and durations. No raw query text or secrets. Avoid activity-feed spam on keystrokes. Existing timing traces should remain meaningful.

**Evidence:**

- Add a deterministic delayed-source regression before changing behavior: ready Recents/defaults visible and executable while Git/file enrichment remains blocked.
- Cover independent source completion, query clearing, same-query refresh retention, selection identity, action-list preservation, pending Enter with no ready row, source failure/cancellation, stale publication after close/reopen or context/query change.
- Use existing `CommandPaletteControllerTests`, component palette runtime/evaluator/cache/trace tests and focused SwiftPM tests if pure modules change. Run `just focused-test <scheme> <selector>` with shared DerivedData, serial execution and coverage disabled. No parallel Xcode recipes. Investigate failures rather than weakening assertions.
- Known baseline failures: controller focus diagnostic includes extra divergence events; runtime SSH startup query 22 misses a profile. Both were reproduced against original affected source in prior logs under `/Users/asyl/Library/Logs/Ibudo-Diagnosis/2026-10-05/implementation`.
- Run `swiftlint lint --no-cache --only-rule file_length` repository-wide; zero serious violations required. No suppressions/threshold changes or unrelated test edits. Run `just generate` if membership changes, `just build-debug-app`, and `git diff --check`.

## Final verification

- Fresh spec review, then quality review; fix findings and repeat affected checks. Independent final review of combined change.
- Use computer use in IbudoDebug on a local zed terminal. Verify visible defaults/Recents on opening, immediate typing/clearing/reopening, incremental enrichment and stable selection. Do not execute mutating Git actions. Preserve user sessions and remove only temporary test panes.
- Inspect traces for immediate rows before background completion and confirm original multi-second main-thread Git work has not returned. Distinguish published rows from rendered/focused UI evidence.
- Keep shipping Ibudo untouched. Report observed performance and remaining limitations; user manual UX acceptance remains separate.

## Execution status

- Implementation: complete; immediate authoritative ready results, independent Git/file enrichment, bounded slow-source retention, selection/activation safeguards, startup usage warming and publication traces are implemented.
- Plan review: passed after making cold-cache usage loading explicit. The immediate-ready regression failed against the baseline and passes with the implementation.
- Spec, quality and independent final reviews: passed, no shipping-blocking findings. Final review confirmed path/context-scoped presentation retention across file-root revisions matches existing file-search presentation behavior; full-root checks still reject stale asynchronous publication.
- Verification: six source/evaluator tests, 17 trace tests and four branch-cache tests pass. Controller suite: 86 tests with only the known focus-diagnostic test failing three assertions. Runtime suite: 145 tests with only the known SSH startup-profile test failing. Debug build passes; repository-wide file_length passes with 67 warnings, zero serious violations; diff check is clean. Logs: `/Users/asyl/Library/Logs/Ibudo-Diagnosis/2026-10-06/progressive-palette/`.
- Live verification: rebuilt IbudoDebug tested through computer use on the local zed pane with 1,691 Git candidates. Default/Recent rows and field focus were visually verified. First open published 29 ready rows in 3.2 ms before the 8 ms open span completed. Reopens with 50 retained/enriched rows published in 16–17 ms (21 ms open). Final `connect` ready matches published in 2.7 ms; Git/files then published independently. Clearing restored 29 defaults in 2.8 ms. Immediate activation of the Recent Toggle Composer action succeeded; Composer was hidden afterward and the original Git sidebar state restored. No Git mutations were executed. Sanitized metrics are saved as `live-palette-timing.json` in the log directory.
- Changes remain uncommitted on `fix/palette-git-snapshot`. Shipping Ibudo is unchanged. User manual UX acceptance remains separate from these checks.
