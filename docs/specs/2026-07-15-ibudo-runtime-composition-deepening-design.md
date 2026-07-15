# Ibudo Runtime Composition Deepening Design

Date: 2026-07-15

Status: Draft for review.

## Purpose

This document defines a standalone production-maintenance change that deepens
Ibudo's runtime composition modules without changing observable behavior.

The work follows the existing native module contract, central action registry,
startup flow, and testing strategy. It does not add a task to the catalog,
reopen `app-shell.03`, or implement `hardening.01`.

## Goal

Reduce selected high-signal production lint debt by moving oversized runtime
composition and implicit production interfaces behind cohesive, state-owning
modules while leaving the stabilized tests unchanged as the regression oracle.

The change should improve locality and reduce the amount of feature knowledge
owned by `RuntimeLaunchBootstrap` and `IbudoRuntime`. Passing lint is evidence
of the structural improvement, not a reason to introduce shallow modules or
change behavior.

## Current Evidence

The current lint baseline contains 524 violations: 334 in production sources
and 190 in `IbudoTests`. It contains 164 errors: 79 in production and 85 in
tests. Therefore neither whole-repository lint nor all-production lint can be
the acceptance target for this focused maintenance task.

The highest-signal production findings are:

- `RuntimeLaunchBootstrap.swift` contains 7,953 lines and 36 violations,
  including 10 errors.
- `RuntimeLaunchBootstrap.runtime(...)` spans 1,978 lines and has cyclomatic
  complexity 115.
- The `RuntimeLaunchBootstrap` type spans 3,892 lines.
- The `IbudoRuntime` type spans 3,039 lines.
- Focus restoration repeatedly returns a four-value tuple.
- Git panel content construction returns a ten-value tuple.
- File preview reattachment broadly removes every notification registration
  for the observer.
- `FileSearchRuntimeStore.enqueueRebuild(...)` spans 313 lines with complexity
  21 while coordinating cancellation, storage gates, tracing, activity, and
  model state.

## Scope

### Runtime composition

- Keep `RuntimeLaunchBootstrap.runtime(...)` as the stable caller and test
  facade.
- Move terminal, files, Git, browser, restore, action, persistence, local
  control, and focus composition behind feature-owned modules.
- Keep launch sequencing central and explicit.
- Move the `IbudoRuntime` implementation out of
  `RuntimeLaunchBootstrap.swift` and delegate cohesive behavior to modules that
  own their state.
- Deepen existing bootstrap modules where they already own the responsibility
  instead of adding pass-through modules.

### Related high-signal production findings

- Replace focus restoration tuples with one named private result.
- Replace Git panel content tuples with one named private projection.
- Scope file-preview notification detachment to the exact registration.
- Separate file-search rebuild execution from `FileSearchRuntimeStore` without
  changing its externally observable state transitions.

## Non-goals

- No product behavior changes.
- No startup readiness, recovery, warning, or diagnostics features from
  `hardening.01`.
- No complete implementation of ADR 21's `StartupCoordinator`.
- No replacement of `RuntimeLaunchBootstrap.runtime(...)` with a new external
  interface.
- No subsystem-specific action registries.
- No new Swift targets solely to satisfy lint.
- No broad access-control widening to permit cross-file extensions.
- No mechanical file splitting that leaves the same oversized implementation
  behind a new name.
- No test cleanup, test lint cleanup, test consolidation, or new tests.
- No `.swiftlint.yml` suppression, exclusion, or threshold changes.
- No attempt to eliminate all production or repository lint violations.
- No changes to cosmetic naming, line-length, closure-formatting,
  `for_where`, optional-data conversion, or test-only `force_try` findings.

## Architecture

```text
RuntimeLaunchBootstrap.runtime(...)
  -> RuntimeLaunchComposition
       -> TerminalRuntimeBootstrap
       -> FilesRuntimeComposition
       -> GitRuntimeComposition
       -> BrowserRuntimeComposition
       -> CommandRoutingLaunchBootstrap
       -> RuntimePersistenceComposition
       -> AppShellRestorer
       -> RuntimeFocusComposition
  -> IbudoRuntime
       -> state-owning runtime modules
```

`RuntimeLaunchBootstrap.runtime(...)` remains the entry point. Its
implementation packages the existing inputs and delegates to
`RuntimeLaunchComposition`. The composition module owns ordering but does not
absorb feature implementation.

The modules in this design are architectural modules: each has an interface
and implementation with one cohesive responsibility. They do not imply a new
Swift target. Feature-neutral implementation should remain in existing targets
when dependency direction permits; app-specific wiring remains in `Ibudo`.

### Module responsibilities

| Module | Responsibility |
| --- | --- |
| `RuntimeLaunchBootstrap` | Stable facade for callers and tests. |
| `RuntimeLaunchComposition` | Order feature assembly and return the finished runtime. |
| `TerminalRuntimeBootstrap` | Construct and bind terminal runtime dependencies before terminal preparation. |
| `FilesRuntimeComposition` | Compose file preview, tree, watching, and search runtime dependencies. |
| `GitRuntimeComposition` | Compose focused-repository, refresh, mutation, and Git-panel dependencies. |
| `BrowserRuntimeComposition` | Compose browser store, pane bridge, restoration, and browser-focus dependencies. |
| `CommandRoutingLaunchBootstrap` | Construct the single action registry, dispatcher, handlers, and observer hooks. |
| `RuntimePersistenceComposition` | Compose session persistence, terminal-exit routing, command runtime, and local-control lifecycle. |
| `AppShellRestorer` | Apply an existing restore plan to the shell and runtime. |
| `RuntimeFocusComposition` | Construct focus coordination and install existing focus hooks in the current order. |
| `IbudoRuntime` | Preserve the stable runtime interface and delegate domain behavior to state-owning runtime modules. |

### Existing responsibilities that remain separate

- `IbudoApp` continues to load configuration, open storage, and build the
  restore plan before runtime composition.
- `SessionRestorePlanner` continues to validate persisted records and produce a
  typed restore plan. It does not apply the plan.
- `AppShellRestorer` applies the plan but does not load configuration, open the
  database, or own overall app startup.
- `ActionRegistry` remains the single source for palette, keymap, menu, and UI
  action dispatch.
- Existing stores, adapters, and runtime registries retain their domain
  behavior unless their current interface demonstrably blocks the extraction.

## Runtime State Ownership

`IbudoRuntime` should not be split into cross-file extensions that require its
private mutable state to become broadly `internal`. Cohesive runtime behavior
should move with the state it mutates.

Expected state-owning responsibilities are:

- workspace and pane runtime;
- file preview, tree, and search runtime;
- Git runtime;
- browser runtime;
- terminal metadata and tool-context runtime;
- session and application lifecycle runtime.

The implementation plan may refine filenames, but it must preserve these
ownership boundaries and may not replace them with pass-through modules.

## Behavior Preservation

### Startup ordering

- Configuration, storage, and restore planning remain before runtime
  composition.
- Runtime creation does not synchronously wait for snippets, Git refreshes,
  indexes, file metadata, or terminal surface mounting.
- Terminal metadata and exit handlers bind before terminals are prepared.
- Deferred services begin at the same point in launch as the baseline.

### Restore

- Valid restore intent is applied while invalid records are dropped
  independently.
- Empty or unusable restore produces a workspace, tab, and local terminal.
- Restored terminals start fresh at the saved cwd and never replay previous
  commands.
- Session persistence remains in restore mode during application and exits that
  mode on every return path.
- Startup-row preservation completes only after restored runtime construction.
- Bonsplit selection, terminal and browser preparation, focus installation, and
  initial reconciliation retain their current order.

### Actions and external effects

- Stable action IDs and action availability remain unchanged.
- The dispatcher continues to revalidate constraints and own confirmations.
- Side-effect flags, post-dispatch observers, mutation observers, and activity
  behavior remain unchanged.
- Views do not gain action ownership.

### Focus and browser behavior

- Browser focus continues to suppress WebView focus while the address field
  owns focus.
- Pending focus realization and terminal focus behavior remain unchanged.
- Focus hooks are installed in the same order and with the same lifetime.

### Concurrency and observability

- Main-actor isolation remains unchanged.
- Closure capture and late-bound provider semantics remain unchanged.
- Local-control providers continue to resolve through the initialized runtime;
  extraction must not evaluate them early.
- Task cancellation, generation checks, and stale-result rejection remain
  unchanged.
- Trace names, attributes, statuses, parent spans, and activity events remain
  byte-for-byte compatible where serialized.

## Test Oracle Contract

The stabilized tests are an independent behavioral oracle for this refactor.

- `IbudoTests/**` and `SwiftPMTests/**` are expected to remain unchanged.
- No new tests are added as part of this maintenance task.
- No assertion, expected value, fixture, timeout, setup behavior, or test
  structure may change to make the refactor pass.
- A test failure is treated as a production regression until production code is
  corrected.
- The only permitted test edit is a compile-only adaptation to an intentionally
  changed production signature.
- The recommended architecture keeps the test-facing facade and helpers stable,
  so the expected number of test-file changes is zero.
- Any proposed signature change that would require widespread test edits is
  outside this design.

## Source Boundary

### Existing production files expected to change

- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/TerminalRuntimeBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
- `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- `IbudoAppShell/Git/GitPanelModels.swift`
- `IbudoAppShell/FilePreview/FilePreviewTextView.swift`

### Expected new production files

```text
Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift
Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift
Ibudo/RuntimeComposition/FilesRuntimeComposition.swift
Ibudo/RuntimeComposition/GitRuntimeComposition.swift
Ibudo/RuntimeComposition/BrowserRuntimeComposition.swift
Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift
Ibudo/RuntimeComposition/RuntimeFocusComposition.swift
Ibudo/RuntimeComposition/AppShellRestorer.swift

Ibudo/Runtime/IbudoRuntime.swift
Ibudo/Runtime/WorkspacePaneRuntimeCoordinator.swift
Ibudo/Runtime/FilesRuntimeCoordinator.swift
Ibudo/Runtime/GitRuntimeCoordinator.swift
Ibudo/Runtime/BrowserRuntimeCoordinator.swift
Ibudo/Runtime/TerminalToolRuntimeCoordinator.swift
Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift

Ibudo/FileSearch/FileSearchRebuildCoordinator.swift
```

These filenames express intended ownership. The implementation plan may merge a
file into an existing deep module when that produces a smaller interface and
better locality. It may not introduce additional pass-through files merely to
meet line thresholds.

### Expected unchanged files

- `Ibudo/IbudoApp.swift`
- `project.yml`, except only if generated membership proves the current
  directory inclusion insufficient
- `.swiftlint.yml`
- `IbudoTests/**`
- `SwiftPMTests/**`

Existing feature stores, registries, bridges, and local-control files are
dependencies, not automatic edit scope. They may change only when their current
interface blocks the approved ownership boundary, and that need must be stated
before the edit.

## Lint Acceptance

The task eliminates these selected production findings:

- `RuntimeLaunchBootstrap.runtime(...)` no longer violates
  `cyclomatic_complexity` or `function_body_length`.
- `RuntimeLaunchBootstrap` and `IbudoRuntime` no longer violate
  `type_body_length`.
- The resulting runtime-composition files do not violate `file_length`.
- The selected focus and Git production tuples no longer violate
  `large_tuple`.
- File preview no longer violates `notification_center_detachment`.
- File-search rebuild execution no longer violates
  `cyclomatic_complexity` or `function_body_length`.

Additional lint rules are outside scope. Acceptance therefore uses the
structured lint report for the selected files and rules, not a zero exit from
whole-repository or all-production lint.

The change must:

- add no SwiftLint disables or configuration exceptions;
- introduce no new violation in a new production file;
- introduce no new rule violation in a modified production file;
- leave unrelated existing production and test lint debt unchanged or reduced.

`just lint` still runs at the final gate to detect regression and record the
remaining inventory. A nonzero result caused only by untouched, out-of-scope
debt does not fail this specification.

## Verification Evidence

Implementation begins only after the current branch passes its established
baseline checks. Each production extraction uses the cheapest focused existing
tests that cover its behavior before continuing.

Final evidence includes:

```text
just unit-test
just component-test
just integration-test
just swiftpm-test
just build-debug-app
just lint
git diff --check
git diff --name-only -- IbudoTests SwiftPMTests
```

Expected final results:

- all test recipes pass;
- the debug app builds;
- whitespace validation passes;
- the test-file diff is empty;
- selected production lint findings are absent;
- remaining lint output contains only unchanged or reduced out-of-scope debt.

## Risks

- Moving late-bound closures may evaluate runtime-dependent providers before
  runtime initialization completes.
- Moving restore code may bypass the cleanup that exits restore mode.
- Moving async scheduling may change observable startup order despite identical
  types and calls.
- Cross-file extraction may tempt unnecessary access-control widening.
- A feature composition module may become another shallow collection of
  pass-through calls.
- Combining independent tuple, observer, file-search, and bootstrap changes in
  one checkpoint would make regressions harder to localize.

The implementation plan must use small, reversible checkpoints and preserve a
known-good state after every focused verification group.

## Related Decisions

- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md`
- `docs/architecture-decisions/05-command-and-action-registry.md`
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md`
- `docs/architecture-decisions/23-testing-strategy.md`

This design implements those decisions without revisiting them.
