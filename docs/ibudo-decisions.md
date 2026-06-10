# Ibudo Decision Log

This document captures product and architecture decisions made during early brainstorming.

## App Model

- Ibudo is a standalone desktop app.
- It should be local-only.
- It should have one main window.
- It should eventually support manually created workspaces.
- The current product starts with one predefined workspace and hides workspace management controls.
- Workspaces are not automatically created from directories or flows.
- Workspaces persist layout and app state.
- Workspaces are not bound to one cwd.
- Themes are app-wide, not workspace-specific.

## Tabs, Panes, And Panels

- A tab houses many panes.
- Pane type determines behavior.
- Panels depend on the cwd of the focused terminal or SSH pane.
- Panes are scoped to the cwd or repo they were created for when applicable.
- Terminal and SSH panes continuously track their own cwd where possible.
- New terminal panes inherit the cwd of the currently focused pane.
- New terminal tabs also open their first terminal pane at the cwd of the previously focused pane.
- Focused terminal pane should drive most cwd-dependent features.

## Terminal

- Ibudo should be able to replace tmux for layout use cases.
- Layout persistence is required.
- Process restore is not required initially.
- Pane-level startup commands are included immediately.
- Ghostty is the terminal quality reference.
- Ibudo should use libghostty where feasible.
- Ibudo should read Ghostty config for terminal defaults.
- Ibudo may own app-specific keys such as opacity, blur, theming, panes, and keymaps.
- Ghostty config should be read at launch and on explicit reload, not watched continuously.

## Composer

- The composer is a general command composer.
- It can send to the currently focused target, including terminal panes, SSH panes, running terminal processes, or input boxes.
- The composer output is always text.
- For now, sending to terminal or SSH means paste only.
- The app does not automatically press Enter after paste.
- The composer output should be deterministic and previewable.
- Composer draft state is global per tab.
- Composer draft state only needs to survive during the running session for now.

Composer rendering rules:

- Regular text body becomes text.
- Attached images become an images section with file paths.
- Comment pills become a comments section with file paths, line numbers, and comment text.

## Snippets

- Snippets start as reusable text blocks.
- Snippets can be inserted into the composer.
- Snippets can be pasted directly into terminal or SSH panes.
- Snippets can be copied.
- Users should be able to view and manage snippets.

## File Tree And File Preview

- File tree follows the focused terminal or SSH pane cwd immediately.
- File tree can show file contents.
- File preview is read-only.
- Ibudo is not building an editor.
- Remote file tree can show content when the app owns an SSH/SFTP side channel.
- Other remote panels may show "remote context unavailable" initially.
- Git-aware file tree context actions are deferred.

## Git And GitHub

- Git panel should be robust, aiming toward lazygit-level capability over time.
- Use local `git` CLI for repo operations.
- Use `gh` CLI for GitHub operations that remain in scope, such as listing or creating PRs from the Git panel.
- Local Git does not have one universal JSON mode, so use porcelain, NUL-delimited output, and custom formats where needed.
- `gh` supports JSON for many PR fields.

Git panel should eventually support:

- Status
- Changes
- Diffs
- Recent commits
- Commit
- Branches
- Fetch
- Pull
- Push
- Stash and stash list
- PR list
- Create PR
- View PRs

Initial Git surface should include:

- Status
- Changed files
- Diffs
- Stage and unstage files
- Stage and unstage hunks
- Commit
- Recent commits
- Branches
- Fetch
- Pull
- Push

## Changes Pane And Comment Chips

- The Changes pane is an expanded version of the changes section in the Git sidebar.
- The Changes pane is scoped to the repo/cwd context it was created for.
- The Changes pane uses a native pane host with a WKWebView renderer built with Svelte and Pierre Diffs.
- Git state, staging, discard, stale checks, and composer comment chips remain native/app-owned.
- Ibudo will not include PR review panes.
- Comment chips are ephemeral composer-owned file or diff selections.
- Comment chips are not persistent review state.
- Comment chips are cleared when the composer message is sent or discarded.
- Comment chips only need draft/session persistence if unsent composer drafts are restored.

## Browser

- Browser panes are generic by default.
- Contextual actions may open detected local ports in browser panes.
- Browser should support address bar, back, forward, reload, stop, and devtools.
- Browser profile should be global by default.
- Per-pane browser profile override should be allowed.

## SSH

- SSH should be a major first-class surface.
- Ibudo should heavily use `~/.ssh/config`.
- Ibudo can own the SSH connection where needed.
- SSH terminal panes should run system `ssh` in a PTY for compatibility.
- Remote file tree can use a separate app-owned SSH/SFTP connection.
- Shell integration should be automatic first, with fallback instructions when automatic setup fails.
- Hooks/OSC are the preferred path for cwd tracking.

## Command Palette And Keymaps

- As many actions as possible should be available from the command palette.
- Keymaps should be configurable.
- Keymaps and actions should be scoped where necessary.
- There should be a stable internal action registry.

## Config And State

- Config should use TOML.
- App-owned state should use SQLite.
- Users should be able to edit config in the GUI.
- Users should also be able to edit config files directly.
- SQLite should be used from the beginning because snippets, command search, file tree filtering, state, and activity data will need search/query behavior.

TOML should hold:

- User-editable config
- Keymaps
- Themes
- Terminal defaults and overrides
- App behavior settings

SQLite should hold:

- Workspaces
- Tabs
- Panes
- Split layouts
- Snippets
- Recent roots and repos
- Activity log
- Cwd and context state
- Browser profile metadata
- Composer draft state where useful

External stores:

- Browser profile directories
- `~/.ssh/config`
- `gh` auth
- Git repositories

## Theming

- Full app theming is required.
- Themes are app-wide.
- Theme should cover chrome, panels, file tree, git diffs, command palette, composer, terminal-adjacent surfaces, opacity, and blur.

## Performance

- Everything must feel important.
- If one surface lags, the whole app feels slow.
- Terminal responsiveness is critical.
- Git, file, port, and GitHub operations should run off the UI thread.
- Heavy surfaces should lazy-load and cancel stale work.
- Workspace restore should become usable before all metadata finishes loading.

## Errors And Activity

- Errors should appear in the relevant panel or pane.
- Keep an activity log.
- Activity log may be removed later if it proves unnecessary.
- Activity log should capture command results, git/gh failures, SSH failures, file operation failures, port actions, config reloads, validation issues, OSC events, and restore warnings.

## Accessibility

- Basics only initially.
- Core keyboard navigation, focus states, tooltips/labels, and contrast matter.

## Distribution

- Start small.
- Expected first user is the creator.
- The app may be shared with friends.
- No sync.
- No telemetry.
- Signing, notarization, auto-update, and public distribution can come later.
