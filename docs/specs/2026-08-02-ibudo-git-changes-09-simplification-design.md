# Ibudo Git Changes 09 Simplification Design

Date: 2026-08-02

Task: `git-changes.09: GitHub PR Workflows` implementation simplification

## Status

The `.09` feature is implemented on `feat/github-pull-request-workflows`. A
spec-bounded review found that the feature's core complexity is justified, but
several implementation surfaces duplicate production authority, exist only for
tests, or sit outside `.09` scope.

This specification acknowledges those findings and defines a behavior-preserving
simplification pass. It does not reopen the accepted `.09` product design.

## Authority

The product and behavior authority remains:

- `docs/specs/2026-06-02-ibudo-task-catalog.md`, specifically
  `git-changes.09`; and
- `docs/specs/2026-07-30-ibudo-git-changes-09-design.md`.

When this specification conflicts with either source, the catalog and original
`.09` design win. Current implementation structure is evidence, not product
authority.

## Goal

Reduce unnecessary `.09` implementation and test machinery without changing:

- GitHub repository or authentication resolution;
- PR list, current-branch PR, Create, Open, Checkout, Close, or Merge behavior;
- exact repository, PR, branch, head, base, queue, or context-generation
  authority;
- explicit confirmation, operation ownership, reconciliation, cleanup, cache,
  privacy, or lifecycle guarantees;
- visible Git-panel, modal, command-palette, browser, Activity, or diagnostic
  behavior; or
- any public action ID, persisted payload, configuration key, or SQLite schema.

The result should have one production owner for each runtime responsibility and
tests that exercise real production paths.

## Confirmed Simplification Scope

### 1. Replace The Mutable Workflow-Hook Bridge

Current state:

- `GitHubWorkflowCoordinator.WorkflowHooks` contains fourteen independently
  mutable closures with permissive default implementations.
- `GitHubProductionWorkflowCoordinator` creates those closures after runtime
  construction.
- `WorkflowHooks.Route` lists thirteen routes and omits
  `invalidateCreateSubmission`.
- the production-wiring test checks a manually populated `installedRoutes` set,
  not the actual closure wiring.

Required change:

- replace the per-route mutable hook bag with one required workflow execution
  boundary;
- make every supported presentation, submission, confirmation, mutation, and
  termination operation a required member of that boundary;
- provide no silent production defaults for required operations;
- remove `WorkflowHooks.Route`, `installedRoutes`,
  `installedWorkflowRoutesForTesting`, and the manual completeness assertion;
- make a missing production executor fail as an explicit runtime-composition
  error rather than degrading individual routes to unrelated no-op or
  unavailable closures;
- preserve `terminatePresentations() async -> Bool` and
  `cancelActiveMutations()` as separate required executor operations; and
- preserve deterministic lifecycle timing seams, but expose them through one
  explicit injected lifecycle/test seam rather than mutable production fields
  distributed across the coordinator.

Use one bind-once executor reference with a compile-time-complete interface:

1. create the unbound executor reference during runtime composition;
2. construct `IbudoRuntime` and `GitHubWorkflowCoordinator` with that reference;
3. create and bind the production executor exactly once; and
4. publish `foundation.runtimeReference.runtime` only after binding succeeds.

Missing or repeated binding is a runtime-composition error. The executor
reference has no per-method defaults and no parallel route inventory.

Keep `GitHubWorkflowCoordinator` and `GitHubProductionWorkflowCoordinator` as
separate ownership types. The latter implements the required executor boundary
and retains modal presentation, command submission, and local queue adapters.
The former retains action authority, target capture, confirmation orchestration,
projection refresh, Activity, and termination sequencing. Modal UI ownership
remains in `GitHubModalCoordinator`; GitHub service policy, persistence, and
local Git queue ownership remain in their existing modules.

Direct coordinator tests inject a complete executor during construction.
Runtime integration tests use a pre-publication executor factory or override;
they do not replace production execution after runtime publication. Focused
composition tests cover successful production binding, duplicate-binding
rejection, missing-binding refusal, and injected-executor runtime construction.

Termination ordering remains:

1. await `terminatePresentations()` and its started-mutation persistence;
2. if it returns `false`, abandon termination, reopen dispatch, and do not cancel
   active mutations; and
3. only after it returns `true`, clear presentation authority, call
   `cancelActiveMutations()`, and await active mutation completion.

A presentation-persistence failure must neither cancel active mutations nor
leave the workflow coordinator terminating.

### 2. Remove The Repository Store's Shadow Target Registry

Current state:

- `GitHubRepositoryStore` creates opaque target IDs for accepted current and
  list projections.
- its `targetIDs(for:)` and `pullRequest(forTargetID:)` APIs have no production
  consumers.
- `GitHubWorkflowCoordinator` independently creates and owns the opaque target
  mapping used by action dispatch and authorization.

Required change:

- retain `GitHubWorkflowCoordinator` as the single runtime owner of opaque
  action targets;
- remove the store's `TargetIDGenerator`, target slice/value types, target map,
  target replacement/removal logic, and public target lookup APIs;
- remove tests whose only purpose is to exercise the store-only target map; and
- retain store tests for binding epochs, projection generations, cache/runtime
  source, filter identity, stale-result rejection, and repository separation.

Removing the shadow registry must not weaken opaque action identity or stale
target rejection. Those guarantees remain verified through the production
workflow coordinator.

### 3. Remove The Superseded Confirmation Family

Current state:

- `GitHubConfirmationKind`, `GitHubConfirmationBinding`, and the value-type
  `GitHubConfirmationAuthority` have no production caller.
- Checkout, Close, and Merge use `GitHubMutationConfirmationBinding` and
  `GitHubMutationConfirmationAuthority`, which carry the richer exact
  presentation and cleanup authority required by the `.09` design.

Required change:

- delete the unused confirmation kind, binding, authority, and their dedicated
  tests;
- retain shared `GitHubConfirmationID` and `GitHubConfirmationDecision` types;
- retain `GitHubMergeAuthorizationBinding` while it remains part of the live
  merge confirmation path; and
- retain service and runtime tests for one-use, mismatched, missing, replayed,
  stale-head, stale-context, queue-authority, and cleanup bindings.

There must be one confirmation authority used by production mutation services.

### 4. Remove Synthetic Panel Observation

Current state:

- `GitHubPanelObservation` models opened, focused, and retargeted events.
- `GitHubRepositoryStore.observePanel` ignores the event and only calls `bind`.
- production does not call this API; tests manufacture calls to it to assert
  that no network request occurs.

Required change:

- delete `GitHubPanelObservation` and `observePanel`;
- delete or replace tests that invoke the synthetic API;
- verify panel/window construction and focus through
  `nativeWorkspaceTabGitPanelState` with an injected GitHub command-runner probe
  that records zero calls;
- verify repository retarget through `IbudoRuntime.reconcileGitFocusedRepoRuntime`
  and `GitHubWorkflowCoordinator.captureLocalContext`; SQLite cache restoration
  is allowed, but the GitHub command-runner records zero calls;
- use explicit Sync as the positive control that does call the injected GitHub
  runner; and
- remove `GitHubRepositoryAccessState` if a final reference check confirms it
  remains unused after the other simplifications.

Tests must not create a production API solely to prove that the API does
nothing.

### 5. Keep Generic Git-Watch Changes Outside `.09`

The current working tree changes:

- `Ibudo/Git/GitRefreshCoordinator.swift`;
- `IbudoTests/GitRefreshCoordinatorTests+WatchLifecycle.swift`; and
- `IbudoTests/RuntimeLaunchBootstrapGitRefreshRuntimeTests+Diagnostics.swift`.

They alter generic local Git watcher failure and root-change catch-up behavior.
They are not required by the `.09` catalog entry or original design.

Required boundary:

- the `.09` simplification must not modify, absorb, stage, revert, or claim
  these user-owned working-tree changes;
- before any implementation edit, record the output of:

  ```text
  git status --short -- Ibudo/Git/GitRefreshCoordinator.swift IbudoTests/GitRefreshCoordinatorTests+WatchLifecycle.swift IbudoTests/RuntimeLaunchBootstrapGitRefreshRuntimeTests+Diagnostics.swift
  git diff --binary HEAD -- Ibudo/Git/GitRefreshCoordinator.swift IbudoTests/GitRefreshCoordinatorTests+WatchLifecycle.swift IbudoTests/RuntimeLaunchBootstrapGitRefreshRuntimeTests+Diagnostics.swift | shasum -a 256
  ```

- at closeout, recompute the scoped status and binary-diff checksum and require
  byte-for-byte equality with the recorded baseline;
- any watcher behavior change requires its own reproduced problem statement,
  scope, verification, and delivery decision; and
- `.09` tests must not be weakened or expanded to justify unrelated watcher
  semantics.

## Explicitly Retained Complexity

The following are required by the original `.09` design and are not targets for
simplification merely because they are large:

- bounded, cancellable, non-interactive `gh` command execution;
- exact host and `owner/name` repository identity and authentication state;
- typed PR, check, live-head, merge-authority, queue, and cleanup contracts;
- independent last-known-good current/list projections;
- SQLite TTL cache loading and saving;
- repository, branch, HEAD, filter, and context-generation stale-result
  rejection;
- explicit Create publish policy and post-push live-head validation;
- final Checkout, Close, and Merge authorization;
- authoritative applied/not-applied/unresolved reconciliation after every
  reported started-mutation outcome;
- durable unresolved-operation exclusion and restoration;
- per-repository GitHub mutation ownership and local `GitOperationQueue`
  serialization where required;
- optional, ordered, non-force cleanup after an applied immediate merge;
- native modal lifecycle and termination cleanup;
- browser destination routing, Activity recording, and privacy-safe tracing;
  and
- the Core, Services, Storage, Commands, app runtime, and AppShell module
  boundaries required by the original design.

The behavior-preserving extraction of file-tree presentation helpers from
`RuntimeLaunchBootstrap.swift` is also retained. It is a cohesive file-length
split and does not add `.09` behavior or authority.

## Implementation Order

Use small, independently verifiable steps:

1. remove the store-only target registry and its tests;
2. remove the superseded confirmation family and its tests;
3. remove synthetic panel observation and add real-path no-network evidence;
4. replace the workflow-hook bridge with the required execution boundary; and
5. run focused and closeout verification without touching the unrelated
   working-tree files.

Each step must leave the branch buildable and preserve the last stable runtime
behavior. Do not combine unrelated cleanup into these steps.

## Verification

Focused verification must prove:

- the project compiles without the removed store target and confirmation APIs;
- action targets remain opaque, exact, and stale-safe through the workflow
  coordinator;
- Checkout, Close, and Merge confirmations remain one-use and bound to all
  required live authority;
- every production workflow operation is required by the executor boundary and
  reaches the existing production implementation;
- create-form invalidation is covered explicitly rather than inferred from a
  route inventory;
- actual panel open, focus, and retarget start no GitHub network request;
- explicit Sync is the positive control that starts the expected GitHub reads;
- explicit Sync and mutations still start only their specified reads and
  refreshes;
- cache, restoration, unresolved exclusion, modal termination, Activity, and
  trace privacy behavior remains unchanged; and
- the three pre-existing Git-watch working-tree files have identical diffs
  before and after the simplification.

Before implementation, reproduce and record the focused and aggregate baseline.
Run the owning SwiftPM and Xcode selectors first. These focused selectors, the
complete SwiftPM suite, build, lint, and diff check must pass.

Closeout also attempts and records:

- `just swiftpm-test`;
- `just unit-test`;
- `just component-test`;
- `just integration-test`;
- `just build-debug-app`;
- `swiftlint lint --no-cache --only-rule file_length`; and
- `git diff --check`.

`just unit-test`, `just component-test`, and `just integration-test` must pass
unless a failure was reproduced and recorded in the pre-edit baseline and the
closeout failure is demonstrably identical. Any new, changed, or newly passing
then regressing result blocks completion. This exception does not authorize
edits outside this specification.

All Xcode tests continue to use `-enableCodeCoverage NO` through the maintained
recipes and shared DerivedData path.

## Done Boundary

The simplification is complete when:

```text
One compile-time-complete production execution boundary replaces the mutable per-route hook bag.
GitHubWorkflowCoordinator is the only owner of opaque action targets.
Production mutation services use one confirmation contract and authority family.
No synthetic panel-observation or unused repository-access contract remains.
The actual panel lifecycle proves that it performs no implicit GitHub read.
All original .09 behavior, authority, persistence, privacy, and lifecycle guarantees remain intact.
The unrelated Git-watch working-tree changes remain untouched and outside the delivered scope.
Required green checks pass, aggregate results match or improve on the recorded baseline, and no new file-length error exists.
```

This task does not authorize new GitHub behavior, UI redesign, provider
abstraction, schema changes, general Git synchronization, or cleanup beyond the
confirmed duplicate and inert surfaces above.
