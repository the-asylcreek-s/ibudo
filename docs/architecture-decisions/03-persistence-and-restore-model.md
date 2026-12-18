# Persistence And Restore Model

Status: agreed. Local terminal behavior updated for the bundled server on 2026-11-11.

- Composer drafts restore during the running session only.
- Composer drafts do not restore after normal app restart.
- Composer drafts may restore only for crash recovery.
- Comment chips are composer-draft state and are cleared on send, discard, or app quit.
- SQLite restores window, workspace, tab, pane, and layout records. Persisted pane IDs identify local server terminals.
- Local panes reattach to surviving server terminals. App quit detaches viewers; explicit pane closure terminates the terminal.
- SSH panes still start fresh connections from saved context.
- Local process and scrollback state survives in the server while it runs. Server restart loses that state; the app recreates lost shells from the prepared cwd and launch configuration. Recorded shell exits still go through the exit policy.
- Session snapshots are written only by actions that explicitly opt into persistence.

State storage:

| State | Store | Restore behavior |
| --- | --- | --- |
| Main window geometry | SQLite | Restore size and position |
| Workspace tabs | SQLite | Restore order, selected tab, title, and metadata |
| Bonsplit layout/tree | SQLite | Rebuild split layout after app restart |
| Pane tab indexes | SQLite | Restore compactly from saved order |
| Pane tab titles | SQLite | Restore custom titles; last program title is display fallback |
| Pane slots | SQLite | Recreate split leaves and selected pane tab |
| Pane contents | SQLite | Recreate terminal/SSH/file/diff panes after app restart |
| Terminal cwd | SQLite | Fallback launch directory for creation or recreation; reattachment does not change the surviving shell's cwd |
| Local terminal process | Terminal server | Reattach while the server survives; recreate a lost shell after server restart |
| Local terminal screen and scrollback | Terminal server memory | Replay canonical state on attachment; no durable checkpoint across server restart |
| Local terminal IDs and exit codes | Server `terminals.json` ledger | Distinguish lost and exited terminals after server restart; does not store layout or terminal history |
| SSH session process | Runtime only | Not restored |
| SSH host/config/cwd | SQLite | Restore as fresh reconnect candidate |
| File preview path | SQLite | Reopen read-only preview |
| Diff pane repo/file/diff mode | SQLite | Reopen pane and refresh Git state |
| Right sidebar state | SQLite | Restore active panel, widths, and collapsed state |
| Composer draft | Memory/session state | Survives tab switching; crash recovery only across app restart |
| Comment chips | Composer draft only | Cleared on send/discard/normal app quit |
| Focus state | SQLite and runtime | Restore active workspace (predefined today), tab, and pane best-effort |
| Git status/cache | Runtime only | Refresh after restore |
| File tree expanded state | SQLite | Restore where useful |
| Activity log | SQLite | Persist |
| Snippets | SQLite | Persist |
| Config/themes/keymaps | TOML | Reload at launch |

Restore order:

```text
1. Load config/TOML
2. Open SQLite
3. Load the last session snapshot according to session.restore_on_startup
4. Restore the main window geometry
5. Load workspace tabs and selected workspace tab
6. Rebuild Bonsplit layout per workspace tab
7. Reattach pane content records to Bonsplit pane tab IDs
8. Ensure the local server is ready before revealing workspace content
9. Create visible native views; attach local terminals by pane ID and launch SSH sessions
10. Refresh git/file metadata asynchronously
11. Restore best-effort focus
```

Startup restore settings:

```toml
[session]
restore_on_startup = "last_session" # last_session | empty
```

Local scrollback preservation is automatic while the server survives. The retired `restore_terminal_scrollback`, `restore_composer_draft`, `composer_sent_limit`, `recent_locations_limit`, `keep_recent` and `[terminal.profile.per_pane]` keys are ignored in existing configs and are no longer generated.

Snapshot policy:

- Every action declares whether it changes persistent session state.
- Layout, tab, pane, title, cwd, sidebar, and focus changes can trigger coalesced snapshot writes.
- Hover, transient focus effects, command palette search text, composer visibility, and temporary panel loading state do not trigger snapshot writes.
- If a restored pane target is invalid, Ibudo keeps the workspace usable, drops the invalid pane content, records a restore warning in the activity log, and restores focus to the first valid terminal-like pane.

The GUI remains the owner of these session records. Retiring its snapshot writer requires the server-owned session migration described in [the server architecture design](../specs/2026-10-27-ibudo-server-architecture-design.md#delivery-and-migration).

`Reset Session Restore` clears saved GUI session records only. It does not terminate server terminals, and there is no inventory reconciliation that removes terminals omitted from the restored UI. Resetting the records can therefore leave running terminals without restored panes.
