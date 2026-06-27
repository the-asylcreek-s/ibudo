# Ibudo Tmux Substrate Spike Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Prove whether an env-gated tmux substrate can release hidden Ghostty views, preserve live terminal state while Ibudo is running, and expose hidden-pane text capture.

**Architecture:** Ibudo remains the source of truth for workspace, tab, pane, layout, focus, close policy, actions, and restore. The spike adds a non-destructive terminal view release seam and a tmux-backed terminal adapter selected by `IBUDO_TERMINAL_BACKEND=tmux`. Tmux is isolated to `tmux -L ibudo-spike` with one session named `ibudo-spike` and one tmux window per Ibudo terminal pane.

**Tech Stack:** Swift 6, AppKit, SwiftUI, libghostty-spm, tmux, SwiftPM tests, Xcode component tests, repo `just` recipes.

**Source Spec:** `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-design.md`

---

## Repo Reconciliation

- `TerminalRuntimeAdapter` currently exposes prepare, host, focus, blur, resize, close, destroy, and debug snapshot. It has no release, reattach, or capture operation.
- `TerminalRuntimeRegistry.destroy(_:)` is final. It marks an entry destroyed and existing tests assert that destroyed handles are not prepared again.
- `TerminalRuntimeRegistry` caches host views by `PaneContentID`, so a non-destructive release must invalidate that cache without marking the entry destroyed.
- `RuntimeLaunchBootstrap.runtime(...)` already accepts a `TerminalRuntimeAdapterFactory`; the production default uses `GhosttyTerminalRuntimeAdapter`, while XCTest uses `HeadlessTerminalRuntimeAdapter`.
- `BonsplitWorkspaceTabSurfaceRegistry.transitionSelection(...)` and `BonsplitWorkspaceTabSurface.setActive(false)` are the current visibility boundary for hidden workspace-tab surfaces.
- `BonsplitWorkspaceTabSurface` uses `contentViewLifecycle: .keepAllAlive`, and terminal host views remain cached in the runtime registry.
- `TerminalSurfaceOptions` currently supports `.exec` and `.inMemory`, with no verified custom command field for launching `tmux attach`.
- New files under `IbudoTerminalRuntime/` and `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/` are picked up by SwiftPM and Xcode. New files under `IbudoTests/` require `project.yml` membership.
- Swift/Xcode/just commands in this repo must follow the local command policy: use repo `just` recipes, keep `-enableCodeCoverage NO`, use the shared DerivedData path from `justfile`, keep Xcode test schemes serial, and clean temporary `/private/tmp/ibudo-*` or tmux spike artifacts.

## File / Ownership Map

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
  Owns narrow optional contracts for non-destructive host release/reattach and text capture.
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
  Owns host cache invalidation, release/reattach routing, traces, and capture delegation.
- Create: `IbudoTerminalRuntime/Adapters/TmuxTerminalRuntimeAdapter.swift`
  Owns the env-gated tmux-backed runtime adapter.
- Create: `IbudoTerminalRuntime/Tmux/TmuxSessionCoordinator.swift`
  Owns the `ibudo-spike` socket/session/window mapping and cleanup. Name is adaptable.
- Create: `IbudoTerminalRuntime/Tmux/TmuxCommandRunner.swift`
  Owns process execution for `tmux` commands behind a testable protocol. Name is adaptable.
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  Only if sharing Ghostty host construction or adding a narrow launch-command path is the smallest route.
- Discovery / possible modify: `vendor/libghostty-spm/Sources/GhosttyTerminal/Surface/TerminalSurfaceOptions.swift`
  Verify whether Ghostty can launch a custom command. Modify only if a narrow command option is required and isolated.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns `IBUDO_TERMINAL_BACKEND=tmux` adapter selection.
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
  Owns renderer/host wiring and any runtime-facing release/capture helper used by app code.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Owns selection-transition visibility callbacks from hidden workspace-tab surfaces.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Only if the visibility callback must live at the surface instead of the registry.
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
  Proves release is non-destructive and reattach asks the adapter for a new host.
- Create: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxTerminalRuntimeAdapterSwiftPMTests.swift`
  Proves tmux mapping, command construction, capture, cleanup, and failure behavior with a fake runner.
- Modify or create: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  Proves hidden tab/workspace selection triggers release only through the visibility seam.
- Modify: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
  Proves host release/reattach integrates with the app terminal host path.
- Modify only if adding new Xcode test files: `project.yml`
  Keeps generated project membership current.
- Create: `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-completion.md`
  Stores the evidence report after implementation and measurement.

## Local Command Policy

Run Swift, Xcode, SwiftPM, XcodeGen, SwiftLint, SwiftFormat, and `just` commands according to `AGENTS.md`: elevated permissions are required for those commands in this repo. Use repo `just` recipes where possible.

Required command shapes:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just build-for-testing IbudoComponentTests
git diff --check
```

Use `just generate` after source/test membership changes that require project regeneration. Remove any `ibudo-spike` tmux server/session and temporary artifacts after manual evidence collection.

## Task 1: Add A Non-Destructive Terminal Host Release Contract

**Goal:** Hidden terminal views can be released without closing pane records or destroying terminal runtime entries.

**Files / Ownership:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`

**Contract Delta:**

- Add a narrow optional adapter protocol for releasing visible host resources without ending the terminal session. Preferred shape, adaptable to existing conventions:

```swift
@MainActor
public protocol TerminalHostReleasingAdapter: AnyObject {
  func releaseHostView(for paneContentID: PaneContentID)
}
```

- Add a registry method with a name like `releaseHostView(for:)` or `releaseVisibleHost(for:)`.
- The registry method removes the cached `hostViews[paneContentID]`, calls the optional adapter release method, and records a lifecycle trace.
- The entry state remains live or pending. It must not become `.destroyed`.
- A later `hostView(for:)` call asks the adapter for a host again.
- `destroy(_:)` remains final and unchanged.

**Required Evidence:**

- Add failing SwiftPM tests first:
  - releasing a host keeps the registry entry live;
  - releasing a host clears the cached host view;
  - `hostView(for:)` after release asks the adapter again;
  - `destroy(_:)` still retires the handle and blocks future prepare.
- Pass:

```sh
just swiftpm-test
```

**Implementation Guidance:**

- Keep release semantics separate from close and destroy.
- Use existing trace patterns such as `terminal.lifecycle.*`.
- The default behavior for adapters that do not conform to the optional protocol should still clear the registry host cache and remain safe.

**Allowed Freedom:**

- Exact method names and trace names may adapt to existing naming patterns.

**Do Not Change:**

- Close policy.
- Process-exit handling.
- Restore launch behavior.

**Replan If:**

- A non-destructive release requires changing `TerminalRuntimeState` semantics broadly.
- Existing tests depend on host cache permanence in a way that cannot be narrowed to default Ghostty behavior.

## Task 2: Build The Isolated Tmux Session Coordinator

**Goal:** A testable coordinator owns `tmux -L ibudo-spike`, one `ibudo-spike` session, one window per Ibudo terminal pane, capture, and cleanup.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/Tmux/TmuxCommandRunner.swift`
- Create: `IbudoTerminalRuntime/Tmux/TmuxSessionCoordinator.swift`
- Create: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxTerminalRuntimeAdapterSwiftPMTests.swift`

**Contract Delta:**

- Add a command-runner protocol with a production `Process` implementation and a fake for tests.
- All tmux commands must include the isolated socket namespace:

```text
tmux -L ibudo-spike ...
```

- The coordinator must create or reuse one session:

```text
session name: ibudo-spike
```

- Each Ibudo `PaneContentID` maps to one tmux window inside `ibudo-spike`.
- Store runtime mapping metadata in memory only:
  - tmux session ID;
  - tmux window ID;
  - tmux pane ID.
- Apply bounded history before or during window creation.
- Capture uses:

```text
capture-pane -p -t "$tmuxPaneID" -S - -E -
```

- Closing a pane kills only its mapped tmux window.
- Cleanup kills the isolated `ibudo-spike` server/session only when the spike backend owns it and no mapped panes remain.

**Required Evidence:**

- Add failing SwiftPM tests first:
  - first pane creates the isolated server/session and a mapped window;
  - second pane reuses `ibudo-spike` and creates a second window;
  - capture targets the stored tmux pane ID;
  - closing one pane kills only that mapped window;
  - last-pane cleanup kills only the isolated spike server/session;
  - command failure returns a typed runtime failure instead of silently falling back.
- Pass:

```sh
just swiftpm-test
```

**Implementation Guidance:**

- Prefer deterministic fake-runner tests over relying on a live tmux server for unit coverage.
- Production runner should capture stdout, stderr, and exit status.
- Do not write tmux IDs into session restore payloads.

**Allowed Freedom:**

- Exact tmux commands may adapt after checking reliable `tmux` output formats. Use stable `-F` format output where possible.

**Do Not Change:**

- User's default tmux server.
- App restart restore behavior.

**Replan If:**

- tmux window-per-pane cannot preserve the needed reattach/capture behavior.
- Reliable tmux pane IDs cannot be captured without a more complex control-mode implementation.

## Task 3: Add The Tmux Runtime Adapter Behind The Existing Adapter Seam

**Goal:** `IBUDO_TERMINAL_BACKEND=tmux` can prepare terminal panes by creating tmux windows and returning Ghostty-backed client views attached to those windows.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/Adapters/TmuxTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift` if sharing host construction is the smallest approach.
- Discovery / possible modify: `vendor/libghostty-spm/Sources/GhosttyTerminal/Surface/TerminalSurfaceOptions.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxTerminalRuntimeAdapterSwiftPMTests.swift`

**Contract Delta:**

- The tmux adapter implements `TerminalRuntimeAdapter`.
- `prepare(_:)` creates or reuses the mapped tmux window and prepares a visible client host.
- `hostView(for:)` returns a Ghostty/AppKit view that attaches to the mapped tmux window.
- `releaseHostView(for:)` releases only the visible Ghostty client host, not the tmux window/session.
- `destroy(_:)` remains destructive and kills the mapped tmux window.
- `debugSnapshot(for:)` remains safe: it may expose state and sanitized environment keys, but not terminal output.
- Explicit tmux backend failure must surface a terminal failure. Do not silently fall back to Ghostty when the env var requests tmux.

**Required Evidence:**

- Add failing SwiftPM tests first:
  - prepare records a tmux mapping and returns a live or pending terminal state;
  - release drops client host state without killing tmux mapping;
  - host after release reattaches to the same mapping;
  - destroy kills the mapped tmux window;
  - missing tmux/session failure reports `.terminalRuntimeUnavailable` or a narrower new failure code.
- Pass:

```sh
just swiftpm-test
```

**Implementation Guidance:**

- First verify whether libghostty can launch an explicit command for `tmux attach`. The current verified wrapper only shows `.exec` and `.inMemory`.
- Preferred attach command shape:

```text
tmux -L ibudo-spike attach-session -t "ibudo-spike:$tmuxWindowID"
```

- If no command-launch seam exists, add the narrowest launch-command support possible. Keep it isolated to terminal runtime/libghostty wrapper code and covered by tests.
- Avoid duplicating the full Ghostty adapter if a small launch-intent abstraction can share host creation safely.

**Allowed Freedom:**

- A short-lived adapter-local launch abstraction may be introduced if it reduces duplication.

**Do Not Change:**

- Default `GhosttyTerminalRuntimeAdapter` behavior when the backend env var is absent.
- Shell integration, metadata, title, cwd, or config reload semantics outside what is necessary to attach tmux.

**Replan If:**

- Ghostty cannot launch `tmux attach` without broad vendored libghostty changes.
- Releasing a Ghostty client view leaks or crashes in a way that cannot be isolated to the tmux backend.

## Task 4: Wire Env-Gated Backend Selection

**Goal:** The tmux backend is available only when explicitly requested.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift` only if helper construction belongs there.
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift` or existing runtime bootstrap tests.

**Contract Delta:**

- `IBUDO_TERMINAL_BACKEND=tmux` selects `TmuxTerminalRuntimeAdapter`.
- Unset or unknown values preserve existing behavior:
  - XCTest still defaults to `HeadlessTerminalRuntimeAdapter`;
  - production still defaults to `GhosttyTerminalRuntimeAdapter`.
- Unknown backend values should either trace a configuration warning and use default Ghostty, or fail explicitly. Pick one behavior and test it.

**Required Evidence:**

- Add failing component tests first:
  - env var `tmux` selects the tmux adapter factory path;
  - unset env var keeps existing default behavior;
  - XCTest/headless behavior is not accidentally replaced unless the test explicitly injects tmux.
- Pass:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
```

**Implementation Guidance:**

- Keep adapter factory injection testable; avoid reading process environment deep inside pure runtime code.
- Do not add user-facing config yet. This is a spike env gate.

**Allowed Freedom:**

- The backend selection helper may live in `RuntimeLaunchBootstrap` or a small adjacent type.

**Do Not Change:**

- Default launch path.
- App startup restore plan application.

**Replan If:**

- Existing bootstrap tests require a broader test harness change than the backend gate itself.

## Task 5: Wire Hidden Surface Release To Workspace/Tab Visibility

**Goal:** Hidden workspace-tab surfaces release terminal host views through the non-destructive runtime seam.

**Files / Ownership:**

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift` only if needed for a callback.
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`

**Contract Delta:**

- When a workspace tab becomes hidden through selection transition, release terminal host views for terminal panes in that tab.
- Release must not close pane records, kill tmux windows, or mark runtime entries destroyed.
- Showing the tab again recreates or reattaches the host view.
- Same behavior applies to workspace switching when previously selected workspace tab surfaces become hidden.
- Guard native-window visibility: do not release a tab's host views if that tab is still visible in another native window. If current code cannot reliably determine that, keep automatic release limited to the main selected surface path and mark native-window coverage as a replan item.

**Required Evidence:**

- Add failing component tests first:
  - selecting another workspace tab releases terminal hosts from the hidden tab;
  - selecting the original tab asks for a host again;
  - workspace switching releases the previous selected workspace's terminal hosts;
  - workspace/tab close still calls destructive destroy, not release.
- Pass:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
```

**Implementation Guidance:**

- Prefer adding a release callback to `BonsplitWorkspaceTabSurfaceRegistry.transitionSelection(...)`, because it already has selected/active tab knowledge.
- Keep AppShell generic; it should not import `IbudoTerminalRuntime`.
- Route terminal release through app/runtime code that can find terminal pane IDs for a workspace tab.

**Allowed Freedom:**

- Exact callback shape may adapt to existing projection invalidation patterns.

**Do Not Change:**

- Bonsplit layout persistence.
- Pane close behavior.
- Workspace deletion confirmation and cleanup behavior.

**Replan If:**

- Native tab/window visibility cannot be protected without a larger visibility registry.
- Releasing hidden hosts conflicts with Bonsplit `keepAllAlive` assumptions outside terminal panes.

## Task 6: Add Text Capture Through The Runtime Boundary

**Goal:** A hidden tmux-backed pane can return bounded text without a Ghostty view attached.

**Files / Ownership:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `IbudoTerminalRuntime/Adapters/TmuxTerminalRuntimeAdapter.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxTerminalRuntimeAdapterSwiftPMTests.swift`

**Contract Delta:**

- Add a narrow text-capture operation. Preferred shape, adaptable:

```swift
@MainActor
public protocol TerminalTextCapturingAdapter: AnyObject {
  func captureText(for paneContentID: PaneContentID) -> TerminalTextCaptureResult
}
```

- Capture delegates to the tmux coordinator and targets the mapped tmux pane.
- Capture works after host release.
- Capture result is bounded and explicit. It is not logged to traces, Activity Events, or session restore rows.
- Non-tmux adapters return unavailable.

**Required Evidence:**

- Add failing SwiftPM tests first:
  - capture after release returns fake tmux text;
  - capture for unmapped pane returns unavailable;
  - capture command failure returns failure without logging text;
  - default recording/non-capturing adapter returns unavailable.
- Pass:

```sh
just swiftpm-test
```

**Implementation Guidance:**

- Keep this as runtime capability, not a CLI feature.
- The future CLI can call this later through a separate control-socket task.

**Allowed Freedom:**

- Return type may be a small struct or enum that matches existing result styles.

**Do Not Change:**

- Activity event schema.
- Runtime trace redaction rules.
- Session persistence payloads.

**Replan If:**

- Capture requires introducing a broader app control socket or CLI surface.

## Task 7: Add Observability And Failure Evidence

**Goal:** The spike emits enough diagnostics to prove lifecycle and failure behavior without recording terminal output.

**Files / Ownership:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `IbudoTerminalRuntime/Adapters/TmuxTerminalRuntimeAdapter.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift` only if Activity Event routing needs new terminal failure categories.
- Test: SwiftPM and component tests touched by earlier tasks.

**Contract Delta:**

- Trace release, reattach, tmux prepare, tmux failure, capture success/failure metadata, and cleanup.
- Trace attributes may include workspace tab ID, pane ID, state, diagnostic code, backend name, and sanitized tmux object IDs.
- Do not record captured terminal text, raw commands typed by the user, raw environment dumps, secrets, or large payloads.
- Missing tmux or session creation failure must be visible as failure evidence.

**Required Evidence:**

- Tests prove expected trace names or diagnostic codes for:
  - host released;
  - host reattached;
  - tmux command failure;
  - capture unavailable/failure.
- Pass:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
```

**Implementation Guidance:**

- Follow existing `TerminalRuntimeTraceEvent` and `TerminalRuntimeBootstrap.recordTraceEvent(...)` patterns.

**Allowed Freedom:**

- Exact trace names may adapt, but they must be stable and searchable.

**Do Not Change:**

- Redaction policy.
- Activity log content rules for terminal output.

**Replan If:**

- Existing trace contract cannot represent these events without a broader diagnostics task.

## Task 8: Produce Manual Runtime And Memory Evidence

**Goal:** Complete the spike by measuring memory and proving hidden-pane survival, capture, and reattach.

**Files / Ownership:**

- Create: `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-completion.md`
- No production source ownership unless measurement reveals a bug in completed tasks.

**Contract Delta:**

- Run the same scenario with default backend and tmux backend.
- Use a repeatable pane count. The exact count can adapt to machine stability, but it must be high enough to reproduce the memory pressure pattern.
- Include tmux server memory in the tmux total.
- Prove hidden shell survival with a command whose output changes while hidden.
- Prove hidden-pane capture with `captureText` or direct adapter-backed capture evidence.
- Prove reattach by selecting the hidden pane again and seeing the same live terminal state.
- Cleanup `tmux -L ibudo-spike` after evidence collection.

**Required Evidence:**

- Completion doc includes:
  - implementation scope;
  - pane count and scenario;
  - default backend memory numbers;
  - tmux backend memory numbers including tmux server memory;
  - hidden-pane shell survival evidence;
  - hidden-pane text capture evidence;
  - reattach evidence;
  - cleanup evidence for `tmux -L ibudo-spike`;
  - recommendation for or against a real mux abstraction.
- Run:

```sh
tmux -L ibudo-spike list-sessions
tmux -L ibudo-spike kill-server
git diff --check
```

**Implementation Guidance:**

- Memory inspection command is adaptable, but must report resident memory for Ibudo, tmux server, and child shells.
- Do not claim user-facing interaction quality beyond observed evidence. The user owns subjective UI acceptance if they choose to test it.

**Allowed Freedom:**

- Measurement tooling may use `ps`, Activity Monitor, Instruments, or a small local script if needed.

**Do Not Change:**

- Source code after evidence unless the evidence uncovers a spike-blocking bug.

**Replan If:**

- Memory cannot be measured reliably in the local environment.
- The app cannot create enough panes without unrelated instability.

## Final Verification

Run all checks that define completion:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just build-for-testing IbudoComponentTests
git diff --check
```

Manual evidence:

```sh
just build-debug-app
target_build_dir="$(xcodebuild -project Ibudo.xcodeproj -scheme IbudoDebug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/ibudo-dev" -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
IBUDO_TERMINAL_BACKEND=tmux "$target_build_dir/IbudoDebug.app/Contents/MacOS/IbudoDebug"
tmux -L ibudo-spike list-windows -t ibudo-spike
tmux -L ibudo-spike capture-pane -p -t "$tmuxPaneID" -S - -E -
tmux -L ibudo-spike kill-server
```

Source scans:

```sh
rg -n "IBUDO_TERMINAL_BACKEND|ibudo-spike|captureText|releaseHostView|TerminalTextCapturing|TerminalHostReleasing" Ibudo IbudoTerminalRuntime IbudoTests SwiftPMTests project.yml Package.swift
rg -n "session_workspaces|restore.*process|scrollback restore|command replay" Ibudo IbudoTerminalRuntime IbudoTests SwiftPMTests
```

Expected final state:

- Default backend behavior is unchanged when `IBUDO_TERMINAL_BACKEND` is unset.
- Tmux backend uses only `tmux -L ibudo-spike` and session `ibudo-spike`.
- Hidden tmux-backed panes can release Ghostty host views without killing shell state.
- Hidden tmux-backed panes can be captured as text.
- Closing panes remains destructive and kills mapped tmux windows.
- App restart still restores fresh sessions only.
- Completion evidence recommends whether to design a real mux abstraction.

## Replan Triggers

Replan before continuing if any of these occur:

- Ghostty cannot launch `tmux attach` without broad vendor changes.
- Host release requires changing destroy semantics.
- Native workspace-tab windows cannot be protected from hidden-release blanking.
- Total memory does not improve when tmux server memory is included.
- Capture works only by adding a broad CLI/control-socket feature.
- The spike requires app-restart process restore or durable tmux session persistence.
