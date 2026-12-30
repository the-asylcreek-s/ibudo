# ibùdó User Guide

ibùdó is a native macOS workspace built around `libghostty` terminals, persistent sessions, context-aware sidebars, and remote Mac / SSH workflows. It is not a code editor — file views are read-only previews so your shell and editor stay in charge.

## When in doubt, press `⌘K`

If you don't know a keybinding or aren't sure whether ibùdó supports something, press **`⌘K`** to open the **Command Palette**.

![Command palette filtering results](../design/showcase/command-palette.gif)

From `⌘K` you can run commands, jump to open panes across this Mac and connected Macs, launch saved programs, and enter scopes for files, Git branches/PRs/stashes/history, SSH profiles, tmux sessions, snippets, and workspaces. For direct file search, press **`⌘P`**, or jump straight into any scope with the leader key (`⌃,` by default) followed by `f` — for example `⌃, f w` for workspaces, `⌃, f p` for open panes, `⌃, f x` for programs, or `⌃, f h` for SSH.

## How ibùdó is organized

```text
Workspace (local Mac or connected remote Mac)
 └── Tab (⌘T to create, ⌘1–⌘9 to switch)
      └── Split layout (⌘D split right, ⌘⇧D split down)
           └── Slot (holds one or more stacked panes)
                └── Pane (Terminal, SSH, Browser, File Preview, or Diff)
```

- **Workspaces** group related tabs and live either on this Mac or on a connected remote Mac running the ibùdó server. Linked servers get their own color so you can tell where a workspace lives at a glance.
- **Tabs** hold a split layout, a tab-wide Composer, and sidebar state.
- **Splits and Slots** are the key difference from tmux or Ghostty:
  - **Split** (`⌘D` right, `⌘⇧D` down) divides the tab into side-by-side or stacked **slots**.
  - **New pane in slot** (`⌘⇧T`) stacks another pane inside the *current* slot, like a sub-tab, without changing your split layout. Switch panes inside a slot with `⌃1`–`⌃9`.
- **Panes** can be local terminals, managed SSH terminals, embedded web browsers, read-only file previews, or pinned Git diff views.

## What's on screen

![ibùdó workspace with split terminals and the Git sidebar](../design/showcase/workspace.png)

- **Main area:** your active tab's split layout and panes. Unfocused splits dim slightly so the active pane stands out.
- **Right sidebar:** switches between **Files**, **Git**, **Snippets**, **Ports**, **SSH**, and **Activity**. Files and Git follow the working directory of whichever terminal or SSH pane you focus, and Ports follows its host.
- **Bottom bar:** holds your workspace switcher, tab strip, sidebar toggles, composer toggle, and notifications bell. It starts **docked** below your panes, or you can switch it to **floating** glass controls in Settings (`⌘,`) → Appearance → Bottom bar.
- **Composer:** a tab-wide multiline drawer for drafting prompts or commands with line-referenced comments from files, diffs, or Neovim, then pasting into any terminal pane.

## Essential keybindings

| Keybinding | Action |
| --- | --- |
| `⌘K` | Open Command Palette |
| `⌘P` | Quick file search |
| `⌘T` | New workspace tab |
| `⌘1`–`⌘9` / `⌘0` | Switch to tab 1–9 / last tab (`⌃Tab` / `⌃⇧Tab` for next / previous) |
| `⌘⇧T` | New terminal pane in the current slot |
| `⌃1`–`⌃9` | Switch panes inside the current slot |
| `⌘D` / `⌘⇧D` | Split pane right / split pane down |
| `⌘⌥←/→/↑/↓` | Move focus between slots |
| `⌘⌥↩` | Maximize / restore focused pane |
| `⌘W` | Close active pane |
| `⌘,` | Open Settings |

## Guide contents

- **[Panes & Layouts](panes-and-layouts.md)** — Terminal panes, splits vs. slots, floating panes, popups, Programs, Browser panes, File Previews, and Diff panes
- **[Command Palette & Keybindings](command-palette-and-shortcuts.md)** — All 14 palette scopes, leader key groups, complete default keybindings, **Settings → Keybindings**, and editing `keymap.jsonc`
- **[Sidebars, Git, Composer & Snippets](sidebars-and-workflows.md)** — Context-following Files, Git & GitHub PRs, Ports, Composer & comment chips, and Snippets
- **[Remote Macs & SSH](remote-and-ssh.md)** — Remote Mac workspaces vs. managed SSH panes, SSH profiles, uploads, and port forwarding
- **[Integrations & Automation](integrations.md)** — Zero-config Neovim & tmux, `ibudo.nvim`, OSC notifications/status, and local socket control
- **[Settings & Appearance](configuration.md)** — `config.toml`, floating vs. docked bar, themes, Ghostty config, and noise filters
