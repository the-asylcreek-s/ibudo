# Startup And App Bootstrap Flow

Status: agreed. Local terminal behavior updated for the bundled server on 2026-11-11.

- Ibudo uses a phased hybrid startup model.
- Startup must make the app usable without waiting on terminal surfaces, SSH helper checks, Git refreshes, file metadata, caches, or indexes.
- Config load, DB open/migration, and restore planning happen before UI restore.
- Terminal and SSH runtime creation happens after restored pane intent exists.
- Startup warnings are generally non-blocking. The local-server startup screen gates workspace content until the service is ready or the user resolves a required restart.

Startup coordinator:

```text
StartupCoordinator
  records startup phase status
  records phase timings
  aggregates warnings
  records recovery actions
  feeds diagnostics and Activity Log
```

Startup phases:

```text
1. Resolve paths and logging
2. Load Ibudo config and keymap
3. Load Ghostty config metadata for terminal defaults
4. Open SQLite and run migrations
5. Recover DB if needed
6. Build restore plan from session tables
7. Create main window and app shell
8. Apply window, workspace, tab, layout, sidebar, drawer, and focus restore
9. Ensure the local server is ready, then reveal workspace content and create visible terminal/SSH surfaces after pane mount and non-zero size
10. Start restored SSH sessions and helper bootstrap when needed
11. Refresh Git, file metadata, recent locations, caches, and indexes asynchronously
```

Startup phase status:

| Status | Meaning |
| --- | --- |
| `pending` | Phase has not started. |
| `running` | Phase is currently executing. |
| `succeeded` | Phase completed without warning. |
| `warning` | Phase completed with user-visible warning. |
| `failed` | Phase failed and no automatic recovery was possible. |
| `recovered` | Phase failed, recovery completed, and startup continued. |
| `skipped` | Phase did not apply to this launch. |

Configuration behavior:

| Failure | Behavior |
| --- | --- |
| Ibudo TOML parse or validation failure | Launch with built-in defaults, keep the invalid file untouched, surface a config warning, and log diagnostics. |
| Keymap parse or validation failure | Launch with default or last valid keymap, keep the invalid file untouched, surface a keymap warning, and log diagnostics. |
| Ghostty config load failure | Launch with Ibudo terminal defaults or last valid resolved terminal defaults, surface a Ghostty config warning, and keep terminals usable where possible. |
| Config reload failure after launch | Keep the last valid live config and surface/log the failure. |

Database behavior:

| Situation | Behavior |
| --- | --- |
| DB opens and migrations succeed | Continue to restore planning. |
| DB is corrupt, unreadable, or migration cannot safely proceed | Move the bad DB aside with timestamped recovery metadata, create a fresh DB, run migrations, launch without restore, and record recovery. |
| Fresh DB migration fails | Show launch failure because no usable app-managed store exists. |

DB recovery must preserve the moved-aside file for inspection. Session state is resettable, but user-authored data tables must not be silently discarded by normal migrations.

Restore behavior:

- Restore GUI structure and pane identity from SQLite. Reattach local terminal views to server-owned live process state.
- Restore valid records even when other records are invalid.
- Drop invalid pane/content records only.
- Record restore warnings for dropped records.
- Restore focus to the first valid terminal-like pane.
- If no usable restore remains, create one workspace, one tab, and one local terminal pane at the configured default cwd.

Restored terminal panes:

| Data | Behavior |
| --- | --- |
| cwd/context | Supply a validated fallback launch cwd. Reattachment preserves the surviving shell's cwd. |
| live process | Reattach by persisted pane ID if it survives. A lost terminal gets a fresh shell; an exited terminal follows the exit policy. |
| screen and scrollback | Replay the live server's canonical state. It is not durably checkpointed across server restart. |
| previous command | Never rerun. |
| last submitted command | Never replay. |
| configured launch command | Ignored when attaching to an existing terminal. Used when creating or recreating a terminal. |

Reattachment never replays terminal input. After server loss, recreation starts a new process using the current launch configuration; it does not resume the previous job. The terminal ledger stores IDs and exit codes, not processes or history.

Restored SSH panes:

- Automatically reconnect when `session.restore_on_startup = "last_session"`.
- Start the interactive SSH terminal first.
- Probe/install/start `ibudo-remote` in parallel on a separate non-interactive channel.
- Keep the SSH terminal usable when helper bootstrap fails.
- Mark remote panels and actions degraded/unavailable when the helper is absent.
- Helper checks are pane/session scoped, not global app startup work.

Ghostty behavior:

- Ghostty resource/config paths are resolved during startup.
- Ghostty terminal surfaces are not a hard prerequisite for restoring the app shell.
- Pane actions control explicit close. Local process lifetime belongs to the server; disposing a viewer only detaches it.
- Surface creation waits for a real window and non-zero pane size.
- Visible panes create surfaces first.
- Hidden pane surfaces are warmed only when an explicit policy says to warm them.
- Surface creation failure is a pane-level degraded state and Activity Log event.

Startup warning surfaces:

| Surface | Purpose |
| --- | --- |
| Activity Log | Durable record of startup warnings, recovery, and restore drops. |
| Status bar warning indicator | Compact visible signal after launch. |
| Diagnostics detail/export | Phase timings, redacted metadata, recovery details, and subsystem logs. |

The local-server startup screen is an explicit gate before workspace content. It offers retry on failure and a required restart for an incompatible protocol, missing session methods, or a server owned by another copy. Outdated compatible builds are checked in the background after the workspace opens and surfaced via a non-blocking bottom-right prompt with Later or Restart. Restarting ends the server's shells. Other startup warnings remain non-blocking unless the app cannot create a usable window.

Component boundaries:

| Component | Responsibility |
| --- | --- |
| `StartupCoordinator` | Phase sequencing, warning aggregation, timings, and recovery reporting. |
| `ConfigBootstrapper` | Load/validate Ibudo TOML and keymap, return effective config or defaults plus warnings. |
| `GhosttyBootstrapper` | Resolve Ghostty resources/config and provide effective terminal defaults. |
| `DatabaseBootstrapper` | Open SQLite, run migrations, recover DB when needed, and return store handles. |
| `SessionRestorePlanner` | Read session tables, validate records, and build typed restore plan. |
| `AppShellRestorer` | Apply window, workspace, tab, Bonsplit layout, sidebar, drawer, and focus state. |
| `TerminalRuntimeRegistry` | Prepare native terminal hosts and route lifecycle events. |
| `LocalServerStartup` / `LocalServerService` | Ensure the bundled server is reachable and handle the update/restart decision. |
| `LocalServerTerminalSession` | Attach by pane ID after grid readiness, reconnect, replay state, and recreate lost shells. |
| `SSHSessionBootstrapper` | Start SSH panes and helper probe/install/hello for Ibudo-owned SSH sessions. |
| `StartupWarningStore` | Feed Activity Log, status bar warning indicator, and diagnostics export. |

Testing:

| Area | Coverage |
| --- | --- |
| Config fallback | Invalid TOML/keymap launches with defaults or last valid state and warning. |
| DB success | DB opens and migrations run before restore. |
| DB recovery | Corrupt DB is moved aside, fresh DB is migrated, and default session launches. |
| Restore planning | Valid records restore; invalid records are dropped with warnings. |
| Empty restore | Predefined workspace, default tab, and local terminal are created. |
| Terminal restore | Same pane ID reattaches to the surviving PID/history. Server loss recreates a shell; exited terminals follow exit policy. No input is replayed. |
| SSH restore | Interactive SSH starts and helper bootstrap runs in parallel. |
| Helper failure | Remote panels degrade without breaking the SSH terminal. |
| Ghostty surface timing | Surface creation waits for mounted pane with non-zero size. |
| Warning UI | Status bar warning indicator reflects startup warnings and opens diagnostics. |

Reference lessons:

- Zed keeps hard launch prerequisites separate from in-app settings and migration warnings.
- Muxy restores core state synchronously, then starts deferred services after the first render.
- T3 Code makes startup phases and SQLite setup observable.
- Warp initializes SQLite, runs migrations, reads restore state, and degrades to no restore on DB read failure.
- Warp verifies remote helper install before depending on IPC handshakes.
- cmux records startup breadcrumbs, gates restore, sanitizes restore data, and keeps remote daemon capability negotiation outside the terminal hot path.
