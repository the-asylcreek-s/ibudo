# Ibudo Git Changes 05 Design

Date: 2026-07-20
Task: `git-changes.05: Changes Pane`

## Brainstorm Result

The task catalog, completion tracker, Git and pane contracts, completed
`git-changes.03` and `.04` work, current implementation, local reference
projects, and current Git documentation settled the initial task-level
decisions. During implementation, the user removed hunk stage/unstage entirely
after the pinned Pierre `CodeView` public API gate failed. The approved revised
boundary retains hunk rendering and navigation without hunk mutation.

`git-changes.05` completes the captured Changes-pane workflow over the shipped
native/WebKit renderer host. It adds live working-tree diff acquisition,
selected-file navigation, combined/unstaged/staged modes, file and hunk
rendering and navigation, file stage/unstage, and mutation-triggered refresh. It
does not add hunk mutation, watcher refresh, discard, line staging,
history/stash/branch/PR diffs, composer chips, or remote Git.

In this specification, **native** means Swift app/service-side authority; it
does not imply SwiftUI presentation. UI ownership is stated explicitly as
SwiftUI or Svelte/WebKit.

This design resolves `.05` as follows:

- Keep each Changes pane bound to the `repoRoot` captured at creation.
- Keep the toolbar, pane-local feedback, and unavailable/degraded shell in
  SwiftUI, but render the collapsible file rail inside the existing
  AppKit-hosted WebKit surface with vanilla `@pierre/trees` beside
  `@pierre/diffs`.
- Pin `@pierre/trees` to `1.0.0-beta.5`, use only its vanilla root entry point,
  and treat it as a presentation dependency rather than a source of Git truth.
- Support combined, unstaged, and staged working-tree modes.
- Keep unified rendering as the only display mode in `.05`; split rendering is
  not included by the catalog's conditional criterion.
- Acquire staged and unstaged data as separate authoritative Git diff lanes.
  Combined mode groups both lanes for presentation without synthesizing one
  misleading combined diff.
- Keep Git mutations native. Swift owns repository-relative file records and
  file-action eligibility. The web surface receives bounded presentation values
  and opaque file-action IDs, and emits typed intents only.
- Serialize file mutations through the existing per-repository
  `GitOperationQueue`.
- Refresh status and the active diff lanes after each completed file mutation
  while retaining the pane and last safe content. Retain the selected file when
  it still exists after reconciliation; otherwise use the deterministic
  neighboring row rule defined below.
- Keep structured hunk rendering and previous/next-hunk navigation, but expose
  no hunk mutation controls, intents, provenance, stale checks, or patch-apply
  workflow.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `.05` purpose,
  prerequisites, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `.03` and `.04`
  routing.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/01-app-state-and-pane-model.md`.
- `docs/architecture-decisions/03-persistence-and-restore-model.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/specs/2026-07-08-ibudo-git-changes-02-design.md` and completion.
- `docs/specs/2026-07-09-ibudo-git-changes-03-design.md` and completion.
- `docs/specs/2026-07-18-ibudo-git-changes-04-design.md`, plan, and completion.
- Current source around `ChangesPaneContext`, `GitRuntimeCoordinator`,
  `GitRepositoryStore`, `GitRepositoryMutationService`, `GitOperationQueue`,
  `DiffDocument`, `DiffRuntimeCoordinator`, `DiffRendererRuntimeHandle`,
  `DiffRendererIntent`, runtime composition, the Svelte/Pierre renderer, and
  their existing SwiftPM and hosted tests.
- Local references under `Documents/{zed,muxy,cmux,warp,t3code,macterm,ghostty}`
  for staged/unstaged presentation, renderer navigation, and non-applicable
  review workflows.
- Current primary Git documentation for
  [`git diff`](https://git-scm.com/docs/git-diff) and
  [`git status`](https://git-scm.com/docs/git-status), plus the current
  [Pierre Diffs documentation](https://diffs.com/docs).
- Current [`@pierre/trees` documentation](https://trees.software/docs),
  [vanilla package source](https://github.com/pierrecomputer/pierre/tree/main/packages/trees),
  [package manifest](https://github.com/pierrecomputer/pierre/blob/main/packages/trees/package.json),
  and [Apache 2.0 license](https://github.com/pierrecomputer/pierre/blob/main/packages/trees/LICENSE.md)
  for its path-first API, lifecycle, Shadow DOM, dependency graph, and beta
  boundary.

## Catalog Boundary

The `.05` catalog entry originally included hunk stage/unstage and stale-hunk
rejection. The approved July 20 scope revision removes that workflow entirely.
The amended `.05` completion criteria are:

```text
Changes pane captures repo root at creation.
Focusing another terminal does not retarget the pane.
Unified and split modes work if included.
File-level stage/unstage updates status after completion.
```

Unified display is included and remains the only `.05` display style. The
conditional split criterion therefore does not require split rendering.

The complete `.05` boundary is live working-tree Changes-pane behavior. Commit,
stash, file-history, branch/range, and PR diff consumers may reuse the renderer
later, but their acquisition and workflows are not part of this task.

## Scope

Included:

- Live local working-tree diff acquisition for the captured repository.
- Combined, unstaged, and staged source modes.
- Native parsing into existing source-neutral `DiffDocument`, `DiffFile`,
  `DiffHunk`, and `DiffLine` contracts, extended only where lane and file-rail
  metadata is required.
- A SwiftUI toolbar and summary/status/failure shell around the existing
  renderer host.
- A collapsible/filterable `@pierre/trees` vanilla file rail composed inside the
  shipped Svelte/WebKit bundle beside the `@pierre/diffs` view.
- A typed Swift-owned file-rail snapshot, a small Svelte Trees adapter,
  selected-file synchronization, and deterministic Trees teardown with the
  pane renderer.
- Unified structured diff rendering through the shipped Svelte/Pierre bundle.
- File-level stage and unstage from the Changes pane.
- Structured hunk rendering and previous/next-hunk navigation without hunk
  mutation authority.
- Mutation-triggered status and active-diff refresh.
- Pane restore from captured repo, selected file, source mode, file-rail state,
  and renderer hints.
- Stable action routing, bounded traces, inline feedback, and activity records
  for user-triggered failures.
- Focused automated service, runtime, bridge, hosted-WebKit, persistence, and
  build evidence.

Excluded:

- Split diff rendering or a split/unified toggle.
- Line or selected-range staging.
- Hunk stage/unstage, hunk mutation intents, patch provenance, stale-hunk
  validation, and patch application.
- Hunk or file discard, restore, untracked deletion, or other destructive
  mutations.
- Stage-all, unstage-all, commit, amend, or other sidebar workflow duplication.
- Composer comment-chip creation; `composer.05` owns it.
- Watchers, polling, automatic index/HEAD/worktree refresh, or refresh
  coalescing; `git-changes.06` owns them.
- Commit-history, file-history, and stash diff acquisition or workflows;
  `git-changes.07` owns them.
- Branch/range and PR diffs, branch workflows, GitHub, `gh`, and review panes.
- Conflict-resolution editing.
- Remote Git or remote diff rendering.
- Renderer-owned Git commands, patch construction, stale decisions, storage,
  diagnostics truth, or repository/filesystem access.
- Trees-owned file discovery, status truth, action eligibility, persistence, or
  mutation authority.
- File rename, move, drag/drop, filesystem mutation, or private Shadow DOM
  patching through `@pierre/trees`.
- React entry-point use or a second renderer message channel for the file rail.
- Shipping-scale threshold tuning beyond the bounds already required by `.04`.

## Route Through Completed Work

Use completed foundations directly:

- `ChangesPaneContext` remains the durable captured identity and restore intent.
  Focusing a terminal, changing the Git sidebar repo, or switching workspace
  tabs does not change its `repoRoot`.
- `GitRuntimeCoordinator` and `git.open_changes` remain the creation path. The
  action reuses the most recently active live Changes pane for the same repo in
  the source workspace tab and updates its selected file when supplied. It
  creates a pane only when no such pane exists; it must not create one pane per
  file merely because `selectedFile` changed.
- `GitRepositoryStore` remains the source of last-known-good status state and
  pending-operation visibility.
- `GitRepositoryMutationService` and `GitOperationQueue` remain the file
  mutation and per-repo serialization boundaries.
- `DiffDocument` remains the source-neutral renderer payload. Git-specific
  mutation authority stays in an app/service-owned lookup keyed by opaque file
  action IDs.
- `DiffRuntimeCoordinator`, `DiffRendererRuntimeStore`, and
  `DiffRendererRuntimeHandle` continue to own one reusable renderer runtime per
  pane content ID. Refreshes replace document generations; they do not recreate
  the WebView.
- The existing Svelte page remains the web composition point. It mounts one
  vanilla Trees model beside the reusable Pierre diff component, while the
  existing Pierre adapter remains responsible for file-ID indexing and
  targeted diff scrolling.
- `DiffRendererNativeHost` remains a passive AppKit host. Adding the web file
  rail does not add a second WebView or a second native renderer host.
- The existing versioned bridge carries tree presentation state and tree
  intents. No parallel JavaScript message channel is added.
- Runtime composition replaces `UnavailableDiffDocumentProvider` and
  `DisabledDiffRendererIntentConsumer` with captured-context-aware production
  implementations.
- The existing renderer bridge continues to validate pane, request, document,
  generation, capability, and event identity before forwarding an intent.
- Only the `@pierre/trees` vanilla root entry point is bundled. Its exact beta
  version, Apache license and notice, Preact runtime dependencies, React peer
  declarations, and emitted assets are included in production bundle evidence;
  React entry points must not be imported or shipped.
- Trees and its Preact runtime are beta dependencies. The implementation begins
  with focused bundle, public-API, and real-`WKWebView` lifecycle evidence. If
  the pinned public API cannot satisfy the required rail behavior, or if the
  production graph ships React/ReactDOM or requires network assets, work stops
  for a specification revision; it does not patch private DOM or silently
  substitute a different rail.
- Session restore recreates live Git data from captured intent. It never treats
  an opaque file action ID or rendered document as repository truth.

## Pane Ownership And Identity

Each live Changes pane owns a pane-local runtime model:

```text
ChangesPaneRuntimeModel
  paneContentID
  capturedContext
  sourceMode
  selectedFile
  fileRailState
  requestID
  documentGeneration
  statusSnapshot
  diffSnapshot
  pendingOperations
  refreshState
  inlineFailure
```

Stable pane identity is the pane content ID plus captured repository identity.
`selectedFile`, source mode, display preferences, and renderer hints are mutable
pane state, not separate pane identities.

Creation and retargeting rules:

- Creating a Changes pane requires a resolved local repository and captures its
  canonical root and repository ID.
- Opening Changes with no file target focuses the most recently active live
  Changes pane for the same repo in the source workspace tab. It preserves that
  pane's current source mode and selected file.
- Opening a changed file uses that same deterministic pane choice, updates its
  selected file, and focuses the file in the renderer. It does not mutate the
  pane's captured repo.
- If session restore or a future explicit duplication flow produces multiple
  panes for one repo, `git.open_changes` prefers the currently focused matching
  pane, then the most recently active matching pane. It does not merge or close
  the others.
- Later local or SSH terminal focus changes do not reload or retarget the pane.
- Pane requests, results, renderer intents, and mutations must match the pane
  content ID, canonical captured repo, current request ID, and current document
  generation.
- Closing the pane cancels acquisition and mutation-result delivery, removes
  its opaque file-action lookup, and releases its renderer through the shipped
  lifecycle path.

`ChangesPaneContext.hasSameStableIdentity` must stop treating source-pane
provenance, selected file, source mode, display mode, file-rail state, or
renderer hints as captured identity for `git.open_changes` reuse. Default reuse
is keyed by canonical repository identity and source workspace tab. Each actual
pane content ID still owns an independent runtime and restore record.

## Persisted Intent

Persist only reconstructible pane intent:

```text
ChangesPaneContext
  repoRoot
  repositoryID
  sourceWorkspaceID
  sourceWorkspaceTabID
  sourcePaneContentID
  openedFromPanelMode
  selectedFile
  diffMode
  displayMode = unified
  fileRailState
  rendererRestoreState
```

`ChangesPaneDiffMode` keeps `workingTreeCombined` and gains `workingTree` and
`staged`; their user-facing labels are Combined, Unstaged, and Staged.
Existing combined and unified values remain decode-compatible.

File-rail state includes collapsed state and filter text. Directory expansion,
tree focus, and scroll position are best-effort renderer hints rather than
repository truth. Opaque action IDs, status snapshots, diff documents, pending
operations, and request generations are runtime-only.

On restore:

- Reopen the captured repo and begin a fresh status/diff request.
- Preserve the selected file only if it remains a valid repository-relative
  path in the refreshed result.
- Restore unified display, source mode, file-rail state, and valid renderer
  hints.
- If the repo is missing or is no longer a Git repository, keep the pane open in
  a captured unavailable state with Retry and clear diagnostics.

## Changes Pane Surface

The Changes pane keeps a small SwiftUI shell around one reusable AppKit-hosted
WebKit renderer. The file rail itself is web-rendered with vanilla
`@pierre/trees`; it is not a SwiftUI file list:

```text
Changes pane
  SwiftUI toolbar
    captured repo identity
    combined / unstaged / staged mode
    refresh
    file-rail toggle
  one AppKit-hosted WebKit surface
    Svelte layout
      collapsible @pierre/trees file rail
      existing @pierre/diffs renderer
  SwiftUI status and feedback strip
```

Toolbar rules:

- The repo label comes from the captured repo, never the current Git sidebar.
- Combined is the default source mode.
- Mode changes cancel the prior acquisition, increment generation, keep the
  renderer runtime, and request the new source.
- Manual Refresh always acts on the captured repo and active mode.
- No split toggle, watcher state, branch picker, stash, history, PR, or commit
  controls appear in `.05`.

File-rail rules:

- The Svelte surface owns one `FileTree` instance for the renderer lifetime. It
  updates paths and Git-status presentation through the public vanilla API and
  calls `cleanUp()` when the renderer is released. Refresh does not recreate the
  WebView.
- The rail groups paths once even when combined mode has both staged and
  unstaged render lanes for a partially staged file. Swift performs this
  aggregation before delivery.
- Trees receives canonical repository-relative paths only. It never receives
  the captured absolute repository root. A path returned by a Trees callback is
  presentation identity and must resolve against the current Swift-owned snapshot
  before selection or an action proceeds.
- Rows show path, status, additions/deletions, and staged/unstaged/partial state
  derived from Swift-owned snapshots. Trees' built-in Git status is presentation
  only; partial, conflicted, pending, stale, fallback, counts, and action
  availability come from the Swift-owned row model and documented composition
  or row decoration APIs.
- Selecting a row updates durable `selectedFile` and focuses/expands the matching
  Pierre renderer item without filtering the authoritative document down to one
  file. Swift-selected-file updates drive Trees focus/scroll and Pierre focus;
  Trees selection emits a typed intent that Swift validates before updating
  pane state.
- The pane remains single-selection even though Trees can represent multiple
  selected paths. Only one validated file path becomes `selectedFile`.
- Programmatic synchronization is origin-tagged so a Swift selection update,
  Trees focus/scroll, and Pierre focus do not echo into an intent loop.
- Trees search filters the rail only. Search changes update validated pane-local
  filter state; they do not mutate Git state or discard the full renderer
  document.
- File stage/unstage controls are available only when the current status and
  pending-operation state allow them. Interactive actions use Trees'
  context-menu/action lane, while non-interactive counts and state use row
  decoration. The Svelte adapter resolves an opaque Swift-owned file-action ID
  and emits the existing typed bridge authority; it cannot supply a repo,
  pathspec, or Git command.
- Conflicted rows remain visible and file actions follow existing resolved-file
  mutation semantics.
- Rename, move, drag/drop, and filesystem mutation features remain disabled.
- Styling uses documented host CSS variables and theming APIs. The implementation
  must not query or patch private Trees Shadow DOM to add Git state or actions.
- The Svelte adapter owns and tears down any Svelte content mounted into Trees
  composition slots before replacing the model or calling `cleanUp()`.

Renderer rules:

- The web renderer owns the Trees rail presentation, tree search and expansion,
  unified diff layout, file/hunk expansion, scrolling, selection, copy, find,
  highlighting, and bounded fallback presentation.
- Keyboard focus may move between Trees and Pierre without escaping the current
  pane. Previous/next-file actions update native selection, then synchronize
  both web components through public APIs.
- Previous/next-hunk navigation remains available through the structured source
  index. No hunk Stage, Unstage, Discard, or Comment action is enabled or
  rendered in `.05`.

Required visible states:

- first load;
- ready with changes;
- clean or no changes for the selected source mode;
- background/manual refresh with last safe content retained;
- file mutation pending;
- captured repo missing or no longer a repository;
- Git/diff acquisition failure with retry;
- renderer degraded state from `.04`;
- binary, generated, large, long-line, conflict, mode-only, submodule, and
  parse-failed fallback states.

## Diff Source And Acquisition

Working-tree truth is acquired as two lanes:

```text
staged lane
  HEAD -> index

unstaged lane
  index -> working tree
  plus bounded native treatment for untracked files
```

Source modes:

| Mode | Content |
| --- | --- |
| Combined | Staged and unstaged lanes grouped by repository-relative file path. |
| Unstaged | Index-to-working-tree changes and eligible untracked metadata/content. |
| Staged | HEAD-to-index changes. |

Combined mode must not merge staged and unstaged hunks into one `DiffFile`.
Their base states and line coordinates differ. The native snapshot groups
lane-specific render items under one file-rail path while retaining distinct
render IDs and lane identity.

Git reads use explicit repo scope and machine-oriented output:

- disable color, external diff tools, and textconv;
- retain normal unified context;
- preserve extended patch headers, old/new paths, modes, blob IDs, rename/copy
  metadata, and no-newline markers;
- use separate cached and working-tree commands rather than inferring lane from
  rendered line kinds;
- handle an unborn repository through an explicit empty-tree base;
- keep reads cancellable, output-bounded, and identity-checked.

The native parser produces renderer values plus an internal action lookup:

```text
ChangesDiffSnapshot
  repoRoot
  sourceMode
  sourceKey
  requestID
  generation
  statusIdentity
  files
  fileRailItems
  opaqueFileActionsByID

ChangesFileRailItem
  path
  status
  stagedState
  additions
  deletions
  isConflicted
  isPending
  fallbackState
  stageActionID
  unstageActionID

OpaqueFileAction
  repoRoot
  paneContentID
  documentID
  generation
  path
  relatedPaths
  status
  eligibility
```

Exact Swift type names may adapt to local conventions. The required invariant is
that WebKit receives no Git mutation authority and cannot choose a repo,
pathspec, operation, or generation through an untrusted payload.

`ChangesFileRailItem.path` is the canonical repository-relative public identity
required by Trees. Action IDs remain opaque and generation-scoped. Svelte may
map a validated path to its current row and opaque action ID for presentation,
but native repeats the pane, repo, generation, path, and eligibility checks
before dispatch.

Stable renderer file IDs are opaque and unique within a document generation.
Opaque file-action IDs map back to Swift-owned action records and are never
derived into Git authority by the web renderer.

## Diff Classification And File Action Eligibility

The shipped `.04` render budgets and fallbacks remain authoritative. `.05` adds
Git action eligibility:

| Case | Render behavior | File behavior |
| --- | --- | --- |
| Normal tracked text | Structured diff with navigable hunks | Available by status |
| Partially staged file | Separate staged and unstaged lane items | Stage/unstage by current state |
| Untracked file | Bounded new-file content or metadata fallback | Stage available |
| Binary | Metadata only | Stage/unstage when status permits |
| Generated or large | Existing collapsed/bounded behavior | Stage/unstage when status permits |
| Truncated or parse-failed | Explicit fallback | Stage/unstage when status permits |
| Rename/copy | Preserve old and new paths | Use validated related paths |
| Delete | Structured or fallback | Stage/unstage when status permits |
| Conflict/unmerged | Conflict metadata/fallback | Stage only through existing resolved-file semantics |
| Mode-only or submodule | Metadata | Only when existing file mutation semantics are safe |

## File Mutations

Changes-pane file actions reuse the current service semantics but use a
pane-scoped action context:

```text
ChangesPaneActionContext
  paneContentID
  capturedRepoRoot
  documentID
  generation
  selectedFile
```

Rules:

- The captured repo is resolved from the live Changes pane model, not from the
  follow-mode Git sidebar and not from button payload.
- File paths must come from the current native status/diff snapshot and retain
  literal pathspec validation, including related rename paths.
- Stage and unstage run through the existing per-repo queue.
- Pending state disables the affected file controls.
- Success refreshes status plus all lanes needed by the active mode.
- Failure preserves the last safe content, shows pane/file feedback, and records
  a bounded activity event.
- If the selected path disappears after success, select the next surviving row
  at the same position, otherwise the previous row, otherwise no file.

Changes-pane actions use stable action-registry descriptors distinct enough to
retain pane scope. They may reuse service implementations, but they must not
silently fall back to the Git sidebar's followed repo.

## Hunk Mutation Exclusion

Hunks remain structured renderer and navigation units only. `.05` defines no
hunk mutation intent, capability, opaque action ID, patch provenance lookup,
freshness fingerprint, `git apply` workflow, stale-hunk state, or hunk-specific
pending feedback. File mutation continues through validated repository-relative
paths and the existing per-repository queue.

## Refresh And Reconciliation

`.05` refresh triggers are deliberately narrow:

- first pane load;
- pane restore;
- source-mode change;
- explicit pane Refresh;
- successful file stage/unstage.

No filesystem watcher or timer is added.

Each request carries:

```text
paneContentID
capturedRepoRoot
requestID
documentID
documentGeneration
sourceMode
operationID when mutation-triggered
```

Rules:

- A newer request cancels or supersedes older acquisition and renderer delivery.
- Results apply only to the same live pane, captured repo, request, source mode,
  and current generation.
- App focus changes do not invalidate a captured-pane request.
- Subsequent refreshes retain the last safe document while marking affected
  controls unavailable and showing compact progress.
- Successful reconciliation preserves selected file, rail filter/collapse, and
  valid renderer hints by repository-relative path and stable current IDs.
- Reconciliation updates the existing Trees instance through public path and
  status APIs, then restores validated selection/focus before synchronizing the
  Pierre renderer. It does not rebuild the WebView or patch Trees DOM.
- Removed paths lose selection and stale restore entries.
- A mode change may preserve selected file when that path exists in the new
  mode; otherwise it follows the deterministic neighboring-row rule.

## Action And Intent Routing

All SwiftUI toolbar controls, native menu and keybinding entrypoints,
command-palette actions, Trees selection and row-action intents, and Pierre
renderer intents route through stable action authority.

Required action families:

- pane refresh;
- select file;
- select combined/unstaged/staged mode;
- toggle file rail;
- stage/unstage selected file;
- previous/next file and hunk navigation.

The exact action IDs should follow the existing `git.*` naming convention and
make captured Changes-pane scope explicit where reuse of a sidebar action would
be ambiguous.

The production `DiffRendererIntentConsuming` adapter:

- accepts only current bridge identity;
- resolves the pane model from `identity.paneID`;
- maps a Trees-selected repository-relative path only when it exists in the
  current Swift-owned file-rail snapshot;
- maps a Trees row action through the current opaque Swift-owned action ID rather
  than trusting a renderer-supplied repo or pathspec;
- maps navigation/copy to the pane/renderer model;
- leaves discard and comment intents unavailable;
- never trusts renderer-provided repository or Git mutation data.

## Errors And Diagnostics

Primary feedback is local to the affected Changes pane or file.

Required stable failure classes include:

- captured repo missing or no longer a repository;
- diff command unavailable, failed, timed out, cancelled, or output-bounded;
- diff parse failed or fallback required;
- selected file no longer present;
- file action unavailable;
- operation busy or superseded;
- renderer unavailable or degraded;
- Trees rail unavailable or failed to update.

A Trees mount or update failure degrades only the file rail. The pane retains
its SwiftUI toolbar/status shell and last safe Pierre diff, reports a bounded
stable diagnostic, and keeps Swift-routed previous/next-file actions available.
It does not fall back to private Shadow DOM repair.

User-triggered acquisition and mutation failures append Git-scoped activity
events. Background cancellation may remain a runtime trace.

Trace and activity metadata may include pane content ID, repository identity,
source mode, request/document/generation IDs, operation family, lane, size
class, duration, result, and stable diagnostic code. It must not include source
text, absolute repo paths, raw Git output, selection text, environment values,
or unbounded filenames.

## Testing And Verification

### Pure Contracts And Parsers

- Combined/unstaged/staged mode Codable compatibility.
- Mutable selected-file and file-rail state versus stable captured identity.
- Unified display persistence.
- Staged and unstaged diff parsing with context, no-newline markers, renames,
  deletes, additions, mode changes, binaries, conflicts, and malformed input.
- Lane-specific render IDs and duplicate-looking hunks.
- Typed file-rail rows, canonical repository-relative path validation, opaque
  file action IDs, and stale tree-event rejection.

### Real Repository Service Evidence

Use real temporary repositories for:

- combined status with staged, unstaged, untracked, and partially staged files;
- file stage and unstage from captured-pane context;
- queue ordering with file operations in one repo;
- independent mutations in different repos;
- rename, deletion, untracked, binary, conflict, mode-only, submodule, unborn
  repo, and linked-worktree behavior;
- refresh of status and active lanes after completion.

Mocks and fixtures are appropriate for parser/error boundaries, not as the sole
proof of Git mutation behavior.

### Runtime And Pane Evidence

- Creation captures repo root and later terminal focus does not retarget.
- File-targeted open uses the deterministic same-repo pane choice and updates
  selected file.
- Restored panes reacquire Git truth and keep unavailable repos open.
- Three source modes request the correct lanes.
- Selected file, rail state, and valid renderer hints survive refresh.
- Newer acquisition generations cancel and reject superseded results.
- File operations resolve the captured repo rather than the followed sidebar
  repo.
- Success refreshes status and the active document.
- Pane close cancels work and clears opaque action lookup/runtime ownership.

### Renderer And Hosted Evidence

- The pinned vanilla Trees entry mounts beside Pierre, accepts grouped
  repository-relative paths and Swift-supplied Git-status presentation, and
  cleans up with the renderer runtime.
- Swift snapshot refresh updates paths and status without recreating the
  pane-keyed WebView.
- Tree selection updates the current pane-selected file and scrolls/focuses
  the matching Pierre item; Swift selection and previous/next-file actions
  synchronize both components.
- Programmatic and user-originated selection changes do not create feedback
  loops.
- Tree search filters only the rail, preserves the authoritative diff document,
  and restores validated filter state.
- Partial, conflicted, pending, stale, fallback, counts, and file-action states
  come from the Swift-owned row model rather than Trees inference.
- Rename, move, drag/drop, and filesystem mutation remain unavailable, and no
  test or production code reaches into private Trees Shadow DOM.
- Real `WKWebView` evidence covers Trees Shadow DOM styling, keyboard focus
  transfer, selection callbacks, repeated updates, teardown, and recovery.
- Combined mode preserves distinct lane identity for partially staged files.
- Hunks expose navigation and expansion but no mutation action.
- Renderer intents reach the correct live pane/document generation.
- Discard and comment capabilities remain disabled.
- File selection focuses the correct renderer item.
- Refresh replaces the document generation without recreating the pane-keyed
  WebView.
- Existing progress, fallback, focus, selection, copy, find, recovery, and
  teardown behavior remains intact.
- Production bundle inspection proves the exact `@pierre/trees` version,
  Apache license and notice, allowlisted emitted assets, and Preact dependency
  graph, with no React entry-point import or external runtime fetch.

### Verification Boundary

Implementation verification should include:

```sh
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapDiffRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/DiffRendererHostedAppTests
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
```

The implementation plan must reconcile exact Xcode selectors with current
target membership. All Swift/Xcode commands follow repository policy: shared
DerivedData, serial testing, and code coverage disabled.

Automated verification is agent-owned. Manual visual, interaction, keyboard,
scrolling, and focus acceptance remains user-owned and is not claimed by this
specification.

## Catalog Evidence Map

| Catalog criterion | Required evidence |
| --- | --- |
| Changes pane captures repo root at creation. | Pane/context tests, session restore tests, and runtime traces tied to captured repo identity. |
| Focusing another terminal does not retarget the pane. | Runtime test with two local repos plus SSH/non-terminal focus changes while the pane retains and refreshes only its captured repo. |
| Unified and split modes work if included. | Unified is the only included display mode; renderer and persistence tests prove it while split controls remain absent. |
| File-level stage/unstage updates status after completion. | Real-repo file mutation tests, the shared per-repo queue, targeted status/diff refresh, and hosted intent-to-native evidence. |

## Reference Lessons Applied

- Git's HEAD-to-index and index-to-working-tree distinction is authoritative.
  Presentation groups the lanes without treating rendered line kinds as Git
  mutation authority.
- Muxy reinforces separate cached/working-tree reads, literal path validation,
  related rename paths, and linked-worktree-aware repository handling.
- cmux and Pierre remain presentation/lifecycle references only. Vanilla
  `@pierre/trees` owns file-tree rendering and `@pierre/diffs` owns structured
  diff rendering; neither owns Git correctness, status truth, or patch
  authority.
- Warp's broader branch review modes and t3code review workflows remain outside
  this captured working-tree task. macterm and Ghostty add no closer Git staging
  model.

## Completion Boundary

`git-changes.05` is complete when a captured local Changes pane loads live
combined/unstaged/staged unified diffs through the shipped renderer, presents a
vanilla Trees file rail beside Pierre inside the same WebKit surface, preserves
selected-file and restore intent, does not retarget on focus changes, performs
file stage/unstage through the native per-repo queue, refreshes status and diff
state after completion, and retains structured hunk rendering and navigation
without exposing hunk mutation.

Completion must not claim split rendering, discard, line staging, watcher
coordination, hunk mutation, stale-hunk validation, history/stash/branch/PR
workflows, composer chips, remote Git, or large-repository hardening.
