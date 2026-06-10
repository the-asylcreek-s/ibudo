# Persistence And Restore Model

Status: agreed.

- Composer drafts restore during the running session only.
- Composer drafts do not restore after normal app restart.
- Composer drafts may restore only for crash recovery.
- Comment chips are composer-draft state and are cleared on send, discard, or app quit.
- Restore layout and intent, not live process state.
- Restore terminal and SSH panes as fresh sessions at their last known cwd/context.
- Do not restore terminal scrollback initially.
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
| Pane contents | SQLite | Recreate terminal/SSH/file/changes panes after app restart |
| Terminal cwd | SQLite | Restore as startup cwd |
| Terminal process | Runtime only | Not restored |
| Terminal scrollback | Runtime only | Not restored initially |
| SSH session process | Runtime only | Not restored |
| SSH host/config/cwd | SQLite | Restore as fresh reconnect candidate |
| File preview path | SQLite | Reopen read-only preview |
| Changes pane repo/file/diff mode | SQLite | Reopen pane and refresh Git state |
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
8. Recreate visible native views first
9. Start terminal/SSH panes as fresh sessions from saved cwd/context
10. Refresh git/file metadata asynchronously
11. Restore best-effort focus
```

Startup restore settings:

```toml
[session]
restore_on_startup = "last_session" # last_session | empty
restore_terminal_scrollback = false
restore_composer_draft = "crash_only" # never | crash_only
```

Snapshot policy:

- Every action declares whether it changes persistent session state.
- Layout, tab, pane, title, cwd, sidebar, and focus changes can trigger coalesced snapshot writes.
- Hover, transient focus effects, command palette search text, composer visibility, and temporary panel loading state do not trigger snapshot writes.
- If a restored pane target is invalid, Ibudo keeps the workspace usable, drops the invalid pane content, records a restore warning in the activity log, and restores focus to the first valid terminal-like pane.
