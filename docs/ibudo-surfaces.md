# Ibudo Surface Specifications

This document summarizes the intended behavior of Ibudo panes and panels.

## Terminal Pane

Terminal panes are first-class panes.

Requirements:

- high-quality terminal rendering
- split support
- cwd tracking
- OSC/shell integration support
- paste from composer
- paste snippets
- pane-level startup commands
- programs: named commands that open in a new terminal pane or tab
- layout restore
- keymap integration
- focus tracking

New terminal panes inherit the cwd of the currently focused terminal or SSH pane. New tabs also start their first terminal pane at the previous focused pane cwd.

Process restore is not required initially.

## SSH Terminal Pane

SSH panes run remote shell sessions.

Requirements:

- use `~/.ssh/config` heavily
- run system `ssh` in a PTY for compatibility
- support composer paste
- support snippet paste
- support shell integration where possible
- expose cwd tracking when shell integration works
- allow remote file tree through app-owned SSH/SFTP connection

If remote context is unavailable, unsupported panels should say so directly.

## Browser Pane

Browser panes are general web panes.

Requirements:

- address bar
- back
- forward
- reload
- stop
- devtools
- open detected local ports
- global browser profile by default
- per-pane profile override

Browser panes are generic WKWebView surfaces. The Diff pane and standalone diff panel also use WKWebView, but only for bundled Svelte/Pierre diff rendering, not for arbitrary browsing.

## File Tree Panel

The file tree panel follows the cwd of the focused terminal or SSH pane.

Requirements:

- show hierarchy
- expand and collapse folders
- icons
- hidden and ignored toggles
- live filesystem refresh
- open file preview
- open externally
- copy path
- create file/folder
- rename
- delete with confirmation
- move/copy

Git-aware context actions are deferred.

## File Preview Pane

File preview panes are read-only.

Requirements:

- text preview
- image preview
- video preview
- line numbers for text
- selection support
- comment chip creation from selected lines
- open external editor
- copy path
- copy selection

Ibudo is not building an editor.

## Git Sidebar Panel

The Git sidebar follows the nearest Git root for the focused terminal or SSH pane cwd.

Initial requirements:

- status
- changed files
- diff summary
- stage file
- unstage file
- commit
- recent commits
- branch display
- branch switch/create where feasible
- fetch
- pull
- push

Future robust requirements:

- stash
- stash list
- PR list
- create PR
- view PR
- checkout PR
- conflict flows
- richer history
- lazygit-level workflows over time

## Diff Pane

The Diff pane is an expanded version of the Diff tab in the Git sidebar.

Scope:

- bound to the repo/cwd context it was created for
- not automatically retargeted just because focus changes elsewhere

Recommended implementation:

- native pane host
- WKWebView renderer built with Svelte and Pierre Diffs
- native services for Git operations
- native ownership of staging, discard, stale-state checks, comments, key routing, and pane lifecycle

Requirements:

- changed-file list
- staged and unstaged sections
- unified and split diff modes
- stage/unstage file
- stage/unstage hunk
- discard/revert with confirmation
- selected diff ranges can become local comment chips
- persist expanded files and scroll state
- show operation status inline

Ibudo does not include PR review panes. PR list/create/open actions can live in the Git sidebar, but GitHub-style review is out of scope.

## Composer

The composer is global per tab.

Requirements:

- multiline text
- image attachments by path
- comment pills
- preview of rendered output
- paste rendered text into focused target
- no automatic Enter for terminal/SSH initially
- clear comment pills after send or discard

Comment pills:

- are ephemeral composer-owned chips
- are created from selected file preview or local diff lines
- are not persistent repo annotations
- are not PR review comments
- only persist if unsent composer drafts are restored

Rendered output shape:

```text
<body text>

Images:
- /path/to/image.png

Comments:
- /path/to/file.ts:10-14
  <comment text>
```

## Snippets Panel

Snippets are reusable text blocks.

Requirements:

- create
- edit
- delete
- search/filter
- copy
- insert into composer
- paste directly into terminal or SSH pane

## Ports Panel

Ports panel shows local detected ports.

Requirements:

- view active ports
- show process metadata where available
- open in browser pane
- copy URL
- kill process with confirmation

Remote ports are deferred.

## Command Palette

The command palette should expose as many actions as possible.

Requirements:

- stable command IDs
- fuzzy search
- context-aware availability
- keymap integration
- configurable keymaps
- conflict detection

Example command families:

- pane actions
- tab actions
- terminal actions
- Git actions
- PR actions
- file tree actions
- browser actions
- snippet actions
- settings actions
- theme actions

## Activity Log

The activity log records important app operations.

Examples:

- Git command success/failure
- GitHub API success/failure
- SSH failures
- file operation failures
- port kill/open actions
- config reload
- config validation warnings
- shell integration status
- workspace restore warnings
