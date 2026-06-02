# Ibudo Research Notes

This document captures research inputs gathered during early product planning.

## Local References

### cmux

cmux is one of the closest product references.

Observed direction:

- native macOS app
- Swift/AppKit
- libghostty terminal
- built-in browser panes
- split panes
- Ghostty compatibility
- remote SSH command surface

Useful ideas:

- `cmux ssh` creates remote-oriented sessions.
- Remote browser/network proxying is possible but complex.
- Remote daemon model is powerful but too much for Ibudo's first SSH model.
- Native app plus libghostty is a credible direction.

Ibudo should not copy the full remote daemon architecture initially.

### Thelm

Thelm is the strongest local reference for the composer, file viewer, changes panel, and Pierre Diffs integration.

Important lessons:

- Pierre Diffs helped achieve rich file and diff interactions that were hard with native surfaces.
- Thelm moved read-only file viewing from Monaco to Pierre Diffs to reduce bundle weight and improve review-oriented display.
- Inline comments were modeled as per-message draft context, not persistent annotations.
- Sent comments were stored as first-class message blocks.
- File comments stored path, line range, and comment.
- Diff comments stored old and new text because diff context can drift.
- Composer payload ultimately became canonical text.

Ibudo keeps the text-output composer idea but does not need Thelm's agent-centric context model.

### macterm

macterm is useful for native terminal lifecycle.

Important lessons:

- libghostty terminal views should be owned carefully because the terminal surface is tied to native view/layer lifecycle.
- SwiftUI should not casually destroy/recreate terminal views.
- Pane ownership matters.
- Ghostty config can be layered with app-specific overrides.
- App-specific settings should remain separate from imported Ghostty config.

### muxy

muxy is useful for terminal, cwd, file tree, and VCS patterns.

Important lessons:

- libghostty can provide cwd-related runtime events.
- OSC and shell integration are viable for terminal state tracking.
- File tree should be lazy and file operations should run off the main thread.
- Git status and ignored-file signals can enrich file tree rows.
- Native source-control surfaces can handle staged/unstaged changes, history, branch actions, commit, pull, push, PR lists, and standalone diff tabs.
- Native diff views can support unified/split modes, syntax highlighting, collapsed context, large-diff loading, synchronized split scroll, and local comment composers.
- `gh pr list --json` supports PR list workflows.

Ibudo should avoid muxy's project/worktree-first hierarchy because Ibudo's workspace model is not directory-bound.

### zed

Zed is useful as an interaction reference.

Useful ideas:

- terminal panel and center-pane terminal options
- splits
- terminal working directory settings
- Git panel
- project diff
- hunk staging
- command action IDs
- context-aware keymaps

Ibudo should borrow the action/keymap rigor, not the editor-first product model.

### warp

Warp is useful as a cautionary and technical reference.

Observed direction:

- custom Rust UI
- terminal model complexity
- SQLite use
- SSH and remote feature gaps

Ibudo should avoid a custom UI stack unless absolutely necessary.

## Public References

### Ghostty / libghostty

Ghostty is the terminal quality benchmark. libghostty is attractive because it avoids rebuilding terminal rendering, GPU behavior, and compatibility from scratch.

Risk:

- embedding APIs are young and require careful lifecycle handling.

### DiffsHub

DiffsHub demonstrates the class of surface Ibudo would need if PR review returned to scope:

- public GitHub diffs
- PRs
- comparisons
- commits
- patches
- large virtualized diff interface

It is built with Pierre FileTree and CodeView.

### Pierre Trees

Pierre Trees provides a path-first file tree model.

Relevant capabilities:

- selection
- focus
- search
- rename/drop event vocabulary
- Git status
- row annotations
- prepared input for large trees
- React API
- vanilla API
- SSR/hydration support
- CSS variable styling

Ibudo likely needs one primary tree type:

- native file tree for local filesystem operations

Pierre Tree remains useful reference material if a future web review surface is added.

### Pierre Diffs

Pierre Diffs provides code and diff rendering.

Relevant capabilities:

- code file rendering
- diff rendering
- React API
- vanilla API
- Shiki syntax highlighting
- theme support
- worker pool support for highlighting
- plain text first, then highlighted render
- line and diff structure suitable for review interactions

This strongly supports using embedded web surfaces for the Changes pane and standalone diff panel.

This is now the Ibudo direction for diff rendering: a native pane host embeds WKWebView running a bundled Svelte app around Pierre Diffs. Git state, mutations, stale-state validation, and composer-owned comments stay in Ibudo's native/app-owned model.

### GitHub CLI And API

`gh pr view --json` exposes many useful PR fields, including files, commits, reviews, review decision, checks, mergeability, labels, assignees, and status rollup.

Deep GitHub review comment and review thread workflows are out of scope because Ibudo no longer includes PR review panes.

## Architecture Implication

The research changes the earlier native-first recommendation into a more precise rule:

Ibudo should be native-first and keep local Git/change workflow authority native, while using WebKit for bundled diff rendering.

Native surfaces:

- terminal
- SSH terminal
- app shell
- sidebars
- command palette
- filesystem operations
- settings
- process control
- Git sidebar
- Changes pane host
- standalone diff panel host
- local comment chips

Bundled WebKit surfaces:

- Changes pane diff renderer
- standalone diff panel renderer

Those WebKit surfaces use Svelte and Pierre Diffs. This preserves terminal quality and keeps Git/comment workflows inside the app's native state model while letting Pierre own the high-quality diff rendering and selection interactions.
