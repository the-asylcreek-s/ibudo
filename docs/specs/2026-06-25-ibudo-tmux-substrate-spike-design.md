# Ibudo Tmux Substrate Spike Design

Date: 2026-06-25
Task: `terminal-runtime.tmux-substrate-spike`

## Brainstorm Result

Ibudo should explore a mux-like terminal runtime boundary, but the first step is a
spike, not a commitment to tmux or to an Ibudo-owned mux implementation.

The goal is running-app memory reduction. Text inspection remains part of the
spike because it is the main reason a mux boundary matters beyond view lifecycle
tuning.

This work does not change app-restart restore semantics. While Ibudo is running,
hidden terminal panes may keep live shell state outside visible Ghostty views.
After quit and reopen, existing storage restore behavior still launches fresh
terminal sessions from saved layout and context.

## Inputs Reviewed

- `docs/ibudo-decisions.md` for the decision that Ibudo should replace tmux for
  layout use cases, while process restore is not required initially.
- `docs/architecture-decisions/15-workspace-tab-and-pane-operations-architecture.md`
  for the boundary where Bonsplit owns layout and Ibudo owns product identity,
  runtime lifecycle, persistence, close policy, and diagnostics.
- `docs/architecture-decisions/26-user-managed-workspaces.md` for the existing
  mapping: workspace is the tmux-session equivalent, and workspace tab is the
  tmux-window equivalent.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md` for pane-owned terminal
  runtime handles keyed by `PaneContentID`, and for the current rule that hiding,
  tab switching, maximize, and SwiftUI disappearance do not destroy a handle.
- `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md` for fresh terminal
  launch restore and the exclusion of process, scrollback, command replay, and
  runtime-handle restore.
- Current source exploration of `WorkspaceStore`, `WorkspaceTabStore`,
  `RuntimeLaunchBootstrap`, `TerminalRuntimeRegistry`, `TerminalRuntimeAdapter`,
  and `GhosttyTerminalRuntimeAdapter`.
- Local tmux exploration using installed `tmux 3.6b`, including `list-panes`,
  `capture-pane`, control mode, and bounded `history-limit` behavior.

## Problem

Ibudo can create many workspaces and workspace tabs. Today, creating and selecting
those tabs can prepare and retain terminal runtime state, host views, and Ghostty
adapter handles until the pane, tab, or workspace is closed.

The memory hypothesis is:

```text
many hidden terminal panes
  -> many retained Ghostty/AppKit terminal surfaces and views
  -> high resident memory
```

This is not fully proven by source reading alone. The spike must measure real
resident memory before and after hidden terminal views are released.

## Decision

Create an env-gated tmux-backed terminal substrate spike:

```text
IBUDO_TERMINAL_BACKEND=tmux
```

The spike should test whether Ibudo can:

```text
create pane -> tmux owns shell state -> Ghostty attaches as a client
hide pane   -> Ghostty view is destroyed -> tmux shell keeps running
show pane   -> new Ghostty view attaches -> same live terminal is visible
inspect     -> Ibudo reads text through tmux capture-pane
```

Ibudo remains the source of truth for product identity and behavior:

- `WorkspaceID`
- `WorkspaceTabID`
- `PaneContentID`
- layout
- focus
- close policy
- actions
- session persistence

Tmux IDs are adapter metadata only. They must not become durable Ibudo identity.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Tune current Ghostty lifecycle only | Deferred | Lower integration risk, but current Ghostty seams do not prove a detached live-session model or text inspection. |
| Add tmux-backed substrate behind the terminal adapter | Selected for spike | Tmux already separates live session state from attached clients and exposes text inspection through `capture-pane`. |
| Build Ibudo-owned mux now | Rejected for now | It would require Ibudo to own PTYs, scrollback, capture, lifecycle, and renderer attachment semantics before proving the memory premise. |

## Scope

Included:

- Add an environment-gated backend path for local terminal panes.
- Map one Ibudo terminal pane to one tmux-managed live terminal object.
- Keep one isolated tmux server and one tmux session for the spike, regardless of
  how many Ibudo workspaces or tabs are created.
- Launch visible Ghostty terminal views as tmux clients attached to the mapped
  tmux object.
- Release hidden Ghostty host/view/surface state without killing the tmux session.
- Recreate Ghostty host/view/surface state when the pane becomes visible again.
- Add a narrow text inspection path backed by `tmux capture-pane`.
- Bound tmux scrollback with an explicit `history-limit`.
- Measure memory for the default Ghostty backend and the tmux backend.
- Count tmux server memory in all memory comparisons.
- Record enough diagnostics to prove attach, detach, reattach, capture, and cleanup.

Excluded:

- App-restart process restore.
- Durable tmux session restore after Ibudo quits.
- Replacing Ibudo workspace/tab/pane identity with tmux identity.
- Copying tmux UI concepts such as prefix keys, status line, window names, command
  prompt, or session grouping.
- SSH terminal substrate changes.
- Browser, file, Changes, or non-terminal pane lifecycle changes.
- General CLI implementation beyond the narrow inspection proof.
- A final ADR that commits to tmux or to an Ibudo-owned mux.

## Runtime Model

Default backend today:

```text
Ibudo pane record
  -> TerminalRuntimeRegistry entry
  -> Ghostty adapter handle
  -> Ghostty/AppKit view and surface
  -> shell process
```

Spike backend:

```text
Ibudo pane record
  -> TerminalRuntimeRegistry entry
  -> tmux mapping metadata inside the ibudo-spike session
  -> tmux server owns shell, PTY, screen, and scrollback
  -> Ghostty/AppKit view attaches only while visible
```

Hidden pane target state:

```text
Ibudo pane record
  -> tmux session still running
  -> no retained Ghostty host/view/surface for that pane
```

## Backend Selection

`IBUDO_TERMINAL_BACKEND=tmux` enables the spike backend.

Without the environment variable, existing Ghostty-backed behavior remains the
default. The spike must not change default user behavior.

The backend should sit behind the current terminal runtime adapter seam. If the
existing adapter protocol lacks operations needed for detach, reattach, or capture,
the spike may add narrow protocol methods, but only for the spike's lifecycle and
inspection proof.

## Tmux Mapping

Use a dedicated tmux socket namespace so the spike does not pollute the user's
normal tmux server:

```text
tmux -L ibudo-spike
```

Use one tmux session for the full spike:

```text
session name: ibudo-spike
```

For the spike, map each Ibudo terminal pane to one tmux window inside that
session. Store the window and pane IDs for attach, capture, and cleanup.

Store tmux runtime IDs as adapter metadata:

- tmux session ID
- tmux window ID
- tmux pane ID

These IDs are useful for attach and capture, but they are not persisted as Ibudo
restore identity.

## Lifecycle Rules

Prepare:

- If the `ibudo-spike` tmux server/session does not exist, create it.
- If the pane has no mapped tmux window, create one in `ibudo-spike` with the
  requested cwd and startup environment.
- Apply a bounded `history-limit`.
- Attach a Ghostty view to the mapped window inside `ibudo-spike`.

Hide:

- Detach or terminate the Ghostty client view for the hidden pane.
- Release the retained Ghostty host/view/surface state for that pane.
- Keep the tmux session running.
- Do not mutate the pane record as closed.

Show:

- Recreate the Ghostty host/view/surface.
- Attach to the existing mapped tmux window.
- Preserve Ibudo focus and layout behavior.

Close:

- Close policy remains Ibudo-owned.
- After close is allowed, kill the mapped tmux window and destroy any attached
  Ghostty view state.
- When the spike backend shuts down or the last mapped pane is closed, clean up
  the isolated `ibudo-spike` tmux server/session.

Failure:

- If tmux is missing or session creation fails, surface a terminal runtime failure
  in the pane and record diagnostics.
- Do not silently fall back to the default backend while the tmux backend is
  explicitly enabled. A silent fallback would invalidate memory evidence.

## Text Inspection

The spike adds a narrow terminal text inspection operation:

```text
capture pane text for PaneContentID
  -> find tmux mapping
  -> tmux capture-pane -p -t <tmux-pane-id> -S - -E -
  -> return bounded text
```

Inspection must work when no Ghostty view is attached.

The returned text is for explicit inspection only. It must not be written into
Activity Events, traces, or session restore payloads.

## Memory Measurement

The spike is successful only if memory evidence is measured, not inferred.

Measure at least:

- default backend after creating and visiting a representative number of terminal
  panes;
- default backend after hiding all but one visible tab or workspace;
- tmux backend after creating and visiting the same number of terminal panes;
- tmux backend after hiding all but one visible tab or workspace and releasing
  Ghostty views;
- tmux server resident memory for the same run.

Compare total terminal-session cost, not only Ibudo's app process:

```text
default total = Ibudo app process + child shells
tmux total    = Ibudo app process + tmux server + child shells
```

The exact command can be refined during implementation, but the evidence should
include resident memory from process inspection and a repeatable pane count.

## Acceptance Criteria

- With the default backend, memory remains high when many previously visible
  terminal panes are hidden.
- With the tmux backend, memory drops after hidden Ghostty views are released,
  even when tmux server memory is included.
- Hidden shell processes continue running after their Ghostty views are released.
- Re-selecting a hidden pane reattaches to the same live terminal state.
- `capture-pane` returns useful text for a hidden pane with no Ghostty view
  attached.
- Closing a pane kills the mapped tmux window.
- Quitting and reopening Ibudo still follows existing fresh-session restore
  semantics.
- Default backend behavior is unchanged when `IBUDO_TERMINAL_BACKEND` is unset.

## Risks

- Tmux client attachment inside Ghostty may not feel identical to a native shell.
- Destroying and recreating Ghostty views may introduce visible latency on tab or
  workspace selection.
- Total memory may move from Ibudo to tmux without a meaningful net reduction.
- Tmux may complicate terminal input, resize, environment, title, cwd, or metadata
  behavior.
- A one-session-per-pane mapping may be too simple for the final architecture, but
  it is acceptable for proving the lifecycle boundary.

## Follow-On Decision

After the spike, choose one:

| Outcome | Decision |
| --- | --- |
| Memory drops, interaction quality is acceptable, and inspection works | Design a real mux abstraction that can support tmux as one backend. |
| Memory drops, but interaction quality is poor | Keep the mux abstraction idea, but do not adopt tmux as the default substrate. |
| Memory does not drop meaningfully when tmux server memory is included | Do not pursue tmux for memory reduction; return to Ghostty/AppKit lifecycle and memory profiling. |
| Inspection works but memory does not improve | Treat text inspection as a separate CLI/control feature, not as justification for tmux substrate. |

## Completion

The spike is complete when it produces a short evidence report with:

- implementation scope;
- pane count and scenario used;
- default backend memory numbers;
- tmux backend memory numbers including tmux server memory;
- hidden-pane shell survival evidence;
- hidden-pane text capture evidence;
- reattach evidence;
- recommendation for whether to design the real mux abstraction.
