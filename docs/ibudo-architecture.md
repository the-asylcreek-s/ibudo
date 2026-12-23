# Ibudo Architecture Notes

Ibudo should be a native desktop app with selective embedded web surfaces.

> 23 Dec 2026: a per-Mac Ibudo server (`TerminalServer`) now owns terminals, processes, files and host state. See the [23 Nov remote servers spec](specs/2026-11-23-ibudo-remote-servers-design.md).

The current architecture recommendation is:

- macOS-native shell using Swift, AppKit, and SwiftUI where appropriate.
- libghostty for terminal panes where feasible.
- WKWebView for browser panes and bundled diff-rendering surfaces.
- SQLite in the server for host state. The app's only database is `client.sqlite`.
- TOML for user-editable config.
- `git` CLI for local Git operations.
- `gh` CLI for scoped GitHub operations.
- system `ssh` for terminal SSH sessions.
- `ssh` and the `ibudo-remote` helper, run by the server, for the remote file tree.

## Why Native Shell

Native shell is preferred because Ibudo is terminal-heavy and desktop-heavy.

The app needs:

- high-quality terminal embedding
- macOS keyboard and focus behavior
- split pane management
- file operations
- local config integration
- system SSH integration
- native menus, settings, and command routing

The local references support this direction:

- cmux uses native macOS Swift/AppKit and libghostty.
- macterm uses SwiftUI/AppKit and libghostty.
- muxy uses SwiftUI and libghostty.
- Warp shows that a custom Rust UI is possible but costly.
- Tauri would not remove the hard terminal interaction problems.

## Native Git and diff rendering

The Git panel, Git operation model and Diff pane use native macOS controls. The Diff pane shares the sidebar Diff view's toolbars, file headers, tree and expandable diff/comment components through the existing renderer-session boundary. Its actions retain the pane's captured repository even when the sidebar follows another terminal.

The sidebar and socket `git.status` use the same local Git read policy in the terminal server and the Swift fallback runner. Before a status or diff read, the runner asks Git for filter keys from its effective configuration, then uses `GIT_CONFIG_COUNT` key-value pairs to supply empty clean, smudge, and process commands and set `required=false` for each discovered driver. Git 2.54.0 uses the last value for these keys and treats an empty filter command as disabled. The environment pairs override file configuration and accept filter names containing `=`. Both implementations unwrap the `/usr/bin/git` launcher via `xcode-select -p` before applying the sandbox. Apple Git 2.54.0 (Apple Git-157) was verified locally. A file whose stat information changed can appear modified when its clean filter transforms the content, as with Git LFS or git-crypt, and the diff can show raw working-tree content against the index. The policy applies to local reads on macOS, and SSH reads use normal Git behavior on the remote host. [Git config documentation](https://git-scm.com/docs/git-config/2.54.0) and [Git filter implementation](https://github.com/git/git/blob/v2.54.0/convert.c).

The read process runs under macOS `sandbox-exec` with process creation denied. Git 2.54.0 forks to run external commands, so this still blocks them if the repository config changes after filter discovery. Status and diff report changes to submodule commits and skip nested working-tree dirt, which requires a child Git process. Stash reads walk the stash reflog directly. Read-only diffs and history disable external diff and text conversion, and reads disable lazy fetching. User-initiated mutations and explicit remote-sync network operations continue to use the existing Git execution path. [Git subprocess implementation](https://github.com/git/git/blob/v2.54.0/run-command.c) and [Git stash list implementation](https://github.com/git/git/blob/v2.54.0/builtin/stash.c).

Local evidence supports this:

- Muxy implements a native source-control surface with staged/unstaged changes, history, PR list, commit, pull, push, branch switching, unified/split diffs, syntax highlighting, collapsed context, large-diff handling, and local diff comments.
- Thelm uses Pierre Diffs from Svelte for file and diff rendering, line selection, annotations, worker-backed highlighting, and app-owned comment state.
- cmux shows a bundled WebKit diff viewer can stream large patch input, update navigation incrementally, use worker-backed highlighting, and restore through an app-owned scheme.
- Xcode's comparison editor shows native diff views can handle side-by-side revisions, changed-line highlighting, navigation, and gutter actions.
- Ibudo's local comments are ephemeral composer context, not durable review threads.

Because Ibudo is no longer modeling PR review panes, the hard GitHub review-comment workflow is out of scope.

Git state, patch safety, staging, discard, comments, key routing and pane lifecycle remain in their existing native owners. The native session receives their projected documents and sends identity-bound intents back to them.

## Layer Model

Ibudo has two primary layers:

1. Native shell and system layer
2. Service/provider layer

Native shell owns:

- windows
- tabs
- split panes
- terminal panes
- SSH panes
- browser pane hosting
- sidebars
- Git panel
- Diff pane
- diff viewer
- WKWebView lifecycle for diff-rendering panes
- command palette
- app menu
- keymaps
- settings GUI
- config loading
- `client.sqlite` lifecycle

The server owns:

- PTYs and processes
- `server.sqlite`
- the workspace list and layout, which the native shell draws
- filesystem operations

Services/providers own (mostly in the server; diff payload generation and config parsing stay in the app):

- Git CLI execution
- GitHub operations via `gh`
- diff payload generation for the Svelte/Pierre renderer
- file system reads/writes
- SSH reads
- port detection
- config parsing
- state persistence
- activity logging

## Composer Comment Chips

Comment chips are composer-owned ephemeral context.

Creation sources:

- selected lines in a file preview
- selected lines or ranges in a local diff

Chip data:

- file path
- side when created from a diff
- line or line range
- selected text where useful
- user comment text

Lifecycle:

- chips live in the active composer draft
- chips are rendered into the composer text preview
- chips are cleared when the message is sent or discarded
- chips are only stored if unsent composer drafts are restored
- chips are not GitHub comments, PR review comments, or persistent repo annotations

## Config Sandwich

Terminal config should use a layered model:

1. Ibudo defaults
2. imported Ghostty config
3. user Ibudo TOML config
4. pane-specific overrides
5. app-required runtime overrides

Ghostty config should influence terminal behavior. Ibudo config should own app-wide behavior.

## State Boundaries

Workspace state (saved by the server):

- workspace name
- tabs
- split layouts
- pane types
- pane-scoped cwd/repo/url state
- startup commands
- sidebar state
- recent roots and repos

Runtime-only state:

- running terminal processes, held by the server
- composer drafts for current session
- transient focus state

App-wide state:

- themes
- keymaps
- browser profile metadata
- settings

Per-server state:

- snippets
- SSH profiles

External state:

- actual Git repos
- `~/.ssh/config`
- `gh` authentication
- browser cookies/profile storage

## Threading And Responsiveness

The UI thread should not run expensive work.

Off-main or cancellable work:

- Git status
- diffs
- GitHub metadata fetches
- file tree scanning
- file watching
- syntax highlighting
- SQLite writes
- port scanning
- SSH directory listing

Every contextual operation should carry enough identity to discard stale results when focus or cwd changes.
