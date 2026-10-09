# Palette Git snapshot implementation plan

> **For agentic workers:** Execute task-by-task. Keep each task passing before moving to the next one.

**Goal:** Remove Git branch preparation from the palette's main-thread input path while preserving search results and action safety.

**Architecture:** Reuse immutable Git repository data to prepare a reusable, indexed search snapshot off-main. Rank lightweight candidates before constructing branch actions, validate returned actions against live state, and reject cancelled or stale results. Opening and typing use the asynchronous path.

**Tech stack:** Swift 6, Swift concurrency, SwiftUI/AppKit, SwiftPM and Xcode tests.

**Source spec:** The approved three-change scope in this chat: background Git search snapshot, actions only for returned matches, nonblocking palette opening and search. File-search optimizations are deferred.

## Evidence and constraints

- The real zed checkout has 1,692 branches. Original traces show roughly 3 seconds preparing each query, 84 ms file search, and 18 ms ranking. A live main-thread sample attributes 9,773 of 9,776 palette preparation samples to branch rows.
- Evidence is preserved under `/Users/asyl/Library/Logs/Ibudo-Diagnosis/2026-10-05/`.
- Existing Git acquisition already produces immutable Sendable snapshots; the expensive projection injects live dispatcher availability callbacks.
- Keep branch hierarchy collisions, worktree restrictions, remote/local repository identity, captured context, current branch, pending mutation, action confirmation, and execution revalidation intact.
- No commits, pushes, installation over `/Applications/Ibudo.app`, unrelated refactors, database resets, or file-search optimization.
- Use the existing checkout on `fix/palette-git-snapshot`. Only one implementation worker at a time. Fresh worker per task, followed by spec review and quality review. Resolve findings before the next task.
- Pure tests belong in `SwiftPMTests/<TargetName>SwiftPMTests`; AppKit/runtime tests retain their existing Xcode target split. Run Xcode tests serially with coverage disabled and the shared DerivedData from `justfile`. Regenerate Xcode membership after adding source/test files. Run repository-wide `swiftlint lint --no-cache --only-rule file_length`; do not change its settings or unrelated tests.

## Task 1: Indexed, cancellable Git search snapshot

**Ownership:** Pure Git branch search/policy code in IbudoCore and IbudoCommands, supporting off-main preparation in the appropriate existing module, and focused SwiftPM tests. API names may adapt to repository conventions.

**Contract:** Introduce immutable Sendable search data prepared from the existing repository snapshot off-main, reusable across queries. Capture repository identity once. Build branch lookup indexes once, preserving hierarchical name collision behavior and branch order/ties. Candidate construction must not call the live dispatcher or construct/validate every action. Expose narrow operations for candidate rows and indexed policy/action materialization for selected branches. Preserve existing callers until runtime integration in task 2. Add cancellation checks to bulk preparation and propagate cancellation to worker tasks.

**Evidence:** Focused SwiftPM tests covering equivalence with current branch policies, hierarchy collisions, worktree/current-branch rules, search identity/order, cancellation, and large branch input. Prefer behavioral assertions and bounded operation counts over fragile wall-clock thresholds. Run file_length lint and regenerate membership as needed.

## Task 2: Integrate snapshots and materialize returned matches

**Ownership:** Palette runtime composition/evaluator and Git palette snapshot cache/publication, plus focused runtime/component tests. Reuse task 1's API; coordinated adjustments are allowed within scope.

**Contract:** Capture immutable Git input and a validity key on MainActor, then prepare/search candidates off-main. Reuse prepared data for unchanged branch input; rebuild on relevant accepted branch/current-branch/worktree/endpoint changes, not unrelated working-tree refreshes. Keep mutable runtime/UI objects out of worker closures. Rank lightweight candidates with existing search semantics and materialize branch actions only for final returned matches. Apply current availability to returned actions and retain dispatcher execution-time validation. Reject publication after repository/context/session changes. Do not cache live enabled/disabled state as enduring search data. Source refresh, pending mutation and connection changes must retain correct behavior. Existing nonempty query flow should work end-to-end before task 3.

**Evidence:** Tests showing repeated queries reuse preparation, changed branch snapshots invalidate it, only returned branch matches invoke availability, no stale root/context results publish, and action behavior/confirmation remains valid. Use relevant SwiftPM and focused Xcode tests, shared DerivedData, serial execution, coverage disabled; run file_length lint.

## Task 3: Nonblocking opening, cancellation and interaction behavior

**Ownership:** CommandPaletteController search/open lifecycle, remaining runtime integration, focused controller/component/runtime tests, and required trace timings.

**Contract:** When the async provider exists, use it for empty-query opening and typing. MainActor must yield promptly so the field gains focus and input is processed. Preserve synchronous-provider compatibility where needed for existing callers. Cancel obsolete work before/during preparation, coalesce/reuse shared snapshot preparation safely, and retain generation/session/context checks. Preserve selection, action-list behavior, and pending Enter semantics so delayed results cannot execute a different action. Keep useful existing trace names/fields, adding only bounded timing fields needed to distinguish capture/preparation/ranking/publication if necessary.

**Evidence:** Deterministic tests for delayed opening, typing while search is pending, cancellation, close/reopen, source refresh, tab/context changes, and Enter during pending search. Build IbudoDebug and perform a real local-zed palette reproduction with before/after traces, including empty-query opening and rapid `connect` input. Inspect main-thread sample if remaining latency warrants it. Verify remote identity handling through focused tests and real profile mini if remote runtime inspection is needed. Do not execute mutating Git operations merely to verify search.

## Final acceptance

- Each task passes spec review then quality review; final combined diff gets an independent quality review.
- Focused relevant tests pass, IbudoDebug builds, generated project membership is correct, and repository-wide file_length lint exits successfully.
- Live traces show the original multi-second synchronous branch preparation is removed from opening and typing; report measured latency and any remaining limitation without claiming unobserved UX success.
- User manual interaction acceptance remains distinct from automated/runtime evidence.

## Execution status

- Task 1: complete; 18 focused SwiftPM tests pass, file_length and generation pass; spec and quality reviews passed
- Task 2: complete; spec and quality reviews passed. 8 focused component tests, trace test, 18 SwiftPM tests and file_length pass. Broad runtime suite 144/145, SSH profile test also fails with original composition (task2-ssh-baseline.log).
- Task 3: complete; spec and quality reviews passed. New async lifecycle, evaluator and trace checks pass; IbudoDebug builds and file_length passes (67 warnings, 0 serious). Controller suite 76/77 and runtime suite 144/145; the focus-diagnostic and SSH-profile failures were each reproduced against the original affected source (task3-focus-baseline.log and task2-ssh-baseline.log).
- Final combined independent quality review: passed, no shipping-blocking findings.
- Live verification: completed through computer use in IbudoDebug against the local zed checkout with 1,691 search candidates. Opening measured 10 ms and reopening 5 ms; successful initial focus requests followed in 66 ms and 45 ms. Main-thread input snapshot measured about 2.6–3.5 ms, versus roughly 3 seconds before. `connect` evaluated in 120 ms; immediate typing/backspace after reopening evaluated in 129 ms. Correct SSH/file/branch results appeared, branch actions opened without execution, and obsolete input searches were cancelled. Sanitized trace evidence: `/Users/asyl/Library/Logs/Ibudo-Diagnosis/2026-10-05/implementation/live-palette-timing.json`.
- Remaining observation: Escape dismisses the branch action menu but leaves AX focus on the window; clicking the parent search field restores typing. Reproduced twice. Its handler is unchanged, and review found no cause in this diff; whether it also occurs in the baseline app remains unverified. This is separate from the confirmed opening/input stall and remains unresolved.
- Temporary test tab closed and original Debug tab restored. Shipping Ibudo was not replaced. Changes remain uncommitted on `fix/palette-git-snapshot`; user manual acceptance remains outstanding.
