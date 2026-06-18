# Workspace Tab Goto Action Design

Status: approved.

## Goal

Replace `workspace_tab.first` and `workspace_tab.last` with one parameterized action:

```jsonc
["workspace_tab.goto", { "index": 1 }]
```

The action supports direct tab navigation from `cmd-1` through `cmd-0`.

## Behavior

- `workspace_tab.goto` requires numeric payload key `index`.
- `index` values `1...9` target the workspace tab with that display index.
- `index: 0` targets the current last workspace tab.
- `index` must be a finite whole number.
- Index values outside `0...9` are invalid before tab availability is considered.
- A positive index is available only when that exact tab index exists.
- `index: 0` is available when at least one workspace tab exists.
- Dispatch selects the resolved tab and focuses that tab's current terminal runtime when needed.
- Dispatch succeeds without changing selection when the resolved tab is already selected.
- Unknown, missing, or non-number payloads fail through existing action request validation.

## Default Keymap

The default keymap binds direct tab navigation in the `Workspace` context because a
workspace owns the workspace tab set:

```jsonc
{
  "context": "Workspace",
  "bindings": {
    "cmd-1": ["workspace_tab.goto", { "index": 1 }],
    "cmd-2": ["workspace_tab.goto", { "index": 2 }],
    "cmd-3": ["workspace_tab.goto", { "index": 3 }],
    "cmd-4": ["workspace_tab.goto", { "index": 4 }],
    "cmd-5": ["workspace_tab.goto", { "index": 5 }],
    "cmd-6": ["workspace_tab.goto", { "index": 6 }],
    "cmd-7": ["workspace_tab.goto", { "index": 7 }],
    "cmd-8": ["workspace_tab.goto", { "index": 8 }],
    "cmd-9": ["workspace_tab.goto", { "index": 9 }],
    "cmd-0": ["workspace_tab.goto", { "index": 0 }]
  }
}
```

Existing `ctrl-tab` and `ctrl-shift-tab` bindings remain mapped to `workspace_tab.next` and `workspace_tab.previous`.

## Removed Actions

Remove these built-in action IDs outright:

- `workspace_tab.first`
- `workspace_tab.last`

No deprecated aliases are added. Existing user keymaps that reference these actions should fail validation as unknown actions after this change.

## Menus

The View menu should expose payload-backed workspace tab navigation items instead of action-ID-only first/last rows.

- `Go to Tab 1` through `Go to Tab 9` dispatch `workspace_tab.goto` with matching positive indexes.
- `Go to Last Tab` dispatches `workspace_tab.goto` with `index: 0`.
- Positive-index rows are disabled when that exact tab index does not exist.
- `Go to Last Tab` is enabled when at least one workspace tab exists.

The menu item model needs to carry an action payload, not just an `ActionID`.

## Command Palette

`workspace_tab.goto` has a required payload, so the generic action source should not show it as a single generic command.

Dynamic palette rows for individual tabs are out of scope for this change.

## Runtime Tracing

`workspace_tab.goto` should continue using the existing workspace-tab navigation trace span:

- span: `workspace_tab.operation.navigate`
- `action.id`: `workspace_tab.goto`
- `workspace_tab.navigation`: `goto`
- `workspace_tab.index`: requested payload index, preserving `0` for last-tab dispatch
- `workspace_tab.resolved_id`: resolved target tab ID
- Existing context-derived `workspace_tab.id` may remain the source tab ID.

## Tests

Focused tests should cover:

- Built-in catalog registers `workspace_tab.goto` and no longer registers `workspace_tab.first` or `workspace_tab.last`.
- Default keymap resolves `cmd-1...cmd-0` to `workspace_tab.goto` with the expected payloads.
- Runtime dispatch selects indexes `1...9` when present.
- Runtime dispatch with `index: 0` selects the last tab.
- Runtime availability rejects missing positive indexes.
- Runtime availability rejects indexes greater than `9`.
- Runtime availability accepts `index: 0` when at least one tab exists.
- View menu rows dispatch payload-backed requests and disable missing positive indexes.
- Native tab/window selection sync refreshes after `workspace_tab.goto`.
