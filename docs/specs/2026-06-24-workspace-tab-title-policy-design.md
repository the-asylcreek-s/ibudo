# Workspace Tab Title Policy

Status: draft.

## Goal

Workspace tab titles stay stable by default. The visible tab strip shows `Tab 1`,
`Tab 2`, and so on until the user renames a tab. Terminal program titles remain
pane metadata and do not replace workspace tab labels.

## Previous Behavior

`WorkspaceTabRecord` has two title surfaces:

- `effectiveTitle`: user title override, then fallback tab title.
- `projectedTitle`: user title override, then focused pane effective title, then
  fallback tab title.

The visible tab strip uses `projectedTitle`, so focused terminal OSC/program
title changes can make a workspace tab display values like `vim`, `zsh`, or a
process-specific title.

After implementation, the visible tab strip uses `effectiveTitle`, and
non-visible action contexts that need focused pane wording use
`actionContextTitle`.

## Decision

The visible workspace tab strip uses the workspace tab's own title, not the
focused pane title.

Workspace tab title priority becomes:

| Priority | Source |
| --- | --- |
| 1 | User title override |
| 2 | Workspace tab fallback title, such as `Tab 1` |

Pane title priority remains unchanged:

| Priority | Source |
| --- | --- |
| 1 | User pane title override |
| 2 | Program-set terminal/SSH title |
| 3 | Pane fallback title |

Terminal title metadata is still recorded and exposed through pane context,
activity, diagnostics, and future pane-specific UI. It no longer drives the
workspace tab strip label.

## Scope

In scope:

- Change the tab strip model to read stable workspace tab titles.
- Keep workspace tab rename behavior as the user-editable override.
- Update tests that currently expect focused pane titles to project into the
  tab strip.
- Update architecture docs that say focused pane titles update workspace tab
  titles.

Out of scope:

- Adding a setting for automatic title projection.
- Changing pane title behavior.
- Changing workspace names or the workspace switcher.
- Changing persistence schema.
- Adding new keyboard shortcuts or commands.

## Data Flow

Terminal metadata continues through the existing terminal metadata pipeline:

```text
terminal runtime -> WorkspaceTabStore pane metadata -> pane effective title
```

The workspace tab strip title flow becomes:

```text
WorkspaceTabRecord.userTitleOverride -> WorkspaceTabRecord.fallbackTitle -> WorkspaceTabStripItem.title
```

No terminal metadata participates in the visible tab-strip title flow.

## Testing

Add or update SwiftPM coverage in the pane runtime tests:

- A terminal program title updates the pane effective title.
- The same terminal program title does not change the workspace tab's visible
  title.
- A user-renamed workspace tab still displays the renamed title.

Adjust app-side projection tests if they assert terminal title projection into
`WorkspaceTabStripModel`.

## Acceptance Criteria

- A new tab displays `Tab 1`, `Tab 2`, etc. in the workspace tab strip.
- Running programs that set terminal titles do not change those visible tab
  labels.
- Renaming a workspace tab updates the visible tab label.
- Terminal titles remain available in pane metadata and diagnostics.
