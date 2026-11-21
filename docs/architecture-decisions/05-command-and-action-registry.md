# Command And Action Registry

Status: agreed.

- Ibudo has one central native `ActionRegistry`.
- Command palette, keymaps, menus, toolbar buttons, context menus, shortcut hints, and visible UI actions all dispatch the same stable action IDs.
- Actions are not owned by individual views.
- Views declare which action they expose; the registry resolves metadata, availability, shortcut labels, and dispatch.
- Action IDs use lowercase `namespace.snake_case`.
- Keymaps live in JSONC, not TOML.
- Runtime shortcut resolution can be cached, but JSONC remains the editable source of truth.
- Shortcut conflicts are context-aware, not purely global.
- Shortcut routing must respect terminal focus, text inputs, marked text/IME, modal state, and command palette state.
- Command palette rows are derived from actions and action-backed sources.
- The command palette closes on blur.
- The command palette captures an action context snapshot when opened.
- The command palette uses a dense Raycast-inspired layout, but does not copy Raycast feature scope.
- The command palette has a selected-row action panel opened with `cmd+k`.
- Browser actions and browser contexts are deferred.

Action model:

| Field | Purpose | Example |
| --- | --- | --- |
| `id` | Stable command identity | `pane.split_right` |
| `title` | User-visible name | `Split Right` |
| `category` | Palette/settings grouping | `Pane` |
| `defaultShortcut` | Built-in shortcut | `cmd+d` |
| `context` | Surface that owns the keybinding | `TerminalPane` |
| `payloadSchema` | Optional typed payload accepted by the action | `{ "direction": "right" }` |
| `availability` | Constraint result from current action context | unavailable: no staged changes |
| `perform` | Runs the action through the domain handler | split focused pane |
| `flow` | Immediate, picker, text input, confirm, or compound | branch picker |
| `hintPlacement` | Where shortcut hints may appear | pane toolbar, sidebar row |
| `mutatesSession` | Whether to write a session snapshot | true for pane split |
| `mutatesConfig` | Whether the action writes TOML/JSONC config | true for theme/keymap edits |
| `mutatesExternalState` | Whether the action touches files, Git, GitHub, or remote state | true for discard/delete/fetch |
| `requiresConfirmation` | Whether dispatcher must confirm before execution | true for hard delete |
| `recordsActivity` | Whether activity log records result | true for git/file/remote operations |

Core action contexts:

| Context | Meaning |
| --- | --- |
| `Workspace` | App workspace area actions |
| `WorkspaceTab` | Active workspace tab actions |
| `TerminalPane` | Focused local terminal pane actions |
| `SshPane` | Focused SSH terminal pane actions |
| `FilePreviewPane` | Focused file preview pane actions |
| `ChangesPane` | Focused changes pane actions |
| `GitPanel` | Git right-sidebar panel actions |
| `FileTreePanel` | File tree right-sidebar panel actions |
| `SnippetsPanel` | Snippets right-sidebar panel actions |
| `Composer` | Composer actions |
| `Settings` | Settings UI actions |
| `CommandPalette` | Palette navigation and submit actions |

Action context snapshot:

| Layer | Examples |
| --- | --- |
| App/window | focused window, modal state, config state |
| Workspace tab | workspace tab ID, index, title |
| Focused pane | pane tab ID, index, type, title, cwd |
| Focused panel | active right-sidebar panel and selected item |
| Repo | repo root, branch, staged/unstaged state |
| Remote | SSH host, remote cwd, helper status |
| Composer | target pane, draft state |

Availability and dispatch:

- Keymap contexts decide which surface owns a key.
- Stateful constraints do not belong in keymap contexts.
- Every entrypoint dispatches an `ActionRequest`.
- Local control admits actions through an explicit allowlist. Transfer start and replace use in-app dispatch. Local control can read transfer status and cancel an existing batch.
- Settings writes require a current source revision. Static keymaps exclude settings get, set, and reset.
- The dispatcher revalidates constraints before execution.
- Domain handlers return success/failure plus a user-facing reason.
- The relevant surface displays failure feedback.
- The activity log records meaningful/debug-worthy failures.
- Unavailable actions are hidden in the normal command palette.
- Availability reasons are still kept internally.
- Dispatcher-owned confirmations cannot be bypassed by shortcuts, palette rows, buttons, menus, or debug commands.

Command palette sources:

| Source | Day one |
| --- | --- |
| Action registry | yes |
| Snippets | yes |
| File tree paths/filtering | yes |
| Commands/history | yes |
| Panes/tabs | yes |
| Git branches/stashes | deferred |
| SSH hosts | deferred |
| Themes | deferred |
| Activity log | deferred |
| Browser | deferred |

Command palette lifecycle:

| State | Behavior |
| --- | --- |
| Invocation | Global shortcut opens from anywhere in the app |
| Context | Current workspace tab and previously focused surface |
| Query on open | Empty |
| Query on close | Discarded |
| Child flow on close | Discarded |
| Selected index | Reset on open |
| Action panel state | Discarded on close |
| Recent usage | Persisted in SQLite |
| Palette size | Fixed day one |
| Per-workspace palette state | None |

Command palette layout:

```text
Input
Results list
Bottom action bar
```

- Rows are dense list rows, not cards.
- Sections use muted labels.
- Icons identify category/source.
- The bottom bar shows selected-row context, primary action, and `cmd+k` actions.
- The UI uses concise labels only; no explanatory help text.
- Empty query shows grouped sections: Recent, Current Surface, Navigation, Create.
- Active query shows a blended ranked list across sources.
- Child picker shows scoped child results only.
- Text input flow shows prompt-specific input and inline validation.

Selected-row action panel:

| Key | Behavior |
| --- | --- |
| `enter` | Run selected row primary action |
| `cmd+k` | Open action panel for selected row |
| `escape` | Close action panel or back out; then close palette |

Day-one action panel items:

| Row type | Actions |
| --- | --- |
| Action | Run, Edit Keybinding, Copy Action ID |
| Snippet | Paste to Target, Copy, Edit |
| File | Open Preview, Reveal in File Tree, Copy Path |
| Pane | Focus, Rename, Close |

Final command palette decisions:

| Area | Decision |
| --- | --- |
| Debug action | Add `diagnostics.copy_action_context` |
| Debug panel | Show current action context, active keymap, and matching bindings |
| Tests | Cover keymap parsing, conflict resolution, dispatcher validation, palette source ranking, and action panel flow |
| Activity log | Record rejected invalid keymap reloads and failed action dispatches |

Explicitly excluded:

| Feature | Status |
| --- | --- |
| Aliases | no |
| Favorites | no |
| Deeplinks | no |
| Reset ranking | no |
| Raycast feature parity | no |

Multi-step flows:

| Flow | Behavior |
| --- | --- |
| Picker | Same overlay, scoped list, original context |
| Text input | Same input field, action-specific placeholder, inline validation |
| Confirmation | Palette closes, dispatcher modal opens |
| Cancel | Escape returns to previous palette level or closes |

Examples:

| Action | Flow |
| --- | --- |
| `pane.rename` | Text input |
| `tab.rename` | Text input |
| `file_tree.create_file` | Text input |
| `file_tree.create_folder` | Text input |
| `file_tree.rename_selected` | Text input |
| `git.stash` | Optional text input |
| `snippet.create` | Text input |
| `git.discard_selected` | Dispatcher confirmation modal |
| `file_tree.delete_selected` | Dispatcher confirmation modal |

Every palette result dispatches an action:

| Result | Action |
| --- | --- |
| `Open docs/foo.md` | `file_tree.open_path { path = "docs/foo.md" }` |
| `Paste snippet: deploy` | `snippet.paste { snippet_id = "..." }` |
| `Focus pane 3: server` | `pane.focus { pane_id = "..." }` |

Ranking:

- Exact and prefix title matches rank highest.
- Fuzzy title matches are supported.
- Recently used actions get a boost from SQLite usage history.
- Context-relevant actions get a boost.
- Shortcut labels are shown but are not their own result.
- User-defined aliases and built-in alias shortcuts are not part of the palette model.

Action ID rules:

- IDs use `namespace.snake_case`.
- IDs are persisted in keymaps and activity logs.
- User-facing titles can change freely.
- Swift type names can change freely.
- Renamed actions keep deprecated aliases.
- Deprecated aliases load with diagnostics instead of hard failure.

Shortcut hints:

- Holding `cmd` or `ctrl` can reveal shortcut hints on visible actionable surfaces.
- Hints appear only after an intentional hold delay.
- Hints are scoped to the active main/key window.
- Hints hide on modifier release, app deactivation, window change, or incompatible modal state.
- Hints only render for actions available in the current context.
- Hints should freeze or hide while context menus are open.
- Hints should not interfere with text input or IME composition.

Keymap file:

```text
~/.config/ibudo/keymap.jsonc
```

Example:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      "cmd-p": "command_palette.open"
    }
  },
  {
    "context": "TerminalPane",
    "bindings": {
      "cmd-d": "pane.split_right",
      "cmd-shift-d": "pane.split_down",
      "cmd-k": "terminal.clear"
    }
  },
  {
    "context": "GitPanel",
    "bindings": {
      "cmd-enter": "git.commit",
      "backspace": ["git.discard_selected", { "target": "selection" }]
    }
  }
]
```

Keymap rules:

- User-facing contexts are simple leaf names.
- Advanced ancestor syntax is not documented initially.
- Key sequences and leader mappings are not supported day one.
- Multiple bindings for the same action are allowed.
- `null` disables a default binding.
- Disabled or unclaimed keys pass through to terminal/SSH when focused.
- GUI writes directly to `~/.config/ibudo/keymap.jsonc`.
- Keymaps hot-reload immediately.
- Invalid keymaps keep the previous active keymap.
- Built-in defaults load before the user keymap.
- No base keymap presets day one.
- Unknown contexts and action IDs reject the new keymap.

Reference lessons:

- Zed uses typed registered actions, action IDs in keymaps, context-aware dispatch, and a command palette derived from currently available actions.
- Zed's JSONC keymap shape is a good fit for Ibudo, especially for comments and parameterized actions.
- cmux uses stable shortcut actions, context-aware conflict rules, configurable shortcuts, and window-scoped modifier-hold hints.
- cmux separates action routing from visible shortcut hint presentation.
- cmux guards shortcut routing around text fields, marked text/IME, command palette state, and first responder state.
- Warp's `WorkspaceAction.should_save_app_state_on_action()` pattern maps well to Ibudo's explicit action side-effect flags.
- muxy has a simpler modifier-hold monitor and shortcut badges, useful as a smaller implementation reference.
- macterm shows a simple command-palette source generated from app commands, but Ibudo needs a richer registry because the command palette is a first-class control surface.
