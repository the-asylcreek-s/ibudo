# Ibudo Headless Tmux Control-Mode Substrate Design

Date: 2026-06-25
Task: `terminal-runtime.tmux-control-mode-substrate-spike`

## Brainstorm Result

The first tmux substrate spike proved useful memory and text-inspection
properties, but it also proved the wrong visual shape for the final goal.

The implemented spike renders:

```text
Ibudo chrome/layout
  -> embedded Ghostty view
    -> tmux attach-session
      -> tmux server
        -> shell/process
```

That makes tmux part of the visible terminal UI. It can paint tmux status bars,
pane chrome, titles, terminal backgrounds, and other client-side presentation
inside Ibudo.

The next spike should answer a narrower question:

```text
Can Ibudo use tmux as a non-visual terminal substrate while Ibudo owns rendering?
```

This is still a spike, not an ADR. The decision after this work may be:

- tmux control mode is viable as the substrate.
- tmux is viable only for text inspection and process/session management.
- tmux is not the right final substrate, even though it remains useful evidence.

## Inputs Reviewed

- `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-design.md`
- `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-completion.md`
- `docs/specs/2026-06-16-ibudo-terminal-03-design.md`
- Current tmux-backed implementation:
  - `IbudoTerminalRuntime/Adapters/TmuxTerminalRuntimeAdapter.swift`
  - `IbudoTerminalRuntime/Tmux/TmuxSessionCoordinator.swift`
  - `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Local runtime evidence from installed `tmux 3.6b`.
- Local control-mode proof using `tmux -C attach-session`, which emitted
  `%output` records for pane output without rendering a tmux UI.

## Problem

Ibudo wants mux-like terminal behavior:

- hidden terminal panes keep live process state;
- app memory does not grow with retained Ghostty host views for every hidden tab;
- Ibudo can inspect terminal text by pane identity;
- Ibudo owns workspace, tab, pane, chrome, focus, shortcuts, persistence, and UI.

The attach-based tmux spike reduces Ibudo-owned view memory by moving shell state
into tmux, but it does this by rendering a tmux client inside Ghostty:

```text
Ghostty config contains: command = tmux ... attach-session ...
```

That path cannot be the final product shape if Ibudo should own rendering.

## Decision

Create a follow-up env-gated spike that talks to tmux through control mode and
does not render `tmux attach-session`.

Target shape:

```text
Ibudo pane record
  -> TerminalRuntimeRegistry entry
  -> tmux control bridge
    -> tmux server/session/window/pane
      -> shell/process
  -> Ibudo-owned renderer or inspection model
```

The control bridge may attach a tmux control-mode client:

```sh
tmux -L ibudo-control-spike -C attach-session -t ibudo-control-spike
```

That client is non-visual. It is allowed because it exposes protocol events such
as `%output` instead of drawing tmux UI into Ibudo.

The spike must not use this shape for visible panes:

```text
Ghostty view -> command = tmux attach-session
```

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Keep the attach-based tmux adapter | Rejected for final shape | It embeds a tmux UI inside Ibudo and causes visible opacity/chrome leakage. |
| Use tmux control mode as a non-visual substrate | Selected for spike | It preserves the tmux server/client split while exposing output, input, resize, lifecycle, and capture commands programmatically. |
| Build an Ibudo-owned PTY mux now | Deferred | It may be the final answer, but tmux control mode can test the substrate boundary faster. |
| Use tmux only for `capture-pane` while Ghostty owns visible PTYs | Deferred | It may help text inspection, but it does not prove hidden live process continuity for visible panes. |

## Scope

Included:

- Add a new env-gated backend for the control-mode spike.
- Use one isolated tmux socket and one tmux session for the spike.
- Map each Ibudo terminal pane to one tmux window or pane.
- Start and manage a non-visual tmux control-mode client.
- Parse tmux control-mode records enough to observe pane output.
- Send user input to tmux panes.
- Resize tmux panes to match Ibudo terminal grid dimensions.
- Capture visible text and scrollback for a pane without screenshots.
- Prove that no tmux status bar, tmux pane chrome, or tmux client UI is rendered
  in Ibudo.
- Compare memory against the default Ghostty backend and the attach-based tmux
  spike.
- Keep the existing attach-based spike env-gated and separate while this is
  evaluated.

Excluded:

- App-restart process restore.
- Durable tmux session restore after Ibudo quits.
- A production CLI.
- Replacing Ibudo workspace/tab/pane identity with tmux identity.
- Full terminal emulator implementation unless the spike proves it is necessary
  and records that as the recommendation.
- Non-terminal pane changes.
- SSH substrate changes.
- A final mux ADR.

## Backend Selection

Use a new backend value so this does not reuse the attach-based spike path:

```sh
IBUDO_TERMINAL_BACKEND=tmux-control
```

Default behavior remains unchanged when the variable is unset.

The attach-based backend remains:

```sh
IBUDO_TERMINAL_BACKEND=tmux
```

The two backends should not share assumptions about rendering. The attach backend
renders a tmux client. The control backend must not.

## Tmux Isolation

Use a dedicated socket and session:

```text
socket:  ibudo-control-spike
session: ibudo-control-spike
```

Commands use:

```sh
tmux -L ibudo-control-spike ...
```

This keeps the spike out of the user's normal tmux server and out of the
attach-based `ibudo-spike` server.

## Runtime Model

Attach-based spike:

```text
Ibudo pane
  -> tmux server owns shell state
  -> Ghostty renders a tmux client
```

Control-mode spike:

```text
Ibudo pane
  -> tmux server owns shell state
  -> tmux control bridge receives output and sends commands
  -> Ibudo decides how to inspect or render that state
```

Hidden pane target state:

```text
Ibudo pane record
  -> tmux pane still running
  -> no retained Ghostty host/view/surface for that pane
  -> control bridge can still capture or observe text
```

## Control-Mode Protocol Boundary

The control bridge owns one long-running tmux control-mode process.

Start:

```sh
tmux -L ibudo-control-spike -C attach-session -t ibudo-control-spike
```

Expected protocol records include:

```text
%begin ...
%end ...
%session-changed ...
%window-add ...
%window-close ...
%pane-died ...
%output %pane-id ...
```

The spike only needs a minimal parser:

- route `%output` by tmux pane ID;
- correlate command responses between `%begin` and `%end`;
- detect command failure;
- detect pane/window/session lifecycle events;
- preserve raw escape sequences for renderer experiments;
- produce plain text for inspection experiments.

The parser must not log terminal contents into diagnostics by default.

## Pane Lifecycle

Prepare:

1. Ensure the isolated tmux server and session exist.
2. Ensure the control-mode bridge is connected.
3. Create a tmux window or pane for the Ibudo `PaneContentID`.
4. Store tmux IDs as adapter metadata only:
   - tmux session ID
   - tmux window ID
   - tmux pane ID
5. Apply a bounded `history-limit`.
6. Capture an initial screen snapshot.

Show:

1. Mark the pane visible in Ibudo.
2. Resize the tmux pane to the visible terminal grid.
3. Attach the Ibudo-owned renderer or inspection view to the pane's control
   stream.
4. Do not launch `tmux attach-session` inside Ghostty.

Hide:

1. Release visible renderer/view state.
2. Keep the tmux pane running.
3. Keep enough adapter metadata to capture or re-show the pane.

Close:

1. Kill the mapped tmux window or pane.
2. Remove the `PaneContentID` mapping.
3. If no mappings remain, terminate the control bridge and kill the isolated
   tmux server.

## Input

The spike must prove input can be delivered without a visual tmux client.

Minimum commands:

```sh
send-keys -t %pane -l 'literal text'
send-keys -t %pane Enter
```

The spike should also evaluate:

- normal printable text;
- Enter, Tab, Escape, Backspace;
- arrow keys;
- Ctrl-key combinations;
- paste input.

If `send-keys` is too lossy for real keyboard input, record the limitation and
test tmux alternatives such as buffers and `paste-buffer`.

## Resize

The spike must prove Ibudo can control the terminal grid size without a visual
tmux client.

Candidate command:

```sh
resize-pane -t %pane -x <columns> -y <rows>
```

Acceptance requires tmux pane dimensions to match the visible Ibudo terminal
grid after pane show and window resize.

## Text Inspection

The spike must keep text inspection as a first-class goal.

Candidate command:

```sh
capture-pane -p -e -J -t %pane -S - -E -
```

The inspection result should support:

- current visible screen;
- bounded scrollback;
- hidden panes;
- plain text extraction;
- optional ANSI-preserving extraction for future rich inspection.

Captured text should not be written to runtime traces by default.

## Rendering Boundary

The hardest question is rendering.

The spike must answer whether Ibudo can render tmux-owned terminal output without
rendering tmux's own UI.

Acceptable proof paths:

1. Feed tmux control-mode output into an Ibudo-owned terminal screen model.
2. Use a libghostty/Ghostty API that can render externally supplied terminal
   output without launching its own shell process.
3. Prove text inspection and hidden process continuity, then explicitly conclude
   that rendering requires an Ibudo-owned terminal model or a different backend.

Unacceptable proof path:

```text
Ghostty launches tmux attach-session and displays tmux UI.
```

The screenshot regression from the attach spike is evidence that this path leaks
substrate presentation into Ibudo.

## Diagnostics

Add trace events that prove protocol behavior without logging terminal content:

```text
terminal.tmux_control.bridge_started
terminal.tmux_control.bridge_failed
terminal.tmux_control.pane_created
terminal.tmux_control.output_observed
terminal.tmux_control.input_sent
terminal.tmux_control.resize_applied
terminal.tmux_control.capture_succeeded
terminal.tmux_control.capture_failed
terminal.tmux_control.pane_closed
terminal.tmux_control.bridge_stopped
```

Trace attributes may include:

- `backend.name=tmux-control`
- sanitized tmux session/window/pane IDs
- byte counts
- grid size
- diagnostic code

Trace attributes must not include terminal output text.

## Memory Measurement

Measure the control-mode backend against both existing baselines:

```text
default Ghostty backend
attach-based tmux backend
headless tmux control-mode backend
```

For the control-mode backend, count:

```text
IbudoDebug RSS
+ tmux server RSS
+ tmux control bridge RSS
+ live shell/process RSS
```

For the attach-based backend, count:

```text
IbudoDebug RSS
+ tmux server RSS
+ live shell/process RSS
+ any rendered tmux client process RSS
```

The report should include at least:

- pane count;
- workspace count;
- visible pane count;
- hidden pane count;
- tmux history limit;
- whether a control bridge is attached;
- whether any visual tmux clients are attached;
- app footprint from Activity Monitor or `vmmap -summary`;
- process RSS from `ps`.

The memory result should be treated as directional unless the pane count and
interaction sequence are controlled across all three backends.

## Acceptance Criteria

The spike is successful if all of these are true:

- Default Ibudo launch is unchanged.
- `IBUDO_TERMINAL_BACKEND=tmux-control` uses the isolated control socket/session.
- No visible Ghostty configuration contains `command = tmux ... attach-session`.
- `tmux -L ibudo-control-spike list-clients` shows only non-visual/control usage
  required by the bridge, not app-rendered tmux clients.
- Ibudo can create at least two visible panes backed by tmux.
- Ibudo can hide a pane, keep its shell alive, and later inspect its text.
- Ibudo can send input to a hidden or visible tmux pane.
- Ibudo can resize the tmux pane to match the visible grid.
- Screenshots show no tmux status bar, no tmux pane chrome, and no opacity
  regression attributable to a rendered tmux client.
- Memory is measured as:

```text
IbudoDebug RSS
+ tmux server RSS
+ control bridge RSS
```

- The memory comparison includes:
  - default Ghostty backend;
  - attach-based tmux backend;
  - control-mode tmux backend.

## Risks

- Tmux control mode may expose output events, but not enough state for
  product-quality rendering.
- The current Ghostty integration may be tied to `.exec` and may not accept
  externally supplied terminal output.
- Input through `send-keys` may be too lossy for real interactive terminal use.
- Control-mode parsing may become a terminal-emulator project in disguise.
- Long-running control bridges need async execution, timeouts, backpressure, and
  crash recovery.
- Counting only Ibudo RSS would overstate the memory win if tmux, shells, or the
  bridge grow substantially.

## Rejection Criteria

Reject tmux control mode as the final substrate if the spike proves any of these:

- A visual tmux client is required for correct interactive behavior.
- Control-mode output cannot be mapped reliably to Ibudo pane identity.
- Input translation is too lossy for normal terminal use.
- Resize behavior cannot match Ibudo's visible terminal grid.
- Rendering requires duplicating too much terminal-emulator behavior without a
  reusable renderer API.
- Memory savings disappear after counting tmux server and control bridge memory.
- The bridge introduces blocking UI behavior that cannot be fixed with a bounded
  async process boundary.

## Open Questions

- Can the current Ghostty/libghostty integration render externally supplied PTY
  output, or is it tied to launching its own `.exec` backend?
- Should Ibudo maintain one control-mode bridge for the whole tmux session, or
  one bridge per visible window?
- Does tmux emit enough output for hidden panes when no visual client is attached,
  or should the control bridge stay attached for the app lifetime?
- What is the right terminal screen model if Ghostty cannot render external
  output?
- How much scrollback should tmux keep for inspection before memory savings
  become uninteresting?
- Should control-mode output be parsed into plain text only, ANSI-rich text, or a
  full terminal cell grid?

## Suggested Local Proof Commands

Create a scratch session:

```sh
tmux -L ibudo-control-spike kill-server 2>/dev/null || true
tmux -L ibudo-control-spike new-session -d -s ibudo-control-spike -x 120 -y 40 zsh
tmux -L ibudo-control-spike -C attach-session -t ibudo-control-spike
```

Inside control mode:

```text
list-panes -a -F "#{pane_id} #{pane_width}x#{pane_height} #{pane_current_command}"
send-keys -t %0 -l "echo CONTROL_OK"
send-keys -t %0 Enter
capture-pane -p -e -J -t %0 -S -10 -E -
resize-pane -t %0 -x 160 -y 50
```

Expected evidence:

```text
%output %0 ...
CONTROL_OK
```

Cleanup:

```sh
tmux -L ibudo-control-spike kill-server
```

## Recommendation Boundary

Do not write a mux ADR from the attach-based spike alone.

Write the ADR only after this control-mode spike answers:

```text
Can tmux be a non-visual substrate while Ibudo owns rendering and inspection?
```

If yes, the ADR can describe a tmux-backed mux substrate. If no, the ADR should
use tmux as evidence for requirements and recommend an Ibudo-owned mux or a
different terminal substrate.

## Completion Evidence

The completion note for this spike should record:

- build command and result;
- launch command and environment;
- tmux socket/session/window/pane inventory;
- control-mode protocol sample showing `%output` for a pane;
- input proof;
- resize proof;
- text capture proof;
- screenshot evidence showing no tmux UI leakage;
- memory comparison across the three backend shapes;
- cleanup commands and result;
- tests run and result;
- explicit recommendation for or against a tmux-backed mux ADR.
