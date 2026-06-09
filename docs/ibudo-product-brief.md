# Ibudo Product Brief

Ibudo is a local-first desktop workspace cockpit for software work. It combines terminal-first development, panes, Git, file navigation, SSH, browser previews, snippets, and a universal text composer in one app.

The goal is to replace a personal stack that currently includes Thelm and tmux, while preserving the parts that make terminal work fast: shell control, cwd-aware context, split layouts, keyboard-heavy operation, and direct command execution.

Ibudo is not an agent-first IDE and not a code editor. Agents may run inside terminals like any other command, but the app should work fully without an agent.

## Core Principles

- Local-only app, no account, cloud sync, or hosted backend.
- Desktop app first, starting with macOS.
- GUI and terminal both matter; use each where it fits.
- Terminal and SSH panes are first-class, not embedded afterthoughts.
- Ibudo currently presents one predefined workspace; tabs save layout and app state inside it.
- Future user-managed workspaces should not be bound to a single project directory.
- Focused terminal or SSH pane drives cwd-dependent panels.
- Panes may have their own scoped context when created.
- Features should be available from the command palette wherever possible.
- App state should be recoverable, inspectable, and mostly editable.
- No built-in editor. File views are preview/reference surfaces.

## Product Shape

Ibudo has one main window with:

- One predefined workspace
- Tabs inside that workspace
- Split panes inside each tab
- Left or right sidebars for panels
- Global-per-tab composer
- Command palette
- App-wide theming
- Persistent layouts

Tabs are generic containers. Panes carry the actual specificity.

Expected pane types:

- Terminal
- SSH terminal
- Browser
- File preview
- Changes

Expected panels:

- File tree
- Git
- Snippets
- Ports
- SSH/SCP-related surfaces
- Activity log

## Non-Goals For Now

- Building a full code editor
- Cloud sync
- Multi-user collaboration
- Agent orchestration as the core product
- Public plugin API
- PR review panes
- Remote Git and remote ports in the first version
- Process/session restore after app restart
- Full accessibility audit or localization
- User-managed multiple workspaces

## Name

The working product name is Ibudo.
