# Ibudo Terminal 02 Design

Date: 2026-06-13

Task: `terminal.02: Local Terminal Pane Lifecycle`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining ambiguity is technical and can be resolved from existing contracts: `terminal.02` must turn documented terminal runtime boundaries into pane-owned local shell lifecycle without taking on terminal config layering, key/clipboard behavior, SSH, metadata signals, restore, or composer work.

Two local gaps are resolved in this design:

- `terminal.01` documented `IbudoTerminalRuntime`, but the target is not present in code yet. `terminal.02` creates the real target because pane lifecycle has no correct owner without it.
- The terminal ADR defines `terminal.when_last_pane_exits`, but current config loading does not parse it. `terminal.02` adds the narrow Ibudo-owned policy needed for shell-exit behavior. The full Ghostty config sandwich remains `terminal.03`.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal.02` scope, dependencies, exit criteria, and deferrals.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisites.
- `docs/specs/2026-06-13-ibudo-terminal-01-design.md` for the libghostty boundary, `libghostty-spm` ingestion path, fork policy, and exclusions.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md`, `app-shell.03`, and completion evidence for native ownership and module boundaries.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`, `panes-layout.03`, and `panes-layout.04` evidence for pane content identity, focus, lifecycle, action dispatch, and pane operations.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-design.md` and `activity-diagnostics.02` evidence for Activity Event and runtime trace routing.
- `docs/architecture-decisions/04-pane-content-lifecycle.md`, `06-terminal-shell-integration.md`, `18-pane-identity-titles-indexes-and-terminal-metadata.md`, and `23-testing-strategy.md`.
- Current code in `IbudoPaneRuntime`, `IbudoAppShell`, `IbudoCommands`, `IbudoStorage`, `IbudoDiagnostics`, and `Ibudo`.
- Local references in `Documents/{macterm,muxy,cmux,zed,warp,t3code,ghostty}` for pane-owned Ghostty views, delayed surface creation, destroyed-view guards, terminal registries, runtime probes, fork isolation, and contract-first state boundaries.

## Decision

Implement `terminal.02` as a pane-owned local terminal runtime over the completed pane runtime.

Every local terminal pane content should own exactly one terminal runtime handle keyed by `PaneContentID`. SwiftUI and Bonsplit may host the handle's AppKit view, but they must not create, destroy, or recreate the shell process as a side effect of view mounting, tab switching, split movement, maximize, or layout reconciliation.

Completion requires a `libghostty-spm` backed adapter and runtime evidence that a local shell starts at the requested cwd, is interactive, survives split/layout churn, resizes without blank or stale-frame regressions, releases on close, and follows shell-exit policy. The fake/unavailable adapter remains only for deterministic tests and explicit unavailable-runtime diagnostics. It is not a lifecycle implementation path for `terminal.02`.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Pane-owned terminal runtime registry keyed by `PaneContentID` | Selected | Matches Ibudo's pane lifecycle contract and local references. Moving or remounting a pane preserves the runtime handle, while close/replace destroys it explicitly. |
| SwiftUI-owned `NSViewRepresentable` lifecycle | Rejected | It risks shell loss, blank surfaces, stale callbacks, and view recreation during Bonsplit or SwiftUI churn. |
| Stub-only lifecycle behind the terminal boundary | Rejected for completion | It can prove compile boundaries but cannot satisfy shell creation, interactivity, resize, close, or exit criteria. |

## Scope

Included:

- Create the `IbudoTerminalRuntime` target with real lifecycle contracts, tests, and an adapter protocol.
- Implement the Ghostty-backed adapter path through `libghostty-spm` products.
- Keep the fake/unavailable adapter only for deterministic pure tests and explicit unavailable-runtime diagnostics; it must not satisfy terminal lifecycle exit criteria.
- Add local terminal pane context for requested cwd and effective cwd fallback.
- Launch local terminal shells from requested cwd.
- Host terminal surfaces through pane lifecycle, not transient view lifecycle.
- Delay surface creation until a real window and non-zero backing size exist.
- Preserve runtime handles across focus, split, move, maximize, tab switching, and SwiftUI remounts.
- Release runtime handles on pane close, pane replacement, app shutdown, and explicit terminal runtime failure cleanup.
- Route shell/process exit into pane close or last-pane replacement policy.
- Emit runtime traces and meaningful Activity Events for lifecycle transitions and failures.
- Add runtime acceptance evidence for interactivity, focus routing, resize, close, and shell exit.

Excluded:

- Full Ghostty config sandwich, config reload, font/theme/cursor application, and generated override files. Those remain `terminal.03`.
- Terminal copy, paste, selection, interrupt, search, unclaimed key passthrough, and terminal input key routing changes. Those remain `terminal.04`.
- Reported cwd/title/progress/notification metadata beyond process exit and requested-cwd launch state. Those remain `terminal.05`.
- SSH terminal lifecycle. That remains `ssh.02`.
- Structural persistence and restore. Those remain `storage-restore.02` and `storage-restore.03`.
- Composer sends, snippet sends, file tree, Git panel, and focused repo resolution.
- Process restore, scrollback restore, command replay, one-shot command panes, or startup command panes.
- Fork-only Ghostty APIs unless runtime evidence proves upstream cannot meet the acceptance criteria.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Stable terminal-facing value contracts needed outside terminal runtime: terminal cwd context, last-pane exit policy value, terminal lifecycle diagnostic codes, and action-context cwd fields if they remain shared. |
| `IbudoStorage` | Parse the narrow `terminal.when_last_pane_exits` Ibudo TOML key with default `new_terminal`. Do not parse Ghostty config beyond existing path/read flags. |
| `IbudoPaneRuntime` | Own pane records, focus, close/replace/move semantics, terminal requested-cwd context, and lifecycle result enums. No AppKit, SwiftUI, GhosttyKit, process, or file-system side effects. |
| `IbudoTerminalRuntime` | Own terminal runtime registry, terminal handle lifecycle, adapter protocol, fake/unavailable adapter, `libghostty-spm` backed host creation, surface state, close policy, process-exit callback handling, and terminal-specific runtime facts for tests. |
| `IbudoAppShell` | Host injected pane content views and focus indicators. It must not import GhosttyKit or own terminal processes. |
| `IbudoCommands` | Keep pane actions on the dispatcher path. Add only narrow confirmation plumbing if required for runtime-dependent terminal close policy. |
| `IbudoDiagnostics` | Continue to own trace contracts. Terminal runtime receives narrow recorder closures or protocols rather than importing app-level state. |
| `Ibudo` | Wire config, pane runtime, terminal runtime, app shell rendering, command dispatch, activity recording, and trace recording. |

`IbudoTerminalRuntime` may use AppKit, SwiftUI, `GhosttyKit`, and `GhosttyTerminal` inside its adapter boundary. It must not depend on `IbudoAppShell`, `IbudoCommands`, `IbudoStorage`, SQLite, WebKit, Git, `gh`, or system `ssh`.

## Terminal Pane Context

Add terminal context to pane records without turning `terminal.02` into metadata tracking:

```text
TerminalPaneContext
  requested_cwd
  reported_cwd = nil in terminal.02
  effective_cwd = reported_cwd ?? requested_cwd
  environment_overrides
  terminal_profile_id
  startup_intent = local_shell
```

Rules:

- Initial app terminal starts at the user's home directory. If an existing config field later supplies a local default cwd before implementation starts, use that field instead of inventing another one in this task.
- Split-created terminal panes inherit the selected workspace tab's last focused terminal-like effective cwd.
- New workspace tabs inherit the previous selected tab's last focused terminal-like effective cwd when available.
- If inherited cwd is missing, non-local, unreadable, or not a directory, launch from the same default cwd resolver and record a warning.
- `reported_cwd` remains nil until `terminal.05`.
- `ActionContextSnapshot.focusedPane.localCWD` and `lastTerminalLikePane.localCWD` may use `effective_cwd`, but only from stored requested cwd in this task.
- SSH remote cwd fields stay nil.

## Runtime Lifecycle

`IbudoTerminalRuntime` should expose a small lifecycle API:

```text
TerminalRuntimeRegistry
  handle(for pane_content_id)
  prepareLocalTerminal(request)
  hostView(for pane_content_id)
  focus(pane_content_id)
  resize(pane_content_id, size, scale)
  close(pane_content_id, reason)
  destroy(pane_content_id)
  debugSnapshot(pane_content_id)
```

Request shape:

```text
LocalTerminalLaunchRequest
  workspace_tab_id
  pane_content_id
  pane_index
  requested_cwd
  environment
  profile
```

Handle states:

```text
recorded
pending_surface
waiting_for_window
waiting_for_size
running
closing
destroyed
failed
```

Lifecycle rules:

- Preparing a handle is idempotent for the same live `PaneContentID`.
- Destroyed handles are retired and cannot recreate a surface from delayed AppKit callbacks.
- Stale callbacks for missing or destroyed pane IDs are ignored and traced.
- Moving a pane between Bonsplit slots preserves the handle.
- Hiding, tab switching, maximize, and SwiftUI disappearance hide or unfocus the handle but do not destroy it.
- Replacing a pane destroys the old handle after the replacement pane record is accepted.
- Closing a pane destroys the handle after close policy allows closure and before the pane ID can be reused.

## Surface Hosting

The AppShell should use an injected pane content renderer or host provider. Terminal panes render the terminal host; non-terminal pane kinds continue to render the current placeholder until their tasks replace them.

Surface creation rules:

- Do not create a Ghostty surface until the host view has a real `NSWindow`.
- Do not create a Ghostty surface until the backing size has non-zero width and height.
- Record `pending_surface` while waiting.
- On `viewDidMoveToWindow`, backing-scale changes, and frame-size changes, retry pending creation or apply size/scale to the existing surface.
- Resize updates the existing surface; it must not allocate a new shell.
- Teardown clears callbacks before freeing the surface and keeps the view alive long enough for in-flight callbacks to drain.

The spec does not require off-screen warming for hidden tabs in `terminal.02`. If the implementation introduces it, it must still use the same registry handle, must not show a hidden window, and must be covered by lifecycle tests.

## Shell Launch

The Ghostty adapter should launch the user's local shell through `libghostty-spm` using the requested cwd. Prefer `GhosttyTerminal` for visible host construction and use re-exported `GhosttyKit` only for lifecycle details not exposed by the higher-level wrapper.

Environment injection:

```text
IBUDO_WORKSPACE_TAB_ID
IBUDO_PANE_ID
IBUDO_PANE_INDEX
```

`IBUDO_WORKSPACE_ID` and `IBUDO_SOCKET_PATH` should be omitted until Ibudo has user-managed workspace identity and a control socket. Do not invent placeholder socket paths.

Launch failures:

- Leave the pane record open in a failed terminal state.
- Show a local failed surface in the pane host.
- Record an Activity Event with category `terminal`, status `failed`, and diagnostic code such as `terminal_shell_launch_failed`.
- Record a runtime trace span with cwd, pane ID, and sanitized error detail.
- Do not store terminal output or environment dumps.

## Close And Exit

User-requested close and shell exit are different paths.

User close:

- `pane.close` remains the user-facing action path.
- Non-terminal panes keep current pane close behavior.
- Terminal panes ask the runtime close policy before store mutation.
- If Ghostty reports no confirmation needed, close releases the terminal handle and removes the pane through existing pane operations.
- If Ghostty reports confirmation needed, dispatch returns `requiresConfirmation(ActionConfirmationPrompt)`. `terminal.02` should add only the narrow dynamic-confirmation bridge needed for a confirmed `pane.close` retry to reach the close handler; it should not build a full confirmation modal UI.

Shell exit:

- Process exit never asks for user confirmation.
- If the pane is not the last pane in its workspace tab, close it through a runtime-exit path that releases the handle and updates focus deterministically.
- If it is the last pane, apply `terminal.when_last_pane_exits`.

Last-pane exit policy:

| Value | Behavior |
| --- | --- |
| `new_terminal` | Replace the exiting pane content with a fresh local terminal pane in the same slot, using the exiting pane's effective cwd. Use a new `PaneContentID`; do not re-adopt the destroyed handle. |
| `close_workspace_tab` | Close the workspace tab if another tab remains. If it is the last workspace tab, preserve the predefined workspace by creating a fresh terminal and trace `last_workspace_tab_preserved`. |

The default is `new_terminal`.

## Diagnostics

Runtime traces should include spans for:

```text
terminal.lifecycle.prepare
terminal.lifecycle.surface_pending
terminal.lifecycle.surface_created
terminal.lifecycle.resize
terminal.lifecycle.focus
terminal.lifecycle.close
terminal.lifecycle.destroy
terminal.lifecycle.process_exit
terminal.lifecycle.surface_failed
```

Activity Events should be deliberate and low-volume:

- terminal pane shell launch failed
- terminal process exit closed or replaced a pane when the exit was not initiated by user close
- terminal close blocked by confirmation
- terminal surface creation failed
- last-pane exit replacement failed

Routine resize, focus, mount, and successful shell creation should be trace-only.

Attributes must include stable pane/workspace tab IDs, pane kind, requested cwd when useful, lifecycle state, diagnostic code, and trace/span IDs. Do not record terminal byte streams, full terminal output, full environment, or secrets.

## Route Through Completed Work

`terminal.02` should reuse completed foundations:

- Use `PaneContentID` as the runtime registry key.
- Use `WorkspaceTabStore` for pane record creation, focus, close, replace, and action-context projection.
- Use `BonsplitWorkspaceTabSurface` only as a host/layout bridge, not terminal lifecycle owner.
- Use `pane.split_right`, `pane.split_down`, `pane.close`, and existing visible controls instead of adding new pane operation paths.
- Use `ActionDispatcher` for user-triggered operations and confirmation gating.
- Use `ActivityEventStore` only for meaningful terminal events.
- Use runtime trace recorders for lifecycle details.
- Use `IbudoConfig` only for the narrow last-pane exit policy needed here.

## Testing And Evidence

Focused unit tests should cover:

- terminal context requested/effective cwd fallback
- default cwd fallback for missing, invalid, or non-local requested cwd
- split-created terminal records inherit last focused terminal-like effective cwd
- new workspace tabs inherit previous terminal-like effective cwd
- runtime registry idempotency by `PaneContentID`
- destroyed handles cannot be recreated by late window/resize callbacks
- close destroys a terminal handle exactly once
- moving/splitting/maximizing/tab switching does not destroy or recreate the handle
- shell-exit close bypasses confirmation
- last-pane `new_terminal` creates a fresh pane content ID in the same slot
- `close_workspace_tab` closes only when another tab remains, otherwise preserves the predefined workspace
- activity and trace records are redacted and low-volume
- module-boundary descriptors keep GhosttyKit/GhosttyTerminal/libghostty isolated to `IbudoTerminalRuntime`

App-shell and integration tests should cover:

- terminal panes render terminal hosts instead of placeholders
- non-terminal pane kinds still render placeholders
- initial terminal host waits for window and non-zero size
- split right/down focuses the new terminal and prepares its handle
- pane close releases the handle and leaves no adoptable stale surface
- process exit routes through store focus restoration
- `ActionContextSnapshot` includes local cwd from requested terminal context

`libghostty-spm` backed runtime acceptance should cover:

- app launches with one interactive local terminal
- typed text appears before Enter
- Enter executes a command in the requested cwd
- split/focus churn sends input to the visible focused terminal, not a detached view
- resize does not produce blank or stale-frame regressions in manual testing
- closing a terminal releases its runtime handle
- `exit` closes the pane or replaces the last pane according to policy

Verification command shape:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Pure policy tests may use the fake/unavailable adapter. `terminal.02` is not complete until `libghostty-spm` runtime acceptance passes with real `GhosttyKit` and `GhosttyTerminal` linkage.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Terminal pane creates a shell at requested cwd. | Terminal pane records carry requested cwd; Ghostty-backed handles launch from that cwd with tested fallback behavior. |
| Surface waits for real window and non-zero size. | Host creation remains pending until AppKit window and backing size are valid. |
| Resize does not create blank or stale-frame regressions in manual testing. | Resize updates existing surfaces only and requires `libghostty-spm` runtime/manual evidence. |
| Closing pane releases terminal surface. | User close and runtime exit both release registry handles and retire destroyed surfaces. |
| Shell exit follows configured last-pane behavior. | `terminal.when_last_pane_exits` is added with `new_terminal` default and documented `close_workspace_tab` behavior. |
| Lifecycle transitions are logged or traced. | Terminal lifecycle spans and low-volume Activity Events are routed through completed diagnostics foundations. |

## Completion Tracker

This design is not completion evidence for `terminal.02` implementation. The task remains incomplete until implementation evidence proves the runtime exit criteria above.
