# Terminal Shell Integration

> **Updated 2026-12-23:** Managed SSH panes are server terminals too. The server owns
> their PTY, `ssh` processes and remote helpers, not the app. The server also owns the
> close rule: closing a pane with a live managed connection asks for confirmation.
> Quitting the app does not ask, and the connection stays up. This replaces the app-owned
> PTY and close policy below.

Status: agreed. Local terminal behavior updated for the bundled server on 2026-11-11.

- Pane actions create and explicitly close local terminals; the server owns their PTYs and process lifetime.
- SwiftUI/AppKit view mounting does not own terminal lifecycle.
- Local terminal panes use native Ghostty surfaces fed by the bundled server, which owns the canonical headless Ghostty terminal state.
- Managed SSH still uses an app-owned host PTY and remote context; it has not moved to the local terminal server.
- Surface creation waits for a real window and non-zero pane size.
- Surface destruction happens only when the pane closes, the app shuts down, or the pane is explicitly replaced.
- Terminal process exit closes the pane tab.
- There is no exited-pane state day one.
- Open local panes reattach by persisted pane ID. Server loss triggers shell recreation; managed SSH panes reconnect from saved context.
- Shell integration is used for app coordination, not command intelligence.
- Ghostty/libghostty runtime events are the first source for local terminal metadata.
- Ibudo shell hooks are deferred until a specific missing signal is proven.

Lifecycle states:

| State | Meaning |
| --- | --- |
| `pending_surface` | Pane exists, but the native terminal surface is not ready yet. |
| `running` | Native surface is attached. Local server connection/recovery status is tracked separately; this state alone does not prove a shell is running. |
| `destroyed` | Pane closed and the native surface was released. |

Terminal context:

```text
TerminalContext
  pane_tab_id
  pane_tab_index
  kind: terminal | ssh_terminal
  requested_cwd
  reported_cwd
  effective_cwd
  program_title
  custom_title
  title_source: program | custom
  focus_state
  shell_integration_status
  surface_status
```

Cwd model:

| Field | Meaning |
| --- | --- |
| `requested_cwd` | Directory used to start the pane. |
| `reported_cwd` | Latest cwd reported by shell integration. |
| `effective_cwd` | `reported_cwd ?? requested_cwd`. |

Cwd rules:

- Panels use `effective_cwd` from the focused terminal/SSH pane.
- New terminal panes inherit `effective_cwd` from the previously focused terminal/SSH pane.
- New workspace tabs inherit `effective_cwd` from the previously focused terminal/SSH pane.
- Local restore supplies the saved `effective_cwd` as a fallback launch directory. An existing server terminal ignores it and keeps its live cwd. New or recreated shells use the validated directory. SSH retains its saved remote context.
- If no cwd signal has arrived, Ibudo uses `requested_cwd`.
- Invalid or unavailable cwd reports do not break terminal usage.

Remote cwd:

| Kind | Shape |
| --- | --- |
| Local | `/Users/asyl/Documents/t` |
| SSH | `ssh://host/home/asyl/project` |

- SSH cwd is structured remote context, not a local path string.
- Remote cwd-dependent panels use the remote helper where available.
- If remote context is unavailable, cwd-dependent panels show remote context unavailable.

Title model:

| Source | Rule |
| --- | --- |
| Program title | Updates pane title when no custom pane title is set. |
| Custom pane title | Wins over program title. |
| Folder name | Names a local terminal that has neither title. `~` for home. |
| Workspace tab title | Uses workspace tab custom title, then workspace tab fallback title. |

- Title updates should be coalesced or debounced.
- Empty title reports are ignored, and so is the title a terminal reset clears.
- A program's title ends with its command, as marked by OSC 133 C and D. Once any shell in the terminal sets a title outside a command, titles are the shell's to replace and none is ended for the rest of the terminal's life. That includes a nested shell, because the marks do not say which shell sent them.
- A title that only repeats the folder's path ends the last title.
- Pane and workspace tab indexes remain visible enough to disambiguate duplicate titles.

Focus model:

- Ghostty focus events update the focused pane.
- Focused terminal/SSH pane drives right-sidebar panel scope.
- Focused terminal/SSH pane drives composer target selection.
- Focusing file preview, Diff panes, or other non-terminal panes does not retarget cwd-dependent panels unless that pane has explicit cwd semantics.

Shell integration scope:

| Capability | Day one |
| --- | --- |
| cwd tracking | yes |
| title tracking | yes |
| focus tracking | yes |
| process exit closes pane | yes |
| command finished tracking | no product behavior |
| command duration/status | no |
| shell prompt parsing | no |
| command history capture | no |
| automatic command detection | no |
| terminal progress events | capture if Ghostty exposes them; no major UI |
| desktop notifications | capture only through Ibudo notification rules |

Signals:

| Signal | Source | Used for |
| --- | --- | --- |
| cwd | Ghostty pwd / OSC 7-style event | panels, inheritance, breadcrumb, restore |
| title | Ghostty set-title event | pane title |
| focus | Ghostty focus event | composer target, active pane, panels |
| process exit | Ghostty close/child-exited/command-finished event | close pane |
| progress | Ghostty progress event | captured/debuggable, no major day-one UI |
| desktop notification | Ghostty notification event | filtered by Ibudo notification rules |

Process exit behavior:

| Event | Behavior |
| --- | --- |
| Local shell exits | Close the pane tab. |
| SSH session exits | Close the pane tab. |
| One-shot terminal command exits | Not a day-one launch type. |
| Last pane exits | Follow `terminal.when_last_pane_exits`. |

Last-pane exit setting:

```toml
[terminal]
when_last_pane_exits = "close_workspace_tab"
```

| Value | Result |
| --- | --- |
| `new_terminal` | Replace the last exiting pane with a fresh terminal pane in the same workspace tab. |
| `close_workspace_tab` (default) | Close the workspace tab when its last pane exits or is closed with `pane.close`. A workspace's only tab stays and gets a fresh terminal on exit. |

Close confirmations:

| Situation | Confirm? |
| --- | --- |
| User closes a local pane | Confirm when the server reports a started, busy terminal. |
| User closes a managed SSH pane | Use the app-owned SSH close policy. |
| User runs `exit` | No. |
| SSH session exits | No. |
| App quits with active panes | Local server terminals survive and do not require quit confirmation. Managed SSH panes still use their close preflight. |
| Last pane exits | No. |

Ibudo does not define long-running-command thresholds.

Launch model:

| Launch type | Day one |
| --- | --- |
| Default local shell | yes |
| Local shell at cwd | yes |
| SSH session | yes |
| One-shot command panes | no |
| Restart exited panes | no |
| Local process reattachment | yes, while the server survives |
| Local screen and scrollback replay | yes, from the live server |
| Durable process or scrollback recovery after server restart | no; lost shells are recreated |

Configuration inheritance:

| Config area | Ibudo behavior |
| --- | --- |
| Font | Read from Ghostty config where possible; Ibudo setting can override. |
| Theme/colors | Read Ghostty theme initially; Ibudo app theme can override app-wide. |
| Cursor style | Read from Ghostty config where possible. |
| Opacity/blur | Ibudo-owned app-wide config. |
| Shell integration | Ghostty/libghostty first; Ibudo hooks only when needed. |
| Keybindings | Ibudo keymap owns app actions; unclaimed terminal bindings pass through. |
| Window config | Ignored from Ghostty; Ibudo owns window/layout. |
| Splits/tabs config | Ignored from Ghostty; Ibudo owns panes/tabs. |

Terminal actions:

| Action ID | Behavior |
| --- | --- |
| `terminal.new_pane` | Create terminal pane from focused terminal/SSH `effective_cwd`. |
| `terminal.close_pane` | Close focused terminal pane with confirmation if needed. |
| `terminal.rename_pane` | Set custom pane title. |
| `terminal.clear_custom_title` | Return title to program-controlled title. |
| `terminal.copy_selection` | Copy terminal selection. |
| `terminal.paste` | Paste clipboard into focused terminal. |
| `terminal.search` | Open terminal search UI. |
| `terminal.copy_context` | Copy terminal diagnostic context. |

Local restore emits `terminal.restore.prepare` or `terminal.restore.prepare_failed` during viewer preparation. These events do not assert that a shell was launched or reattached. Startup cwd validation remains separate from the surviving shell's current directory.

Diagnostics:

| Action ID | Output |
| --- | --- |
| `terminal.copy_context` | pane id/index, kind, state, requested cwd, reported cwd, effective cwd, title source, custom title flag, focus state, surface status, shell integration status |

Activity log:

| Event | Level |
| --- | --- |
| Pane created/closed | normal |
| Process exit closed pane | normal |
| Surface creation failed | normal |
| Shell cwd/title ignored | debug |
| Shell integration unavailable | normal |
| Unsupported Ghostty event | debug |

Tests:

| Area | Coverage |
| --- | --- |
| Cwd model | `requested_cwd`, `reported_cwd`, and `effective_cwd` fallback. |
| New pane inheritance | New pane uses focused terminal/SSH `effective_cwd`. |
| Title model | Program title updates unless custom title is set. |
| Focus propagation | Focused pane updates panels and composer target. |
| Exit behavior | Process exit closes pane. |
| Last-pane behavior | Respects `terminal.when_last_pane_exits`. |
| Restore | Local panes reattach with the same PID/history while the server survives; lost shells are recreated after server restart. Managed SSH reconnects separately. |
| Close confirmation | Local panes use server busy state; managed SSH uses its existing close policy. |
| Key routing | App shortcuts win only when registered; unclaimed keys pass through. |
| Shell integration failure | Falls back to startup cwd and logs diagnostics. |

Reference lessons:

- cmux uses Ghostty `PWD`, `SET_TITLE`, and focus events for local terminal metadata.
- cmux keeps fallback directories for background panels before live cwd arrives.
- muxy keeps terminal views in a registry keyed by pane UUID and updates cwd/title from Ghostty events.
- muxy command inference from title/input is weaker than explicit terminal metadata and should not drive Ibudo product behavior day one.
- macterm keeps native Ghostty views owned by pane state, not transient SwiftUI lifecycle.
- macterm delays surface creation until the view has real backing size and destroys surfaces explicitly.
