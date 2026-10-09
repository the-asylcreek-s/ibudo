# Ibudo Product Boundary Contract Design

Date: 2026-06-02

## Purpose

This document defines Ibudo's product boundary for `product-contracts.01`.

It is a product charter and scope gate. It states what Ibudo is, what surfaces belong in the product shape, and which adjacent products or features are intentionally out of scope.

## Product Charter

Ibudo is a local-first macOS desktop cockpit for a power-user solo developer.

It combines selected terminal, pane/layout, Git/file context, SSH, browser preview, snippets, ports, notifications, and composer workflows into one app. The goal is not to replace Thelm, tmux, or any single tool wholesale. Ibudo is informed by the parts of those tools that fit the desired workflow: terminal-first interaction, durable layouts, contextual files and diffs, and deterministic text composition.

Ibudo must work fully without agents. Agents may run inside terminal or SSH panes like any other command, and they may receive composer output like any other terminal process. Ibudo does not model agents as first-class entities.

## Target User

The primary target user is the creator: a power-user solo developer who wants a local desktop cockpit for software work.

Broader developer usefulness is allowed when it follows naturally from this target. It should not introduce team, cloud, collaboration, account, or administration scope.

## Product Goals

- Provide a local-first desktop cockpit with no required account, cloud sync, or hosted backend.
- Make terminal and SSH panes first-class product surfaces.
- Preserve workspace, tab, split, pane, and sidebar layout intent across app restarts.
- Keep focused terminal-like panes as the source of cwd-dependent context.
- Provide read-only file preview and rich local diff/change review without becoming an editor.
- Support local Git workflows and scoped GitHub PR management without becoming a PR review product.
- Provide a universal composer that emits deterministic structured text.
- Support snippets, ports, SSH management, notifications, command palette access, keymaps, and theming.
- Keep errors, recovery, and diagnostics local, inspectable, and actionable.

## Product Non-Goals

- No built-in code editor.
- No cloud workspace, account system, sync service, or hosted backend.
- No multi-user collaboration.
- No agent-first IDE behavior.
- No agent orchestration model.
- No public plugin API initially.
- No PR review panes.
- No GitHub review comments or persistent review-thread workflow.
- No process, live session, or terminal scrollback restore initially.
- No general automation engine.
- No telemetry.

## Pane Types

Ibudo's agreed pane types are:

| Pane type | Product role |
| --- | --- |
| Terminal | Local shell surface and primary command workspace. |
| SSH terminal | Remote shell surface created as an Ibudo-owned SSH pane. |
| Browser | General WKWebView browser surface for web previews and local ports. |
| File preview | Read-only file, image, media, and document reference surface. |
| Changes | Captured repo diff and staging surface. |

Pane types own stable context. They do not automatically retarget when focus changes elsewhere.

## Panel Types

Ibudo's agreed daily panel types are:

| Panel type | Product role |
| --- | --- |
| Files | File tree and file actions for the focused terminal or SSH cwd. |
| Git | Repo status, changes, commit, branch, stash, sync, and scoped PR management. |
| Snippets | Reusable text blocks for composer, paste, and copy workflows. |
| Ports | Local detected ports and actions such as open, copy, and kill. |
| SSH | SSH host discovery, connection actions, and SSH profile management. |
| Notifications | Attention surface for pane-targeted notifications and unread markers. |

Panels are sidebar/tool surfaces. Contextual panels retarget from the last focused terminal-like pane unless opened as a captured pane.

## Diagnostic Surfaces

Activity Log is a local diagnostic record. The existing Activity right-sidebar mode shows readable app-wide history of meaningful operations, failures and recovery. A secondary diagnostics view contains action/terminal context, database summary, recent failures and service health.

This diagnostic surface does not become a pane, follow terminal cwd, or introduce workspace/tab/pane selectors. It records important operations, failures, recovery events, and diagnostic context, rather than a general activity or audit feed. See the [diagnostics panel design](2026-10-07-ibudo-activity-diagnostics-03-design.md).

## Boundary Rules

### Editor Boundary

Ibudo previews files. It does not edit files.

File preview panes are read-only. Conflict editing, source editing, and complex text editing happen in a terminal or external editor.

### Agent Boundary

Agents are incidental terminal workloads.

Ibudo may help a user paste deterministic composer output into a terminal process running an agent, but it does not own agent plans, chats, permissions, sessions, tool calls, or orchestration.

### Startup Command Boundary

Startup commands are terminal or SSH pane presets.

They are allowed for newly created or config-authored panes, such as a Codex terminal, lazygit terminal, dev server terminal, or project shell. They are not a general automation engine, background job model, one-shot command pane system, or process restore mechanism.

Restored terminal and SSH panes start as fresh sessions from saved context. Restored panes do not rerun prior startup commands.

### Git And PR Boundary

Ibudo owns local Git workflows through native repo-scoped models and services.

The Git panel may include PR list, create, open, checkout, close, and merge actions through `gh`. It does not include PR review panes, GitHub review comments, persistent review threads, or GitHub-style review submission.

Local diff comments are composer-owned context chips. They are not durable PR review comments.

### Cloud And Collaboration Boundary

Ibudo is local-first and single-user.

No feature should require an account, hosted backend, cloud sync, multi-user state, shared workspace, organization administration, or telemetry pipeline.

### Restore Boundary

Ibudo restores layout and intent, not live runtime state.

Workspace tabs, pane records, split layout, captured file paths, captured repo context, browser URL/profile state, and terminal cwd context can restore. Running processes, SSH processes, previous commands, startup-command execution, and terminal scrollback are not restored initially.

## Completion Evidence

`product-contracts.01` is complete when:

- Product goals and non-goals are documented.
- Pane types and panel types are listed.
- Scope exclusions are explicit enough to reject unrelated features.
- Later app-shell, pane, command, Git, composer, storage, and diagnostics work can cite this contract when deciding whether a feature belongs in Ibudo.
