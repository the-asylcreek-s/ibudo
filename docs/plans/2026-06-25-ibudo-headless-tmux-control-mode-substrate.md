# Ibudo Headless Tmux Control-Mode Substrate Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing
> before moving to the next one.

**Goal:** Prove whether tmux can be a non-visual terminal substrate for Ibudo:
tmux owns live process/session/screen state, while Ibudo owns rendering,
inspection, layout, focus, and chrome.

**Architecture:** Build a new env-gated backend,
`IBUDO_TERMINAL_BACKEND=tmux-control`, separate from the attach-based tmux spike.
Use `tmux -L ibudo-control-spike` with one session named
`ibudo-control-spike`. Communicate with tmux through control mode and normal tmux
commands. Do not render `tmux attach-session` inside Ghostty.

**Tech Stack:** Swift 6, AppKit, tmux 3.6b control mode, SwiftPM tests, Xcode
component tests, repo `just` recipes.

**Source Spec:**
`docs/specs/2026-06-25-ibudo-headless-tmux-control-mode-substrate-design.md`

---

## Repo Reconciliation

- The attach-based spike already added the useful seams:
  - `TerminalHostReleasingAdapter`
  - `TerminalTextCapturingAdapter`
  - `TerminalRuntimeRegistry.releaseHostView(for:)`
  - `TerminalRuntimeRegistry.captureText(for:)`
  - `TmuxCommandRunner`
  - `TmuxSessionCoordinator`
  - `TmuxTerminalRuntimeAdapter`
  - `IBUDO_TERMINAL_BACKEND=tmux`
- The new backend must not reuse `TmuxTerminalRuntimeAdapter`'s rendering path,
  because that adapter appends `command = tmux ... attach-session` to Ghostty
  config.
- `RuntimeLaunchBootstrap.defaultTerminalRuntimeAdapter(environment:)` is the
  backend-selection point.
- `BonsplitWorkspaceTabSurfaceRegistry.transitionSelection(...)` and
  `BonsplitWorkspaceTabSurface.setActive(false)` already release hidden terminal
  hosts through the runtime bootstrap path.
- New pure runtime files under `IbudoTerminalRuntime/` and SwiftPM tests under
  `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/` are the preferred first
  coverage surface.
- Avoid new Xcode test files unless needed. If adding Xcode test files, update
  `project.yml` and run `just generate`.

## File / Ownership Map

- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlRecord.swift`
  Owns parsed control-mode protocol records.
- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlParser.swift`
  Owns incremental parsing for `%begin`, `%end`, `%output`, lifecycle records,
  and unknown records.
- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlBridge.swift`
  Owns a testable bridge interface for sending commands and receiving records.
- Create: `IbudoTerminalRuntime/TmuxControl/ProcessTmuxControlBridge.swift`
  Owns the production long-running `tmux -C attach-session` process.
- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlSessionCoordinator.swift`
  Owns the `ibudo-control-spike` socket/session/pane mapping and command routing.
- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlScreenBuffer.swift`
  Owns minimal plain-text output buffering for the spike view and inspection.
- Create: `IbudoTerminalRuntime/Adapters/TmuxControlTerminalRuntimeAdapter.swift`
  Owns the env-gated control-mode backend.
- Create: `IbudoTerminalRuntime/Adapters/TmuxControlTerminalView.swift`
  Owns the minimal Ibudo-rendered AppKit view for the spike.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Adds `IBUDO_TERMINAL_BACKEND=tmux-control`.
- Modify: `IbudoTerminalRuntime/Tmux/TmuxCommandRunner.swift`
  Only if the control bridge can reuse small command/result utilities cleanly.
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlParserSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlSessionCoordinatorSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlTerminalRuntimeAdapterSwiftPMTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  Only if existing backend-selection or visibility-release component coverage
  needs the new backend value.
- Create after implementation:
  `docs/specs/2026-06-25-ibudo-headless-tmux-control-mode-substrate-completion.md`

## Local Command Policy

Use repo `just` recipes where possible. In this environment, do not pass tool
approval overrides; run the commands directly.

Required verification shapes:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just build-for-testing IbudoComponentTests
git diff --check
```

Run `just generate` only if `project.yml` membership changes.

Clean up live spike state after manual runs:

```sh
tmux -L ibudo-control-spike kill-server 2>/dev/null || true
launchctl unsetenv IBUDO_TERMINAL_BACKEND
```

## Task 1: Add A Minimal Tmux Control-Mode Parser

**Goal:** Parse enough of tmux control mode to route output, correlate command
responses, and detect lifecycle events without logging terminal text.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlRecord.swift`
- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlParser.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlParserSwiftPMTests.swift`

**Contract Delta:**

- Represent at least:
  - `%begin <timestamp> <command-number> <flags>`
  - `%end <timestamp> <command-number> <flags>`
  - `%error <timestamp> <command-number> <flags>`
  - `%output %pane-id <escaped-bytes>`
  - `%session-changed ...`
  - `%window-add ...`
  - `%window-close ...`
  - `%pane-died ...`
  - unknown records
- Decode tmux control output enough for tests and the spike view.
- Preserve raw output payload separately from any plain-text projection.
- Keep parser state independent of AppKit and process execution.

**Required Evidence:**

- Failing tests first:
  - parses `%output %0 CONTROL_OK`;
  - parses command begin/end records and command number;
  - preserves unknown records;
  - handles partial line delivery across parser calls;
  - does not require terminal output to appear in diagnostics.

**Do Not Change:**

- Existing `TmuxTerminalRuntimeAdapter`.
- Existing attach backend behavior.

**Replan If:**

- tmux control-mode escaping is complex enough that parser correctness cannot be
  bounded for the spike. In that case, limit the parser to raw record routing and
  record the limitation in the completion note.

## Task 2: Add A Testable Control Bridge

**Goal:** Own a long-running non-visual tmux control client behind a fakeable
bridge interface.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlBridge.swift`
- Create: `IbudoTerminalRuntime/TmuxControl/ProcessTmuxControlBridge.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlSessionCoordinatorSwiftPMTests.swift`

**Contract Delta:**

- Add a bridge protocol with operations equivalent to:
  - start isolated control client;
  - send command line;
  - receive parsed records;
  - stop bridge;
  - expose bridge state for debug snapshots.
- Production bridge starts:

```sh
tmux -L ibudo-control-spike -C attach-session -t ibudo-control-spike
```

- Production bridge reads stdout asynchronously and parses records.
- Production bridge must not block the main actor waiting for tmux output.
- Production bridge must not include terminal output text in traces.

**Required Evidence:**

- SwiftPM tests with a fake bridge:
  - command send records command text;
  - output callbacks route records to subscribers;
  - stop prevents further command sends or marks them failed;
  - bridge failure returns typed runtime failure.

**Implementation Guidance:**

- Keep this bridge small. It is a spike transport, not the final protocol layer.
- Use a fake bridge for nearly all tests.
- Use manual runtime evidence for the real `Process` path.

**Replan If:**

- Long-running process ownership requires broad lifecycle changes in
  `TerminalRuntimeRegistry`. The bridge should stay internal to the control-mode
  adapter/coordinator.

## Task 3: Add The Control Session Coordinator

**Goal:** Map Ibudo pane identity to tmux session/window/pane identity using the
headless control socket and session.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlSessionCoordinator.swift`
- Reuse: `IbudoTerminalRuntime/Tmux/TmuxCommandRunner.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlSessionCoordinatorSwiftPMTests.swift`

**Contract Delta:**

- Use:

```text
socket:  ibudo-control-spike
session: ibudo-control-spike
```

- Store in-memory mapping:
  - `PaneContentID`
  - tmux session ID
  - tmux window ID
  - tmux pane ID
  - latest grid size
- Create the first session/window if missing.
- Create additional windows or panes for additional Ibudo terminal panes.
- Apply bounded `history-limit`.
- Start the control bridge after the session exists.
- Send commands through the bridge when command-response behavior matters.
- Use one-shot `tmux` commands through `TmuxCommandRunner` for simple inventory
  and capture commands where that is simpler and safer.
- Cleanup kills only the isolated `ibudo-control-spike` server when the
  coordinator owns it and no mapped panes remain.

**Required Evidence:**

- Failing SwiftPM tests first:
  - first pane creates isolated session and starts bridge;
  - second pane reuses session and creates another mapped tmux object;
  - mappings are keyed by `PaneContentID`, not workspace/tab labels;
  - capture targets the stored tmux pane ID;
  - close kills only the mapped tmux object;
  - last close stops bridge and kills the isolated server;
  - stale command failure returns `terminalRuntimeUnavailable`.

**Do Not Change:**

- App restart restore semantics.
- Persistent storage payloads.
- User's default tmux server.

**Replan If:**

- tmux panes cannot produce useful `%output` unless a control client is attached
  before pane creation. If so, move bridge start before window creation and
  update tests.

## Task 4: Add A Minimal Ibudo-Owned Screen Buffer

**Goal:** Display and inspect control-mode output without rendering tmux UI.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/TmuxControl/TmuxControlScreenBuffer.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlTerminalRuntimeAdapterSwiftPMTests.swift`

**Contract Delta:**

- Maintain a bounded text buffer per tmux pane.
- Append `%output` payloads to the buffer.
- Produce:
  - raw output for diagnostic-free adapter internals;
  - plain text for the spike view;
  - byte counts for traces;
  - bounded capture text for `TerminalTextCapturingAdapter`.
- Strip or normalize ANSI/control sequences only enough for the spike view.
  Do not claim this is a full terminal emulator.

**Required Evidence:**

- Tests:
  - appends output by pane ID;
  - bounds stored text;
  - produces plain text without leaking raw terminal output into trace attributes;
  - keeps independent buffers for two panes.

**Implementation Guidance:**

- This buffer is a proof surface. Keep it intentionally small.
- If full rendering becomes necessary, record that as a finding instead of
  building a full emulator during this spike.

## Task 5: Add The Control-Mode Runtime Adapter And View

**Goal:** Selectable panes can be prepared, shown, hidden, captured, resized, and
closed through tmux control mode without launching a visual tmux client.

**Files / Ownership:**

- Create: `IbudoTerminalRuntime/Adapters/TmuxControlTerminalRuntimeAdapter.swift`
- Create: `IbudoTerminalRuntime/Adapters/TmuxControlTerminalView.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TmuxControlTerminalRuntimeAdapterSwiftPMTests.swift`

**Contract Delta:**

- Adapter conforms to:
  - `TerminalRuntimeAdapter`
  - `TerminalHostReleasingAdapter`
  - `TerminalTextCapturingAdapter`
  - `TerminalRuntimeTraceReportingAdapter`
- `prepare(_:)` creates or reuses the tmux mapping and subscribes to output.
- `hostView(for:)` returns an Ibudo-owned AppKit view backed by the plain text
  screen buffer.
- `releaseHostView(for:)` releases only visible view state.
- `captureText(for:)` returns tmux `capture-pane` text or screen-buffer text,
  whichever the coordinator proves reliable for hidden panes.
- `resize(_:to:scale:)` converts AppKit size to a terminal grid and sends
  `resize-pane`.
- `destroy(_:)` kills the mapped tmux pane/window and clears buffers.
- `debugSnapshot(for:)` exposes state and sanitized tmux IDs, not terminal text.

**Required Evidence:**

- Tests:
  - prepare records mapping and returns a live or pending state;
  - host view is not Ghostty-backed and contains no attach command config;
  - output records update the pane buffer/view model;
  - release is non-destructive;
  - host after release reuses the same tmux mapping;
  - capture works for hidden pane mapping;
  - resize sends the expected tmux grid command;
  - destroy closes the mapped tmux object;
  - failure traces include `backend.name=tmux-control` and no terminal text.

**Do Not Do:**

- Do not append `command = tmux ... attach-session`.
- Do not create a Ghostty terminal view for this backend unless it can render
  externally supplied output without launching tmux UI.
- Do not present this view as product-ready terminal emulation.

**Replan If:**

- The plain-text view cannot satisfy the "two visible panes backed by tmux"
  proof. In that case, narrow visible proof to inspection surfaces and record
  rendering as unresolved.

## Task 6: Wire Backend Selection And Visibility Integration

**Goal:** `IBUDO_TERMINAL_BACKEND=tmux-control` selects the new adapter and uses
the existing hidden-host release path.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
  only if needed for focused coverage.
- Modify: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
  only if needed for focused coverage.

**Contract Delta:**

- Backend selection:

```swift
IBUDO_TERMINAL_BACKEND=tmux-control -> TmuxControlTerminalRuntimeAdapter()
IBUDO_TERMINAL_BACKEND=tmux         -> TmuxTerminalRuntimeAdapter()
unset / other supported defaults    -> existing behavior
```

- Unknown backend values should keep current behavior unless the existing tmux
  spike already defines stricter semantics. Do not silently fall back for the
  explicit `tmux-control` backend if initialization fails at runtime.
- Hidden workspace/tab transitions should keep using
  `TerminalRuntimeRegistry.releaseHostView(for:)`.

**Required Evidence:**

- Component tests, preferably by modifying existing test files:
  - backend env selects `tmux-control`;
  - default env remains Ghostty/headless test default as appropriate;
  - tab selection release still routes through registry release.

**Verification:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
```

## Task 7: Manual Runtime Proof

**Goal:** Gather direct evidence that tmux is headless and Ibudo is not rendering
tmux UI.

**Manual Launch:**

```sh
tmux -L ibudo-control-spike kill-server 2>/dev/null || true
launchctl setenv IBUDO_TERMINAL_BACKEND tmux-control
open -n ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app
```

**Evidence Commands:**

```sh
tmux -L ibudo-control-spike list-sessions
tmux -L ibudo-control-spike list-panes -a -F '#{session_name}:#{window_id}:#{pane_id}:#{pane_width}x#{pane_height}:#{pane_current_command}:#{history_size}/#{history_limit}'
tmux -L ibudo-control-spike list-clients -F '#{client_name} #{client_session} #{client_width}x#{client_height} #{client_tty}'
tmux -L ibudo-control-spike capture-pane -p -e -J -t %0 -S -20 -E -
```

**Runtime Checks:**

- Create at least two terminal panes/tabs.
- Type into a visible pane and verify `%output` or capture text.
- Hide a pane, run a long-lived command, then capture text while hidden.
- Resize the Ibudo window and verify tmux pane dimensions change.
- Confirm screenshots show:
  - no tmux status bar;
  - no tmux pane chrome;
  - no opacity regression attributable to rendered tmux UI.

**Cleanup:**

```sh
launchctl unsetenv IBUDO_TERMINAL_BACKEND
tmux -L ibudo-control-spike kill-server 2>/dev/null || true
```

## Task 8: Memory Measurement

**Goal:** Compare memory across default Ghostty, attach-based tmux, and headless
control-mode tmux under the same interaction sequence.

**Backends:**

```text
default:      IBUDO_TERMINAL_BACKEND unset
attach tmux:  IBUDO_TERMINAL_BACKEND=tmux
control tmux: IBUDO_TERMINAL_BACKEND=tmux-control
```

**Collect:**

```sh
pgrep -fl 'Ibudo|tmux|zsh|bash'
ps -axo pid,rss,comm | grep -E 'Ibudo|tmux|zsh|bash'
vmmap -summary <IbudoDebug-pid>
```

For tmux backends also collect:

```sh
tmux -L ibudo-spike list-panes -a -F '#{pane_id} #{pane_pid} #{pane_current_command} #{history_size}/#{history_limit}' 2>/dev/null || true
tmux -L ibudo-control-spike list-panes -a -F '#{pane_id} #{pane_pid} #{pane_current_command} #{history_size}/#{history_limit}' 2>/dev/null || true
```

**Report:**

- workspace count;
- tab count;
- visible pane count;
- hidden pane count;
- app RSS/footprint;
- tmux server RSS;
- control bridge RSS;
- shell/process RSS;
- total counted RSS;
- whether any visual tmux clients are attached.

## Task 9: Completion Note And Recommendation

**Goal:** Record what the spike proved and whether it supports a tmux-backed mux
ADR.

**Files / Ownership:**

- Create:
  `docs/specs/2026-06-25-ibudo-headless-tmux-control-mode-substrate-completion.md`

**Completion Evidence Must Include:**

- build command and result;
- launch command and environment;
- tmux socket/session/window/pane inventory;
- control-mode protocol sample showing `%output`;
- input proof;
- resize proof;
- hidden-pane capture proof;
- screenshot evidence summary;
- memory comparison;
- cleanup result;
- tests run and result;
- recommendation:
  - proceed to tmux-backed mux ADR;
  - keep tmux only for inspection/session experiments;
  - or pivot toward an Ibudo-owned mux.

## Final Verification

Run:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just build-for-testing IbudoComponentTests
git diff --check
```

If Xcode test runners hang after a successful build, preserve that as runner
instability, keep the SwiftPM and build-for-testing evidence, and record the
focused runner state in the completion note.

## Replan Triggers

Replan before continuing if any of these happen:

- tmux control mode cannot reliably emit output for hidden panes;
- input requires a visual tmux client;
- `resize-pane` cannot match Ibudo's visible grid;
- a usable visible proof requires a full terminal emulator;
- the control bridge blocks main-actor UI paths;
- memory savings disappear after counting tmux, shells, and the bridge;
- the only working route reintroduces `tmux attach-session` inside Ghostty.
