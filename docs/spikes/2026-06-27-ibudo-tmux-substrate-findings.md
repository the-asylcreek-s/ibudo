# Ibudo Tmux Substrate Spike Findings

Date: 2026-06-27
Status: Findings recorded; no final architecture decision

## Summary

Ibudo tried three tmux-backed terminal substrate shapes:

1. A visible tmux client rendered inside Ghostty.
2. A headless tmux control-mode bridge rendered through a plain text view.
3. A headless tmux control-mode bridge rendered through Ghostty host-managed IO.

The overall finding is mixed.

Tmux is still useful evidence for the mux direction. It gives Ibudo live process
state outside visible terminal views, stable pane identity, bounded history, and
text inspection through `capture-pane`.

But the control-mode renderer path has exposed a serious final-product risk:
replaying tmux pane output into another terminal renderer can create two terminal
protocol owners. Terminal response bytes can leak back into the shell or full
screen apps, and terminal state can drift between tmux, Ghostty, and the running
program.

The current result should stay a spike. It should not become the default terminal
backend yet.

## Original Problem

Ibudo can create multiple workspaces and tabs. The current Ghostty-backed runtime
retains terminal view/runtime state for hidden panes, so memory can grow with the
number of workspaces and tabs.

The working hypothesis was:

```text
many hidden terminal panes
  -> many retained Ghostty/AppKit surfaces and views
  -> high resident memory
```

The broader product goal was not only memory reduction. Ibudo also wants a way
for a human, CLI, or agent to inspect a tab's terminal text without taking a
screenshot.

## Attempt 1: Visible Tmux Client Inside Ghostty

Docs:

- `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-design.md`
- `docs/plans/2026-06-25-ibudo-tmux-substrate-spike.md`
- `docs/specs/2026-06-25-ibudo-tmux-substrate-spike-completion.md`

Runtime shape:

```text
Ibudo pane
  -> Ghostty view
    -> tmux attach-session
      -> tmux server
        -> shell/process
```

Backend:

```sh
IBUDO_TERMINAL_BACKEND=tmux
```

Tmux isolation:

```text
socket:  ibudo-spike
session: ibudo-spike
```

### What Worked

- The spike used one isolated tmux server/session instead of polluting the user's
  normal tmux state.
- Ibudo panes mapped to tmux windows/panes.
- Shell state lived in tmux, not only in the visible Ghostty view.
- `tmux capture-pane` proved text inspection without screenshots.
- Directional memory evidence was promising: the tmux-backed debug build used
  much less memory than the older visible Ghostty-heavy app sample. That
  comparison was not perfectly controlled because the processes were different
  builds and tab counts had to be compared carefully.

Useful commands:

```sh
tmux -L ibudo-spike list-windows -t ibudo-spike
tmux -L ibudo-spike list-panes -a
tmux -L ibudo-spike capture-pane -p -t <pane>
```

### What Failed

The visible terminal was a tmux client. That meant tmux could draw its own UI
inside Ibudo:

- tmux status bar;
- tmux activity/status strip;
- tmux pane/window chrome;
- tmux-controlled background behavior;
- visible opacity/background differences.

This proved that `tmux attach-session` inside Ghostty is not the final Ibudo
shape if Ibudo owns the app chrome and terminal presentation.

### Outcome

Useful as a memory and inspection proof.

Rejected as the final rendering architecture.

## Attempt 2: Headless Tmux Control Mode With Plain Text View

Docs:

- `docs/specs/2026-06-25-ibudo-headless-tmux-control-mode-substrate-design.md`
- `docs/plans/2026-06-25-ibudo-headless-tmux-control-mode-substrate.md`
- `docs/specs/2026-06-25-ibudo-headless-tmux-control-mode-substrate-completion.md`

Runtime shape:

```text
Ibudo pane
  -> tmux control-mode bridge
    -> tmux server/session/window/pane
      -> shell/process
  -> Ibudo plain text view
```

Backend:

```sh
IBUDO_TERMINAL_BACKEND=tmux-control
```

Tmux isolation:

```text
socket:  ibudo-control-spike
session: ibudo-control-spike
```

### What Worked

- A non-visual tmux control-mode client could attach to the isolated tmux server.
- `list-sessions`, `list-panes`, and `list-clients` showed live panes and a
  control-mode client.
- External `send-keys` plus `capture-pane` proved that panes were alive.
- Runtime traces showed `%output` arriving from tmux.
- This disproved the idea that control mode itself cannot work.

Useful commands:

```sh
tmux -L ibudo-control-spike list-sessions
tmux -L ibudo-control-spike list-panes -a -F '#{session_name}:#{window_id}:#{pane_id}:#{pane_width}x#{pane_height}:#{pane_current_command}:#{history_size}/#{history_limit}'
tmux -L ibudo-control-spike list-clients
tmux -L ibudo-control-spike capture-pane -peJ -t <pane>
```

### What Failed

The visible renderer was an AppKit text view, not a terminal emulator.

Consequences:

- blank or stale visible panes;
- ANSI/control sequence junk displayed as text;
- duplicated prompts and output;
- fragile input handling;
- poor focus behavior;
- no real cursor, alternate screen, erase, scroll region, OSC, or terminal mode
  semantics.

### Outcome

Control mode is viable as a protocol/substrate seam.

A plain text view is not viable as the visible terminal renderer.

## Attempt 3: Headless Tmux Control Mode With Ghostty Host-Managed Rendering

cmux comparison showed the right next experiment: do not render tmux control
output with a text view. Feed raw pane bytes into a real terminal renderer.

Ibudo already has a related Ghostty host-managed backend through:

- `vendor/libghostty-spm/Sources/GhosttyTerminal/InMemory/InMemoryTerminalSession.swift`
- `vendor/libghostty-spm/Patches/ghostty/0002-host-managed-io.patch`

Target shape:

```text
tmux %output bytes
  -> Ibudo tmux control bridge
  -> Ghostty host-managed surface
  -> Ghostty terminal parser and renderer
```

Input target:

```text
Ghostty host-managed input bytes
  -> Ibudo tmux control bridge
  -> tmux send-keys / paste-buffer
  -> shell/process
```

### What Worked

- The terminal rendered through Ghostty instead of a plain text view.
- Basic shell rendering worked better than the text-view attempt.
- The visible tmux status bar from attempt 1 was gone.
- This confirmed that Ghostty host-managed IO is the correct renderer direction
  if tmux remains the process/session substrate.

### What Failed

The screenshots from 2026-06-27 exposed a deeper flaw.

Observed symptoms:

- A visible `62;22;52c` response appeared in the shell prompt area. This looks
  like terminal device-attribute response data leaking into the application
  stream.
- A full-screen editor showed a visible DCS/XTGETTCAP-style response such as
  `^[P1+r...^[\` in the buffer/status area.
- One screenshot showed a mostly blank terminal with the cursor at an unexpected
  location, consistent with terminal state drift or incomplete screen seeding.

These are not normal shell output. They indicate that terminal protocol response
bytes from Ghostty can leak through the mirror boundary and become input or
visible text on the tmux side.

### Why This Matters

This is the important finding:

```text
tmux pane output replayed into Ghostty
  -> Ghostty behaves like a terminal and answers terminal queries
  -> Ibudo forwards Ghostty-generated bytes back to tmux
  -> shell/full-screen app receives terminal protocol replies as user input
```

That means the architecture has two terminal state machines:

- tmux's pane/screen/control-mode state;
- Ghostty's host-managed terminal state.

If Ibudo treats the Ghostty surface as both a renderer and a transparent input
source, terminal protocol ownership becomes ambiguous.

### Outcome

Ghostty host-managed rendering is better than the text view.

But the current tmux-control plus Ghostty-host-managed approach is not product
ready. It has protocol ownership and replay/mirror correctness risks.

## cmux Lessons

cmux does not use tmux as its core mux. It has a tmux integration path, especially
for remote tmux mirroring.

The useful lesson is how cmux handles that integration:

- tmux owns the remote session/panes;
- cmux parses tmux control-mode output as bytes;
- cmux feeds raw `%output` bytes into Ghostty manual IO;
- Ghostty renders terminal semantics;
- user input is sent to tmux with binary-safe mechanisms such as `send-keys -H`;
- paste uses paste-oriented tmux commands instead of replaying literal keypresses;
- resize uses the rendered Ghostty grid;
- initial screen seeding includes more than text: alternate screen, cursor,
  scroll region, DEC modes, mouse modes, keypad/application-cursor modes, and
  redraw behavior.

The key difference is that cmux's path is not a naive replay loop. It treats tmux
mirroring as a protocol boundary that needs explicit state sync and careful input
routing.

## Current Findings

### Confirmed

- A mux boundary is relevant to Ibudo's memory problem.
- Tmux can provide live process/session state outside visible Ghostty views.
- Tmux can provide text inspection without screenshots.
- A visible `tmux attach-session` client is the wrong final UI shape.
- Tmux control mode can work as a non-visual protocol seam.
- A plain text view is not a terminal renderer.
- Ghostty host-managed IO is the closest current renderer seam for a
  tmux-backed visible terminal.
- The current control-mode plus Ghostty renderer path can leak terminal protocol
  replies and drift terminal state.

### Not Proven

- That tmux-control can be made correct enough for Ibudo's default terminal UX.
- That memory remains bounded under realistic workspace/tab churn with the
  host-managed renderer path.
- That full-screen TUIs, Neovim, OSC 52, resize, mouse modes, alternate screen,
  and terminal capability queries behave correctly.
- That text inspection should come from tmux capture, Ghostty viewport reads, or
  both.

## Recommendation

Do not make `tmux-control` the default terminal backend yet.

Keep the tmux work as an opt-in spike and record the main risk as:

```text
terminal protocol ownership leaks through the mirror boundary
```

Before another ADR, decide which direction Ibudo wants to test next:

| Direction | Meaning | Risk |
| --- | --- | --- |
| Harden tmux-control mirroring | Keep tmux as substrate and add real byte parsing, state seeding, resize, input classification, and protocol-response filtering. | Complex and easy to get subtly wrong. |
| Use tmux for inspection/process proof only | Keep the findings, but do not use tmux-control for visible rendering yet. | Does not solve hidden live terminal UX by itself. |
| Build an Ibudo-owned mux | Ibudo owns PTYs, lifecycle, scrollback/capture, and renderer attachment rules directly. | More work, but cleaner protocol ownership. |
| Return to Ghostty lifecycle tuning | Avoid tmux as a visible substrate and focus on bounding retained views/surfaces. | May not preserve live hidden processes or rich inspection. |

The current evidence still supports the original intuition that Ibudo needs a mux
boundary. It no longer supports the simple version of that idea where tmux output
is replayed into Ghostty and all Ghostty-generated bytes are forwarded back to
tmux.

The next viable design must have one clear owner for terminal protocol semantics.
