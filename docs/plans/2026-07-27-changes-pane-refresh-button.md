# Changes Pane Refresh Button Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Keep the rendered Changes pane geometrically stable during post-render refresh by moving visible refresh progress into the existing Refresh button.

**Architecture:** Continue using the native-owned Changes projection phase. Initial `.loading` remains the native `Preparing Changes…` surface; WebKit treats `.refreshing` as retained-content revalidation and changes only the fixed toolbar button plus an accessibility-only announcement.

**Tech Stack:** Svelte 5, TypeScript, CSS, Vitest, Swift/AppKit host.

**Source Spec:** `docs/specs/2026-07-22-ibudo-changes-pane-state-synchronization-design.md`

---

### Task 1: Define the retained-refresh presentation

**Goal:** Existing renderer coverage expresses the approved stable-layout behavior.

**Files / Ownership:**

- Test: `IbudoWebAssets/DiffRenderer/web/src/routes/page.test.ts`

**Contract Delta:**

- Update the existing retained-refresh test; do not add a new test file.
- During `refreshing`, the Refresh button is disabled, busy, and contains its spinner.
- The visible `Refreshing changes…` status row is absent.
- An empty retained render continues to show `No changes to display`, never `Waiting for diff content`.
- Initial native loading behavior and actionable failure/pending rows remain unchanged.

**Required Evidence:**

- The focused existing test fails before production changes and passes afterward.

**Do Not Change:**

- Lazy per-file `Loading diff…`.
- Initial native `Preparing Changes…`.
- Failure, degraded, unavailable, or pending-operation presentation.

### Task 2: Implement stable refresh feedback

**Goal:** Post-render refresh changes only the existing toolbar control and accessibility state.

**Files / Ownership:**

- Modify: `IbudoWebAssets/DiffRenderer/web/src/routes/+page.svelte`
- Modify: `IbudoWebAssets/DiffRenderer/web/src/app.css`

**Contract Delta:**

- Derive refresh activity from `pane.phase === 'refreshing'`; add no parallel loading state.
- Preserve the button label and dimensions with a fixed icon slot.
- Show the refresh glyph while idle and an animated spinner while refreshing.
- Disable the button and expose `aria-busy` while refreshing.
- Keep `Refreshing changes…` as screen-reader-only live feedback.
- Suppress the visible refresh status row and preserve the retained empty state.

**Replan If:**

- The current projection phase does not reach WebKit before refresh work starts.
- Stable layout requires changing native lifecycle or bridge contracts.

### Task 3: Verify source, generated assets, and real UI

**Files / Ownership:**

- Generated: `IbudoWebAssets/DiffRenderer/web/build/`

**Required Evidence:**

- `just diff-renderer-format`
- `just diff-renderer-check`
- `just diff-renderer-test`
- `just diff-renderer-build`
- `just diff-renderer-verify`
- `just build-debug-app`
- Computer Use against the canonical `IbudoDebug.app`: after the first render, trigger Refresh and verify retained content does not move, the button becomes disabled with a spinner, and neither visible `Refreshing changes…` nor `Waiting for diff content` appears.
- `git diff --check`

**Do Not Change:**

- Swift runtime state contracts.
- Git acquisition or watcher behavior.
- Generic diff renderer behavior.
- Files rail and per-file loading presentation.
