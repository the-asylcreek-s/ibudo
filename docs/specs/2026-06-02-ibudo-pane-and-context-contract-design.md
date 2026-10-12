# Ibudo Pane And Context Contract Design

Date: 2026-06-02

## Purpose

This document defines Ibudo's pane and context contract for `architecture-contracts.02`.

It locks the hierarchy from app state to pane contents, the ownership boundary between pane context and panel context, and the rules for focus, cwd inheritance, retargeting, capture, degraded states, and restore.

## Contract Summary

Ibudo panes are the unit of context, focus, lifecycle, and restore. Panels are sidebar/tool surfaces that either follow the last focused terminal-like pane or use app/global scope.

Bonsplit owns split geometry and tab mechanics inside a workspace tab. Ibudo owns product state, pane content identity, pane context, focus, runtime lifecycle, close policy, persistence, and diagnostics.

Pane contents own durable context. Contextual panels may retarget. Captured panes do not retarget.

## State Hierarchy

The authoritative product hierarchy allows multiple workspaces, even though the current product presents one predefined workspace and hides workspace creation/management controls:

```text
AppState
  Workspaces[]
    WorkspaceTabs[]
      SplitLayout
      PaneSlots[]
      PaneContents[]
      ComposerDraft
      FocusState
      SidebarState
```

| Object | Role |
| --- | --- |
| Workspace | User-created container for saved layout and app state. |
| Workspace tab | Owns one split layout, pane contents, composer draft, sidebar state, and focus state. |
| Split layout | Geometry and placement for visible pane slots. |
| Pane slot | Layout leaf that can host one or more pane contents. |
| Pane content | Terminal, SSH terminal, browser, file preview, Changes, or captured panel surface. |
| Composer draft | Session-scoped draft for the workspace tab. |
| Sidebar state | Active mode, collapsed state, widths, and per-mode UI state. |

Ibudo wraps Bonsplit IDs immediately. Bonsplit pane IDs and tab IDs are adapter IDs, not product identity.

## Identity Rules

| Identity | Source of truth |
| --- | --- |
| Workspace ID | Ibudo |
| Workspace tab ID | Ibudo |
| Pane slot ID | Ibudo wrapper around layout leaf identity |
| Pane content ID | Ibudo |
| Bonsplit pane ID | Bonsplit adapter boundary |
| Bonsplit tab ID | Bonsplit adapter boundary |
| User-facing indexes | Session display metadata only |

Pane content IDs are stable programmatic identity. User-facing pane indexes are display handles backed by pane content IDs.

Moving a pane content between slots preserves its pane content ID and runtime handle.

## Focus Model

Each workspace tab owns:

```text
focusedPaneContentID
lastFocusedTerminalLikePaneContentID
focusHistory
```

`focusedPaneContentID` is the pane receiving app-level actions, breadcrumbs, pane commands, and focus-dependent behavior.

`lastFocusedTerminalLikePaneContentID` is the most recent valid terminal or SSH terminal pane in the active workspace tab.

Focus rules:

| Event | Result |
| --- | --- |
| Focus terminal pane | Updates focused pane and last focused terminal-like pane. |
| Focus SSH terminal pane | Updates focused pane and last focused terminal-like pane. |
| Focus browser pane | Updates focused pane only. |
| Focus file preview pane | Updates focused pane only. |
| Focus Changes pane | Updates focused pane only. |
| Focus captured panel pane | Updates focused pane only. |
| Focus sidebar panel | Does not replace pane focus unless a panel action explicitly focuses a pane. |

Closing the focused pane restores focus to the most recent valid pane in focus history, then the nearest remaining pane.

Closing the last focused terminal-like pane promotes the most recent valid terminal-like pane from focus history. If none exists, the workspace tab has no terminal-like context.

## Terminal-Like Context

Terminal and SSH terminal panes are terminal-like panes.

Terminal-like context drives cwd-dependent panels, cwd inheritance for new terminal surfaces, and initial composer target selection.

Terminal context:

```text
TerminalPaneContext
  requested_cwd
  reported_cwd
  effective_cwd
  environment_overrides
  terminal_profile
  startup_intent
  title_metadata
```

`effective_cwd` is:

```text
reported_cwd ?? requested_cwd
```

SSH terminal context:

```text
SSHTerminalPaneContext
  host_intent
  resolved_display_label
  requested_remote_cwd
  reported_remote_cwd
  effective_remote_cwd
  remote_capability_session_id
  remote_capability_state
  startup_intent
  title_metadata
```

SSH cwd is structured remote context, not a local path string.

## Pane Context Ownership

Each pane type owns its own durable context fields.

| Pane type | Owned context |
| --- | --- |
| Terminal | Requested cwd, reported cwd, effective cwd, env/profile overrides, startup intent, title metadata. |
| SSH terminal | Host intent, resolved display label, trusted remote cwd, helper/session capability state, startup intent, title metadata. |
| Browser | URL, profile ID, title, navigation restore intent. |
| File preview | Path, source location, detected type, preview mode, scroll and selection state. |
| Changes | Repo root, selected file, diff mode, staged/unstaged view state, renderer restore state. |
| Captured panel pane | Captured mode, captured context, filters, selection, and mode-specific view state. |

Pane contents do not automatically retarget when focus changes elsewhere.

## Panel Context Rules

Sidebar modes use one of three context strategies:

| Strategy | Meaning |
| --- | --- |
| Follow terminal-like | Derive context from `lastFocusedTerminalLikePaneContentID`. |
| Captured | Use the context recorded when opened as a pane or manually fixed. |
| App/global | Use app or workspace scope, independent of pane cwd. |

Panel behavior:

| Panel | Context rule |
| --- | --- |
| Files | Follows last terminal-like effective cwd unless manually rooted. |
| Git | Follows nearest local repo from last local terminal effective cwd. |
| Ports | Local-machine scoped first. |
| Snippets | App/global scoped. |
| SSH | App/global scoped. |
| Notifications | Workspace/app scoped attention state. |

Manual file-tree root changes pause follow behavior until the user invokes Follow Pane CWD.

Git in SSH context shows remote Git unavailable until remote Git support is explicitly added through the remote capability layer.

If no valid terminal-like context exists, cwd-dependent panels show an explicit unavailable state and offer creation actions such as New Terminal Pane or New SSH Pane.

The existing Activity sidebar shows app-wide event history with a secondary diagnostics view. It does not participate in cwd retargeting, offer workspace/tab/pane selectors, or become a captured pane. Action-context copying describes the invoking context; the diagnostics store remains global.

## Capture Rules

Opening a contextual panel as a pane captures the current context.

| Source panel | Captured pane context |
| --- | --- |
| Files | Root path or remote root, location, filters, selection. |
| Git | Repo root, branch, selected section, filters. |
| Ports | Current local or remote context. |
| Snippets | App/global snippets surface state. |
| SSH | App/global SSH management state. |
| Notifications | Workspace/app attention filter state. |

Captured panes do not follow later focus changes. They may refresh their own captured context.

Changes panes are captured repo panes. They capture repo root at creation and do not retarget when another terminal or repo becomes focused.

File preview panes are captured file panes. They capture path and source location at creation and do not retarget when terminal focus changes.

## Creation And Inheritance

New terminal-like surfaces inherit context conservatively.

| Operation | Context source |
| --- | --- |
| New terminal pane | Last focused terminal-like effective cwd in current workspace tab. |
| Split right/down with terminal | Last focused terminal-like effective cwd in current workspace tab. |
| New workspace tab | Last focused terminal-like effective cwd from previous active tab when available. |
| New SSH pane | Explicit SSH host intent from picker, command, or config. |
| Open terminal here | Selected file tree directory or containing directory. |
| Open SSH here | Selected remote file tree directory when remote context is available. |

If no terminal-like context exists, local terminals start at the configured default cwd.

Restored terminal and SSH panes start as fresh sessions from saved context. Startup commands are not rerun for restored panes.

## Composer Targeting

The composer belongs to the current workspace tab.

The composer target is resolved from the last valid terminal-like target in the current workspace tab unless the composer target picker chooses another valid terminal-like pane.

Focusing browser, file preview, Changes, snippets, settings, or panels does not retarget the composer to those surfaces for the initial product.

If the target pane closes, composer send is disabled until another valid target is selected or focused.

## Async And Stale Result Rules

Every contextual async operation carries enough identity to validate its result:

```text
workspace_id
workspace_tab_id
pane_content_id or panel_mode
context_generation
cwd or repo or remote context
request_id
```

If a follow-mode panel retargets before a request completes, stale results are discarded.

If a captured pane made the request, valid results route back to that captured pane even if app focus changed.

Git, file tree, SSH/SFTP, port, preview, and diff refresh work must follow this rule.

## Persistence And Restore

Persist structural intent and pane context, not live runtime state.

Persisted:

- workspace order when user-managed workspaces are enabled
- workspace tab order
- split layout snapshots
- pane slot and pane content records
- pane context fields
- selected pane where valid
- last focused terminal-like pane where valid
- sidebar mode, collapsed state, widths, and mode state
- captured pane contexts

Not persisted as live state:

- terminal processes
- SSH processes
- terminal scrollback
- WKWebView runtime objects
- helper processes
- stale async tasks

Restore behavior:

| Restored surface | Behavior |
| --- | --- |
| Terminal | Fresh session from saved effective cwd. |
| SSH terminal | Fresh connection candidate from saved host/context. |
| Browser | Restore URL/profile intent. |
| File preview | Reopen captured path or show missing/stale state. |
| Changes | Reopen captured repo and refresh Git state. |
| Captured panel pane | Restore captured context and mode state. |
| Follow-mode sidebar | Restore mode state, then retarget from restored terminal-like context when available. |

Invalid Bonsplit layout snapshots are recoverable. Ibudo should keep valid pane records, place them into a default split layout, and record a restore warning.

## Degraded States

Degraded context states are explicit and local to the affected surface.

| Condition | Behavior |
| --- | --- |
| No terminal-like pane exists | Cwd-dependent panels unavailable; creation actions visible. |
| Local cwd missing or invalid | Fall back to requested cwd if valid, otherwise unavailable. |
| SSH helper unavailable | SSH terminal remains usable; remote panels/actions unavailable. |
| Remote cwd untrusted | Use helper home or show unavailable, depending on surface. |
| Captured file missing | File preview stays open with missing state and recovery actions. |
| Captured repo missing | Changes pane stays open with missing repo state and recovery actions. |
| Captured repo no longer Git repo | Changes pane shows repo unavailable and records diagnostics. |
| Layout restore invalid | Recover valid pane records into default layout and record warning. |

## Downstream Citation Rules

`panes-layout.01` should cite this contract for workspace tab, pane slot, pane content, focus, and context ownership.

`terminal.02` should cite this contract for terminal-like context, cwd inheritance, and focus propagation.

`file-preview.01` should cite this contract for file preview capture and file tree follow behavior.

`git-changes.01` should cite this contract for repo context resolution and Changes pane capture.

`composer.01` should cite this contract for composer target selection.

## Exclusions

This contract excludes:

- storage schema details
- Bonsplit implementation details beyond ownership boundaries
- exact Swift type names
- visual layout details
- full Git operation rules
- remote Git support
- process or terminal scrollback restore
- browser input targeting
- PR review panes

## Completion Evidence

`architecture-contracts.02` is complete when:

- the hierarchy from app state to pane contents is documented
- each pane type has owned context fields
- focused pane and last focused terminal-like pane are distinct
- panel retargeting and captured pane rules are unambiguous
- degraded and restore edge cases are explicit enough for downstream pane, terminal, file preview, Git, and composer work
