# Composer 05 implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Create session-only composer comments from selected local diff lines and ranges.

**Architecture:** Pierre owns inline comment entry and saved line annotations. The renderer submits selection anchors and comment mutations; native code validates provenance and owns the ordered workspace-tab draft. Native projections keep the diff annotations and composer summary synchronized immediately.

**Tech stack:** Swift, AppKit/SwiftUI, WKWebView, Svelte, Pierre Diffs.

**Source spec:** [composer.05](../specs/2026-06-02-ibudo-task-catalog.md#composer05-diff-selection-chips)

## Scope and invariants

- Support single-line and inclusive multiline selections from local Changes diffs, including the old and new sides.
- Reuse the existing aggregate composer pill, comment text validation, bounded excerpt capture, individual removal, and Remove All Comments.
- Include side identity in diff comment labels and outgoing text. Keep source-only labels unchanged.
- Keep saved comments visibly anchored in Pierre, with inline editing and deletion. Use one annotation group per side/end line, showing each comment's full range.
- Resolve renamed/deleted old-side selections to their old path. Do not show diff comments as current source-preview markers.
- Keep each comment in its owning tab. Body edits and failed sends preserve it; matching successful sends and Clear Composer remove it.
- Keep draft comments out of session persistence, generic action payloads, and content-bearing diagnostics.
- Exclude remote Git, GitHub comments, persistent reviews, source rebasing, and new Git operations.

## 1. Contracts and range validation

Ownership: implementation worker, core composer/diff contracts and their SwiftPM tests.

Extend comment provenance to distinguish local source comments from old/new diff comments without creating another draft store. Extend the dormant comment-chip intent to reuse the shared start/end selection-anchor shape.

Resolve anchors against loaded native diff lines. Require one file, one side, real side line numbers, and a contiguous loaded range. Normalize reversed endpoints. Capture complete selected logical lines using the existing byte limit. Reject mixed-file, mixed-side, missing-side, binary, unloaded, or unavailable selections.

Verify exact serialization, immutable provenance during edits, old-path rename/delete handling, range validation, tab isolation, and snapshot-safe draft clearing.

## 2. Pierre annotations and native storage

Ownership: implementation worker, renderer, bridge, Changes runtime, and native entry UI.

Use Pierre's gutter utility callback and annotation renderer. Update TypeScript validation, Swift decoding, raw schema validation, and shared fixtures together. Dedicated comment intents carry selection anchors, mutation IDs, comment IDs, and text. Native projections return only the safely matched annotations and mutation acknowledgment; absolute paths remain native.

Enable comment creation only where the native local document owner supports it. Revalidate renderer request/document/generation and pane/tab ownership on submission. Remember source identity and captured anchors in the session-only draft. Reattach only where the current path, side, range, and captured text still match. A failed mutation retains editor text with inline feedback.

Render the multiline editor and saved comments beneath the selected end line using Pierre annotations. Saved comments use the same compact input layout, with Delete visible; focusing their text enters editing and reveals Delete, Cancel, and Save. Saving returns to a blurred saved state, while Cancel restores the saved text. Add/Cancel, Command-Return, and Escape must work after pointer entry, including IME composition. Retain independent unfinished drafts at each annotation anchor through file navigation, annotation updates, and virtualization. Opening another location must not block on a hidden draft. Returning to an existing anchor resumes its text. Update affected items in place. Signal editor focus to native routing so the Git sidebar cannot intercept submission.

Publish draft changes immediately to both composer summary and diff annotations. Summary deletion, Remove All, Clear Composer, and matching successful send must also remove inline annotations. Clicking a diff summary item reuses or opens its captured Changes source in the owning tab and activates its file. Retain that navigation context only with the session draft. Reveal the commented range after loading only when its source and selected-text digest still match; stale comments open the file without highlighting unrelated coordinates.

Verify gutter callbacks, same-side range mapping, strict payload rejection, capability gating, stale requests, stale submission, and projection isolation in focused renderer/runtime tests.

## 3. Verification and completion record

Ownership: orchestrator, with independent spec and quality reviewers.

- Run focused SwiftPM contract/runtime suites, then applicable broader SwiftPM coverage.
- Run `just diff-renderer-check`, `just diff-renderer-test`, build the changed bundle, and verify freshness.
- Update project membership when required and run `just generate`.
- Build `IbudoDebug` with the shared DerivedData directory using `just build-debug-app`.
- Run focused Xcode tests with `just focused-test`, serial execution and coverage disabled.
- Run `swiftlint lint --no-cache --only-rule file_length` across the repository and `git diff --check`.
- Exercise gutter-to-inline-editor-to-saved-annotation with the composer already visible. Check immediate summary updates without changing file/focus, both sides and ranges, edit/delete, cancellation/focus, overlapping comments, and clearing from the composer. Keep automated and live evidence separate.
- Record actual verification and any remaining acceptance gaps in a composer.05 completion document. Update only the composer.05 tracker row to the supported status.

Do not commit or push without an explicit request. Preserve concurrent user changes.

## Replan conditions

Revisit the implementation if the installed renderer cannot produce same-side ranges, a production diff route has no trustworthy local document owner, or native entry cannot retain and revalidate the owning tab/document. A failing unrelated verification gate remains a documented blocker rather than permission for unrelated changes.
