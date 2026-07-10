# Ibudo Git Panel Stale-While-Revalidate Design

Date: 2026-07-10
Target: Git right-sidebar refresh behavior

## Purpose

Keep the Git panel useful after its first successful load by showing repository-scoped cached data while newer data is fetched. Blend that behavior with cwd retargeting so stable panel regions remain mounted and only data that actually changed is reconciled.

## Current Problem

The service store already retains snapshots by repository root, but the focused Git runtime does not expose that cache as stable panel content during retargeting.

When the focused terminal context changes, the runtime currently:

1. Replaces the focused state with `resolving`.
2. Resolves the cwd to a repository root.
3. Publishes a resolved context with no snapshot.
4. Refreshes the complete repository snapshot.
5. Publishes the refreshed snapshot.

This makes the panel repeatedly leave and re-enter its loaded presentation. The complete snapshot also couples working-tree status, history, and stash reads even though the Changes view does not need every part to refresh together.

## Goals

- Show a cold-loading presentation only when no safe cached data exists.
- Preserve cached repository data during background revalidation.
- Keep the panel shell and unaffected regions mounted across cwd changes.
- Treat same-repository cwd changes differently from cross-repository changes.
- Refresh working-tree, history, and stash data independently.
- Never present one repository's content as belonging to another repository.
- Preserve existing stale-result rejection and mutation safety.

## Non-Goals

- File watching or automatic filesystem event coordination.
- Diff rendering, hunk staging, or conflict-resolution editing.
- Fetch, pull, push, branch, stash mutation, or PR workflows.
- Remote Git support.
- A generic stale-while-revalidate framework for unrelated panels.
- Changes to captured Changes-pane retargeting behavior.

## Repository Session Model

`GitRepositoryStore` remains the repository-root cache and source of repository data. Each cached repository is represented as a repository session with independently refreshable slices:

- Identity: canonical repository root, display name, and availability.
- Working tree: branch summary and changed-file state.
- History: recent commit entries.
- Stash: current stash preview data.

Each data slice carries:

- Its last successful value, if any.
- Its current refresh state: `idle`, `loading`, `revalidating`, or `failed`.
- The time of its last successful update.
- Its latest refresh error, if any.
- Its refresh generation for stale-result rejection.

`loading` means the slice has no successful value. `revalidating` means a successful cached value remains available while a newer request is pending. A failed revalidation retains the last successful value and records the error independently of other slices.

The implementation may evolve the existing snapshot and freshness contracts rather than introducing a new public session type, but the observable behavior and slice ownership must match this model.

## Focused Runtime Responsibilities

`GitFocusedRepoRuntimeModel` becomes the selector and coordinator for repository sessions. It owns:

- The focused terminal target and cwd.
- The current resolution generation.
- The confirmed repository root, when known.
- The active repository session.
- Repository-scoped panel UI state.
- Mutation and refresh coordination for the active repository.

The runtime must not reconstruct a blank repository context after resolution when a cached session for the confirmed root exists.

## Cwd Retargeting

### Same Repository

When a changed cwd resolves to the same canonical repository root:

- Keep the active repository session and visible content.
- Update the focused terminal provenance.
- Preserve selected tab, selected file, expanded folders, scroll position, and commit draft.
- Revalidate working-tree data in the background.
- Do not publish a cold-loading panel state.

Resolution still uses the current generation checks. The optimization is based on the confirmed canonical root, not on path-prefix assumptions.

### Cached Different Repository

When the cwd resolves to a different canonical repository root with cached data:

- Switch directly to that repository's cached session.
- Render its cached content immediately.
- Mark stale slices as revalidating.
- Restore that repository's retained panel UI state.
- Disable mutations until the new repository root has been confirmed for the current focus generation.

Content from the previous repository must not remain visible after the panel identifies the new repository.

### Uncached Different Repository

When the cwd resolves to a different repository with no successful cached data:

- Keep the panel shell and tabs mounted.
- Show cold loading only inside repository-dependent header fields and content regions.
- Disable repository mutations.
- Publish content as each required slice first succeeds.

The previous repository's files, branch, and mutation controls must not appear under the new target.

### Unresolved Or Unavailable Target

While a changed cwd has not yet resolved, the panel may retain its stable shell but must not allow actions against previously displayed repository data. If resolution proves that the target has no available local repository, show the existing unavailable reason in the repository-dependent content region.

## Refresh Policy

### Working Tree

Working-tree data includes branch state and changed files. It revalidates:

- After a cwd retarget resolves.
- After successful stage, unstage, bulk-stage, bulk-unstage, or commit operations.
- When the user manually refreshes.

Existing cached rows remain visible during revalidation. Successful results reconcile rows by repository-relative path instead of replacing the entire panel presentation.

### History And Stash

History and stash remain cached while the Changes tab is active. They revalidate when the History tab opens and their cached data is stale or invalidated.

A successful commit invalidates History. The next History visit refreshes it. If History is already visible, commit completion revalidates it immediately. Stash is not invalidated by stage, unstage, or commit operations.

### Manual Refresh

Manual Refresh always revalidates the working-tree slice. It also revalidates History and stash when the History tab is selected. Cached values remain rendered throughout the refresh.

### Freshness

Quick background revalidation is communicated by the refresh control without labeling otherwise usable data as stale. A stale indicator appears only when:

- Revalidation failed and cached data is being retained; or
- The cached value exceeds the configured freshness threshold.

Freshness is tracked per slice. A fresh working tree does not imply fresh History or stash data.

## Stable Panel Composition

The following regions remain mounted across revalidation and cwd retargeting:

- Panel container and fixed sizing.
- Repository header structure.
- Changes and History tabs.
- Sticky action row and commit box structure.

For same-repository revalidation, the panel also preserves:

- Selected tab.
- Selected file path when it still exists.
- Folder expansion state for paths that still exist.
- Scroll position.
- Commit draft.

For repository switches, selected file, expansion, scroll position, tab selection, and commit draft are repository-scoped. Returning to a cached repository restores its retained UI state. A repository's draft must never appear in another repository.

Rows removed by a successful refresh lose their selection and expansion entries during reconciliation. New rows enter their correct semantic bucket without resetting unaffected rows.

## Loading And Refresh Presentation

- The first uncached repository load may show the existing cold-loading treatment inside repository-dependent regions.
- Background revalidation keeps cached content visible.
- The Refresh button indicates active working-tree revalidation with a subtle animation.
- History and stash may show their own compact activity or failure state without affecting Changes.
- Mutation controls remain visible but disabled whenever the active repository is not confirmed for the current focus generation.
- The panel must not use whole-panel removal and insertion as refresh feedback.

## Failure Behavior

Failures belong to the slice that failed:

- Working-tree failure appears in the Changes presentation.
- History failure appears in History.
- Stash failure appears in History near stash content.
- Repository-resolution failure replaces repository-dependent content because there is no confirmed safe target.

A slice revalidation failure retains its last successful value and presents compact retry guidance. A cold-load failure with no successful value presents the existing empty or unavailable state for that slice.

Manual refresh failure may also produce the existing activity event and inline feedback. Automatic background failure must remain observable through diagnostics without causing an unrelated whole-panel error state.

## Mutation Coordination

File, bulk, and commit mutations continue to use the per-repository operation queue and their existing pending UI.

- Mutation requests capture the confirmed repository root and context generation.
- Mutations are unavailable while a cwd retarget has no confirmed repository for the current generation.
- A mutation result must match both the repository root and context generation before updating visible state.
- Mutation completion revalidates the working tree without clearing its cached content.
- Commit clears its draft only after command success.
- Commit success invalidates History and follows the History refresh policy.
- Mutation failure preserves the last safe cached snapshot and existing actionable inline feedback.

## Stale-Result Protection

Repository resolution, each refresh slice, and each mutation retain generation-based stale-result rejection.

A result may update visible state only when:

- Its focus context generation is current.
- Its canonical repository root matches the active confirmed root.
- Its slice refresh generation is current for that repository.
- The runtime model is still open and owned by the same workspace tab.

Discarded results remain traceable and must not clear newer pending or failure state.

## Diagnostics

Existing focused-repository and refresh traces remain. Add enough slice information to distinguish:

- Cold load from background revalidation.
- Working-tree, History, and stash refreshes.
- Cache hit from cache miss during repository selection.
- Same-repository cwd retarget from repository switch.
- Retained stale data after refresh failure.
- Slice-level stale-result rejection.

Paths continue to follow existing redaction and display-path rules.

## Verification

### Service Store

- Cached values remain available while their slice revalidates.
- Working-tree, History, and stash freshness and failures remain independent.
- A newer slice generation rejects an older result.
- Revalidation failure retains the last successful value.
- A fresh working tree can coexist with stale History and stash data.

### Focused Runtime

- Same-repository cwd changes never return the panel to cold loading.
- Same-repository cwd changes update terminal provenance and preserve repository UI state.
- Cached repository switches publish cached target content immediately after root confirmation.
- Uncached switches never present the previous repository as the new target.
- Mutations are unavailable while retarget resolution is unconfirmed.
- Stale resolution, refresh, and mutation results cannot overwrite the active repository.
- Repository-specific commit drafts never cross repository boundaries.

### Panel Model And View

- Revalidating slices keep cached content rendered.
- Cold loading affects only repository-dependent regions.
- The Refresh control reflects active working-tree revalidation.
- Slice failures appear only in their owning presentation.
- Manual refresh requests the correct slices for the selected tab.
- Commit success invalidates History without removing the panel structure.
- Row reconciliation preserves selection and expansion for surviving paths.

### Regression Boundary

Run focused SwiftPM and Xcode tests for the Git store, focused runtime, action routing, and panel model, followed by the debug-app build. Use the shared DerivedData path and disable code coverage for Xcode tests. Visual acceptance remains user-owned.

## Acceptance Criteria

- After the first successful load, ordinary refreshes do not replace cached content with loading states.
- Changing cwd within the same repository does not make the Git panel disappear and reappear.
- Returning to a previously loaded repository shows its cached content immediately after repository confirmation.
- Switching to an uncached repository never displays the previous repository's data as the target.
- Changes can refresh without waiting for History or stash reads.
- History and stash refresh lazily when History is used.
- Failures preserve safe cached values and stay scoped to the affected slice.
- Existing mutation pending states, errors, operation queueing, and stale-result protections remain intact.
