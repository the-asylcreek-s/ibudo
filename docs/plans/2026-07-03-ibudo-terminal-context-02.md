# Ibudo Terminal Context 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `terminal-context.02` by adding one resolver-owned terminal context snapshot for terminal-like panes.

**Architecture:** Add resolved snapshot and provider value contracts in `IbudoCore`, then implement the pure precedence resolver in `IbudoPaneRuntime` over existing pane records and app-internal provider slots. Wire app consumers through the resolver so action context, panel context, local-control context reads, file preview chooser cwd, and diagnostics stop duplicating provider-specific cwd logic.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest component/integration tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md` is the source spec and maps to catalog task `terminal-context.02: Resolved Terminal Context Snapshot`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` marks `terminal-context.02` as depending on `terminal.05` and `terminal-context.01`; `docs/specs/2026-06-02-ibudo-task-completion.md` marks both prerequisites complete and `.02` not started.
- Verified: `terminal-context.02` unblocks `.03`, `.04`, `.05`, `git-changes.02`, `file-preview.03`, and `ports.01`; this plan does not implement those downstream tasks.
- Verified: ADR 27 requires context-aware panels to consume resolved terminal context snapshots and defines cwd precedence as nvim plugin context, tmux active pane context, shell context, then requested cwd.
- Verified: ADR 28 keeps local helper endpoint work narrow; this plan only extends existing `context.current` context reads and does not add helper command families.
- Verified: `TerminalPaneContext` lives in `IbudoCore/Terminal/TerminalPaneContracts.swift` and carries `requestedCWD`, `reportedCWD`, and `effectiveCWD`.
- Verified: `SSHTerminalPaneContext` and `RemoteLocation` live in `IbudoCore/SSH/SSHTerminalPaneContracts.swift`; `effectiveRemoteCWD` keeps SSH cwd separate from local cwd.
- Verified: `PaneKind.isTerminalLike` returns true only for `.terminal` and `.sshTerminal`.
- Verified: `WorkspaceTabStore` and `WorkspaceTabRecord` live in `IbudoPaneRuntime`; focused and last-terminal-like pane state already exists in `WorkspaceTabFocusState`.
- Verified: `ActionContextSnapshot`, `PaneActionContext`, and `TerminalLikeActionContext` live in `IbudoCommands/ActionContextSnapshot.swift`.
- Verified: `WorkspaceTabActionContextProjection` currently builds terminal cwd from `pane.terminalContext?.effectiveCWD` and does not populate SSH `remoteCWD`.
- Verified: `LocalControlTargetResolver` currently rebuilds addressed pane cwd from pane records and direct `effectiveCWD` / `effectiveRemoteCWD` reads.
- Verified: `LocalControlEndpoint.contextBody` currently returns context generation, selected workspace, selected tab, and focused pane only.
- Verified: `RuntimeLaunchBootstrap` currently uses `context.lastTerminalLikePane?.localCWD` as the local file chooser initial directory for `file_preview.choose_local_file`.
- Verified: `LocalControlRuntimeIdentity` already owns `contextGeneration`, focus observations, and context mutation recording.
- Verified: `Package.swift` uses folder-based SwiftPM test targets. `project.yml` uses explicit source lists for Xcode test schemes; `WorkspaceTabActionContextTests` is in `IbudoIntegrationTests`, while local-control, file-preview, runtime projection, and runtime trace tests are in `IbudoComponentTests`.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial testing, and `-enableCodeCoverage NO` are preserved.
- Run SwiftPM-focused checks with `swift test --filter <TargetOrSuite>` or `just swiftpm-test`; prefer focused filters while iterating.
- Run Xcode-focused checks with `just focused-test <scheme> <test-selector>`.
- After adding Xcode test files or changing Xcode target membership, update `project.yml` and run `just generate`.
- Do not create persistent build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts if created.

## File / Ownership Map

- Create: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
  Owns resolved snapshot, cwd source, provider kind, provider status, capability, unavailable reason, and bounded tool-context value types.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
  Proves Codable/default behavior, stable raw values, bounded provider details, local/remote separation, and source-compatible defaults.
- Create: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
  Owns pure resolution from terminal-like pane records plus provider snapshots.
- Create: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
  Preferred shape; adapt to existing repo conventions if a smaller store fits. Owns app-internal nvim/tmux provider snapshots, generation, and mutation notifications without external writers.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`
  Proves precedence, fallback, SSH behavior, focus rules, provider mutation generation, and invalid/stale degradation.
- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  Exposes resolved terminal context detail to capable action/panel consumers while preserving existing `localCWD` and `remoteCWD` fields.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
  Proves existing action-context initializers stay source-compatible and resolved context detail is optional.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Routes focused and last-terminal-like action context through the resolver.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires the resolver/provider store into runtime current-context reads, command palette refresh, file preview chooser cwd, and provider mutation invalidation.
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
  Stops rebuilding terminal-like cwd from pane records after target resolution and uses resolver-derived context.
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
  Adds resolved cwd source and unavailable reasons to `context.current` for terminal-like contexts.
- Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
  Proves focused and last-terminal-like cwd are resolver-derived and non-terminal focus does not retarget terminal-like context.
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  Proves runtime projection refreshes when provider/context state changes.
- Test: `IbudoTests/LocalControlEndpointTests.swift`
  Proves `context.current` returns bounded resolved context details and stale provider/context generation is enforced.
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
  Proves the file preview chooser initial directory uses resolver-derived last local terminal cwd.
- Create or modify: `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
  Preferred shape; adapt to existing diagnostics patterns if trace recording fits better in `IbudoDiagnostics`. Owns low-volume runtime trace emission for resolution, selected provider, skipped provider, stale provider, and invalid provider events.
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/RuntimeTraceRedactorSwiftPMTests.swift` or component trace tests
  Proves terminal-context diagnostics include only bounded attributes and never include raw terminal data.
- Generated/config: `project.yml`
  Update only if new Xcode test files are created or target membership changes.
- Documentation closeout after implementation: `docs/specs/2026-07-03-ibudo-terminal-context-02-completion.md` and `docs/specs/2026-06-02-ibudo-task-completion.md`
  Records implementation evidence and links design, plan, and completion artifacts.

## Explicit Non-Goals

- Do not query tmux, parse tmux output, run `tmux`, add tmux palette actions, or add tmux navigation.
- Do not add nvim plugin registration, nvim RPC, nvim file routing, nvim buffer actions, or nvim helper installation.
- Do not add helper config mutation, endpoint command families, public CLI behavior, or helper binaries.
- Do not implement Files sidebar/tree, Git repo resolution, Ports scanning, Composer chips, or file-preview routing beyond existing context reads.
- Do not add remote helper/SFTP context, remote Git, or remote tmux/nvim over SSH.
- Do not add shell prompt parsing, command history capture, scrollback capture, process restore, command replay, or terminal mux ownership.
- Do not persist resolved snapshots. Restore must rebuild resolved context from pane metadata and fresh provider state.
- Do not change action dispatcher validation, confirmation policy, local-control allowlists, or pane-operation ownership.
- Do not change terminal launch-time cwd validation. `TerminalLaunchCWDResolver` remains launch-time only.

## Dangerous Operations

This plan does not require deletion, reset, migration, process shutdown, external service writes, helper installation, filesystem cleanup, or persisted resolved-context storage. If implementation starts requiring any of those operations, stop and replan before changing code. Blocked, refused, or failed context resolution must leave terminal panes, SSH panes, local-control dispatch, and file preview actions usable with existing fallback behavior.

## Task 1: Snapshot And Provider Contracts

**Goal:** `IbudoCore` defines the stable resolved terminal-context contract without changing runtime behavior.

**Files / Ownership:**

- Create: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`

**Contract Delta:**

- Add a `ResolvedTerminalContextSnapshot` value type carrying workspace ID, workspace tab ID, pane content ID, pane kind, resolver time, local cwd, remote cwd, cwd source, provider statuses, tool contexts, capabilities, and unavailable reasons.
- Add cwd source raw values exactly matching the spec:
  - `nvim_plugin`
  - `tmux_active_pane`
  - `shell_reported`
  - `ssh_remote`
  - `requested`
  - `none`
- Add provider status raw values exactly matching the spec:
  - `available`
  - `unavailable`
  - `stale`
  - `invalid`
  - `not_registered`
  - `not_applicable`
- Represent shell, requested cwd, SSH, tmux, and nvim provider details as bounded value types that can expose provider status, tool context, capabilities, and unavailable reasons.
- Keep SSH remote cwd structured through `RemoteLocation`; never model SSH remote cwd as `localCWD`.
- Keep capabilities descriptive. They must not bypass action descriptors, dispatcher validation, confirmation policy, or local-control allowlists.
- Provider detail contracts must not include raw terminal output, command history, file contents, unbounded environment, tokens, credentials, raw helper payloads, or raw RPC payloads.
- Preserve source compatibility for existing contracts by adding new optional/defaulted fields only.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because `ResolvedTerminalContextSnapshot` and provider contract types do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

- Expected passing evidence: new tests prove stable raw values, Codable round trips, default decoding for omitted optional fields, bounded provider details, SSH remote/local separation, and unchanged existing `TerminalPaneContext` / `SSHTerminalPaneContext` behavior.

**Implementation Guidance:**

- Follow existing contract style in `TerminalPaneContracts.swift`, `TerminalMetadataContracts.swift`, and `SSHTerminalPaneContracts.swift`.
- Prefer small enums with explicit raw values for sources, provider kinds, statuses, capabilities, and unavailable reasons.
- Preferred shape; adapt to existing naming if clearer: `TerminalContextProviderKind`, `TerminalContextProviderStatus`, `TerminalContextCWDSource`, `TerminalContextCapability`, `TerminalContextUnavailableReason`, `TerminalToolContextSnapshot`.
- Bound string arrays and displayable details at construction or decoding boundaries.

**Allowed Freedom:**

- Split contracts into multiple files under `IbudoCore/TerminalContext/` if one file becomes hard to scan.
- Add helper initializers for tests if they preserve simple public value semantics.

**Do Not Change:**

- Do not change `TerminalPaneContext.effectiveCWD` or `SSHTerminalPaneContext.effectiveRemoteCWD`.
- Do not add dependencies from `IbudoCore` to app, diagnostics, pane runtime, or terminal runtime modules.

**Replan If:**

- The resolved snapshot cannot be represented without making `IbudoCore` depend on higher-level modules.
- Provider details require raw payloads that violate the spec's bounded diagnostics rule.

## Task 2: Pure Resolver And Provider Slots

**Goal:** `IbudoPaneRuntime` can resolve terminal-like context from pane records and app-internal provider snapshots without app runtime dependencies.

**Files / Ownership:**

- Create: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
- Create: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`

**Contract Delta:**

- Resolve local terminal cwd precedence as nvim provider, tmux provider, shell reported cwd, requested cwd.
- Treat stale, unavailable, invalid, or unregistered higher-precedence providers as skipped and allow lower-precedence fallback.
- Accept local cwd provider candidates only when they are absolute local paths.
- Read shell provider cwd from `TerminalPaneContext.reportedCWD` when present; use `TerminalPaneContext.requestedCWD` only as the requested fallback.
- Resolve SSH terminal panes from `SSHTerminalPaneContext.effectiveRemoteCWD` into `remoteCWD` and `cwdSource = ssh_remote`.
- Never populate `localCWD` for SSH terminal panes.
- Allow tmux and nvim provider slots to contribute tool context and capabilities in tests/internal app APIs without production tmux or nvim external writers.
- Scope tmux and nvim provider snapshots to the owning terminal-like pane.
- Resolve focused and last-focused terminal-like pane snapshots from `WorkspaceTabRecord` focus state.
- Keep non-terminal focus from retargeting last-terminal-like resolved context.
- Expose a provider/context generation or mutation signal that app wiring can use for command palette and local-control freshness invalidation.

**Required Evidence:**

- Before implementation, add SwiftPM tests that fail for missing resolver and provider store APIs.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

- Expected passing evidence: tests prove nvim over tmux over shell over requested precedence, stale/invalid fallback, shell reported cwd preference, requested-only fallback, SSH remote cwd with nil local cwd, non-terminal focus preserving last terminal-like context, removed panes returning unavailable/none, and provider mutation generation changes.

**Implementation Guidance:**

- Keep the resolver pure: input is pane records, provider snapshots, and resolver time; output is `ResolvedTerminalContextSnapshot`.
- Do not import `IbudoTerminalRuntime` into `IbudoPaneRuntime`; stored `reportedCWD` has already passed terminal metadata policy before it reaches pane context.
- Keep provider storage app-internal by API shape. `.02` should allow tests and runtime wiring to set provider snapshots, but it should not expose public helper writers for tmux or nvim.
- Preferred shape; adapt to existing naming if clearer: `TerminalContextResolver.resolveFocused(in:providers:now:)`, `resolveLastTerminalLike(in:providers:now:)`, and `resolve(pane:workspaceID:workspaceTabID:providers:now:)`.

**Allowed Freedom:**

- Put the provider store in `Ibudo` instead of `IbudoPaneRuntime` if app ownership is cleaner, as long as the pure resolver stays testable and the provider slots remain internal to `.02`.
- Represent freshness as status, generation, timestamp, or a small value object if tests can prove stale fallback.

**Do Not Change:**

- Do not mutate `WorkspaceTabRecord` or `PaneContentRecord` from the resolver.
- Do not query filesystems, tmux, nvim, shells, or helper endpoints.
- Do not add new SwiftPM targets unless the existing module boundaries become incoherent and the reason is recorded before proceeding.

**Replan If:**

- Resolver tests need app runtime state, socket state, terminal runtime adapters, or live filesystem state to prove precedence.
- Supporting provider slots would expose production tmux/nvim writer APIs before `.03` or `.04`.

## Task 3: Resolver-Derived Action And Panel Context

**Goal:** Existing action context remains source compatible, but focused and last-terminal-like cwd values come from resolved snapshots.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`

**Contract Delta:**

- Make resolved snapshot detail available to capable action and panel consumers without breaking existing action-context call sites.
- Keep `PaneActionContext.localCWD`, `PaneActionContext.remoteCWD`, `TerminalLikeActionContext.localCWD`, and `TerminalLikeActionContext.remoteCWD` as the source-compatible fields existing actions already read.
- Populate those existing fields from `ResolvedTerminalContextSnapshot.localCWD` and `ResolvedTerminalContextSnapshot.remoteCWD?.path`, not direct pane metadata reads.
- For focused local terminal panes, `PaneActionContext.localCWD` comes from the focused resolved snapshot.
- For focused SSH panes, `PaneActionContext.remoteCWD` comes from the focused resolved snapshot and `localCWD` is nil.
- For last terminal-like context, local and remote cwd values come from the last-terminal-like resolved snapshot.
- Captured/file preview panes keep their captured context and do not retarget cwd-dependent panels after focus changes.
- Provider writes, pane focus changes, pane removal, and relevant pane-context mutations invalidate action/panel context projection.

**Required Evidence:**

- Add failing tests for resolver-derived focused pane cwd, SSH remote cwd, last-terminal-like fallback after file preview focus, and provider mutation projection refresh.
- Passing focused checks after implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
```

- Expected passing evidence: existing action-context tests continue to pass, new tests fail if projection reads `terminalContext.effectiveCWD` or `sshTerminalContext.effectiveRemoteCWD` directly outside the resolver path.

**Implementation Guidance:**

- Preferred shape; adapt to existing source-compatible conventions: add optional resolved snapshot detail either on `PaneActionContext` / `TerminalLikeActionContext` or on `ActionContextSnapshot`, with default nil initializer parameters.
- Keep `WorkspaceRuntimeAccess.selectedActionContext`, `WorkspaceTabActionContextProjection.actionContext`, and runtime current-context reads on the same resolver path.
- Reuse existing focus-state and selected workspace/tab APIs. Do not introduce a second focus model.
- If provider mutation invalidation needs app hooks, connect them where `RuntimeLaunchBootstrap` already refreshes command palette and local-control context generation.

**Allowed Freedom:**

- Split projection helpers into a small app-owned mapper if it makes direct-provider-read scans easier.
- Keep existing tests and add assertions rather than replacing whole test files.

**Do Not Change:**

- Do not change action dispatcher behavior, command registry entries, shortcut routing, or confirmation policy.
- Do not change file preview pane context capture or persistence.
- Do not change terminal launch behavior.

**Replan If:**

- Source-compatible action context cannot carry resolved snapshot detail without widespread unrelated action API changes.
- Existing captured panel/file preview semantics conflict with resolver-derived last-terminal-like context.

## Task 4: Local-Control And File Preview Context Consumers

**Goal:** Existing consumers that expose or use terminal-like cwd read resolver-derived context and bounded resolved-context metadata.

**Files / Ownership:**

- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`

**Contract Delta:**

- `LocalControlTargetResolver` must not rebuild focused or last-terminal-like cwd from pane records after target resolution.
- Addressed terminal-like panes use resolver-derived focused and last-terminal-like context.
- `context.current` includes resolved cwd source, provider statuses or unavailable reasons, and local/remote cwd availability for addressed or selected terminal-like contexts.
- `context.current` response details remain bounded and omit raw terminal output, command text, file contents, raw helper payloads, unbounded environment, credentials, and secret-like values.
- Local-control freshness reuses existing app boot ID and context generation; provider/context mutation must make stale requests fail with the existing stale-generation path.
- `file_preview.choose_local_file` keeps using last terminal-like local cwd, now through resolver-derived `ActionContextSnapshot`.
- If no local cwd is resolved, the file preview chooser still falls back to the default terminal cwd.

**Required Evidence:**

- Add failing component tests for `context.current` terminal-like resolved fields, addressed SSH context returning remote cwd only, stale context generation after provider mutation, and file chooser initial directory from resolver-derived last terminal-like cwd.
- Passing focused checks after implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

- Expected passing evidence: tests fail if local-control or file preview bypasses the resolver and reads provider-specific pane metadata directly.

**Implementation Guidance:**

- Extend existing `contextBody` output rather than inventing a new endpoint intent.
- Keep response keys stable, bounded, and small. Preferred shape; adapt to local-control JSON conventions: `resolved_terminal_context` containing `pane_id`, `pane_kind`, `cwd_source`, `has_local_cwd`, `has_remote_cwd`, `unavailable_reasons`, and bounded `provider_statuses`.
- Keep canonical target handles unchanged.
- Use existing `LocalControlRuntimeIdentity` for context generation. Do not add a second public freshness token.

**Allowed Freedom:**

- Include resolved context detail for both `focused_pane` and `last_terminal_like_pane` if that is clearer for consumers, as long as the addressed/selected terminal-like context is present.
- Add small local-control JSON helpers if the response mapper would otherwise duplicate field conversion.

**Do Not Change:**

- Do not add new local-control allowlisted actions.
- Do not add helper endpoint command families, CLI output, nvim registration, or tmux calls.
- Do not expose raw cwd strings for SSH as local paths.

**Replan If:**

- The existing local-control response envelope cannot include resolved context detail without a protocol/schema change not covered by `.02`.
- File preview initial-directory behavior requires implementing `file-preview.03` routing or a file tree panel.

## Task 5: Terminal Context Diagnostics

**Goal:** Runtime traces show how context was resolved without exposing raw terminal or helper data.

**Files / Ownership:**

- Create or modify: `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/RuntimeTraceRedactorSwiftPMTests.swift` if diagnostics code lands in `IbudoDiagnostics`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift` or `IbudoTests/LocalControlEndpointTests.swift` if traces are app-runtime scoped

**Contract Delta:**

- Emit low-volume runtime trace events with these exact names:
  - `terminal.context.resolved`
  - `terminal.context.provider_selected`
  - `terminal.context.provider_skipped`
  - `terminal.context.provider_stale`
  - `terminal.context.provider_invalid`
- Trace attributes may include workspace ID, workspace tab ID, pane content ID, pane kind, cwd source, provider kind, provider status, diagnostic code, whether local or remote cwd was resolved, and bounded capability names.
- Trace attributes must not include raw terminal buffers, command text, command output, file contents, raw helper payloads, unbounded environment, credentials, or secret-like values.
- Provider-specific diagnostics may include skip and stale reasons; normal panels/actions still consume the resolved snapshot only.

**Required Evidence:**

- Add failing tests proving selected, skipped, stale, and invalid provider paths emit bounded event names/attributes.
- Add tests proving sensitive-looking provider details are omitted or redacted before trace output.
- Passing focused checks after implementation:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- If no app-runtime trace test file is modified or added, replace the Xcode selector with the smallest component selector that records terminal-context trace output.

**Implementation Guidance:**

- Use existing `RuntimeTraceRecorder`, `RuntimeTraceAttributeValue`, and redaction patterns.
- Prefer event/span category `.diagnostics` unless the existing runtime trace convention for similar context events points elsewhere.
- Keep trace creation outside the pure resolver so `IbudoPaneRuntime` stays independent of diagnostics modules.

**Allowed Freedom:**

- Record one resolved span with provider events, or separate low-volume spans, as long as tests can prove the required event names and bounded attributes.
- Put the trace recorder in `IbudoDiagnostics` only if it stays free of app and pane-runtime dependencies.

**Do Not Change:**

- Do not add activity events unless an existing diagnostic path already requires them.
- Do not add diagnostic UI panels or copy-context behavior beyond bounded trace data.

**Replan If:**

- Required diagnostics cannot be emitted without coupling the pure resolver to app runtime or diagnostics storage.
- Trace evidence requires raw provider payloads or command output.

## Task 6: Completion Evidence And Tracker Closeout

**Goal:** The tracked `.02` implementation is documented only after code and verification evidence exist.

**Files / Ownership:**

- Create: `docs/specs/2026-07-03-ibudo-terminal-context-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion doc records the implemented files, behavior delivered, verification commands, manual/runtime evidence, and explicitly deferred downstream scope.
- Central tracker row for `terminal-context.02` changes from `Not started` to `Complete` only after implementation evidence passes.
- Tracker evidence links the source design, this plan, and the completion doc.
- Deferred tasks remain marked not started unless implemented by their own tasks.

**Required Evidence:**

- `docs/specs/2026-07-03-ibudo-terminal-context-02-completion.md` contains the commands run and their outcomes.
- `docs/specs/2026-06-02-ibudo-task-completion.md` links design, plan, and completion evidence for `.02`.
- Docs whitespace checks:

```sh
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-02-completion.md
```

**Implementation Guidance:**

- Keep completion evidence factual: confirmed working, improved but incomplete, unresolved, and intentionally deferred should be separated.
- Do not claim user-facing runtime acceptance until the stated runtime/manual checks have been performed.

**Allowed Freedom:**

- If the implementation lands in multiple commits or sessions, summarize only acceptance-critical evidence and link the exact files.

**Do Not Change:**

- Do not mark `.03`, `.04`, `.05`, `git-changes.02`, `file-preview.03`, or `ports.01` complete.
- Do not commit unless the user explicitly requests it.

**Replan If:**

- Verification evidence shows `.02` is only partially implemented.
- Completion would require documenting downstream tmux, nvim, file tree, Git, Ports, or Composer behavior as shipped.

## Final Verification

Run the focused checks that match touched files, then run the full acceptance-critical set before marking `.02` complete:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoDiagnosticsSwiftPMTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
git diff --check
```

If new Xcode test files are added or `project.yml` changes:

```sh
just generate
```

After `just generate`, rerun the affected `just focused-test` selector.

Runtime/manual acceptance required by the spec:

- In a running app, change a local terminal cwd and verify diagnostics show shell-reported cwd selection.
- Open context from a terminal without reported cwd and verify requested cwd is the fallback.
- Focus an SSH pane and verify local cwd consumers see no local path while diagnostics show remote context as remote.
- Focus a file preview pane after a terminal and verify cwd-dependent context still follows the last terminal-like pane, not the preview pane.

Scope-preservation scans after implementation:

```sh
rg -n "capture-pane|display-message|list-panes|pane_current_path|/usr/bin/tmux|/opt/homebrew/bin/tmux|Process\\(" Ibudo IbudoCore IbudoPaneRuntime IbudoCommands SwiftPMTests IbudoTests
rg -n "NVIM_LISTEN_ADDRESS|msgpack|tool\\.nvim|open_file_in_ibudo|register.*nvim|ibudo\\.nvim" Ibudo IbudoCore IbudoPaneRuntime IbudoCommands SwiftPMTests IbudoTests
rg -n "ResolvedTerminalContextSnapshot|resolved_terminal_context|resolvedTerminalContext" IbudoStorage Ibudo/SessionPayloads.swift Ibudo/SessionSnapshotProjection.swift Ibudo/SessionRestorePlanner.swift
```

Expected scope-scan evidence:

- No production tmux command execution, nvim RPC/registration, helper command families, or resolved snapshot persistence exists.
- Expected contract/test mentions of provider kinds, source names, response keys, and diagnostics are acceptable when they do not execute excluded behavior.

## Acceptance Summary

`terminal-context.02` is complete when:

- Resolved snapshot contracts exist and are covered by focused tests.
- Resolver output follows nvim, tmux, shell, requested precedence for local terminals.
- SSH panes produce structured remote cwd and no local cwd.
- Shell and requested-cwd providers work from completed terminal metadata contracts.
- tmux and nvim provider slots exist without implementing `.03` or `.04` behavior.
- Action and panel context read resolver-derived terminal-like cwd.
- `context.current` exposes resolved cwd source and unavailable reasons.
- Stale, unavailable, and invalid provider data degrades to lower-precedence providers.
- Diagnostics show provider selection and skip reasons without raw terminal data.
- Focused SwiftPM, relevant component/runtime checks, runtime/manual acceptance, and scope-preservation scans pass.
- Completion evidence and the central tracker link the design, plan, and completion artifact.
