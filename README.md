<h1 align="center">
  <img src="design/ibudo.gif" alt="ibùdó" width="160" />
  <br />
  ibùdó
</h1>

<p align="center">
  A native, local-first macOS workspace powered by <code>libghostty</code> for terminal-first software work.
  <br />
  <a href="#about">About</a>
  ·
  <a href="#features">Features</a>
  ·
  <a href="#install">Install</a>
  ·
  <a href="#getting-started">Getting started</a>
  ·
  <a href="guide/README.md">User Guide</a>
  ·
  <a href="#configuration">Configuration</a>
  ·
  <a href="#building-from-source">Building from source</a>
  ·
  <a href="#license">License</a>
</p>

![ibùdó workspace with split terminals and the Git sidebar](design/showcase/workspace.png)

## About

I am a terminal hermit and I created ibùdó because I wanted to work on my Mac mini, which stays at home, from my MacBook, which moves with me, as though I were sitting at the Mac mini.

ibùdó is a native macOS app built with Swift, AppKit, and `libghostty`. It brings together terminal panes, split layouts, remote Mac workspaces, file navigation, Git, diffs, SSH, browser previews, snippets, and a tab-wide text composer in one window.

Everything stays local. There is no account, no cloud sync, and no telemetry. ibùdó is also not a code editor. File views are read-only previews so your shell and editor stay in charge.

## Features

- **Remote Mac workspaces.** Connect over your own network or SSH to another Mac running the ibùdó terminal server to use its workspaces, persistent terminal sessions, file trees, and Git repositories from your laptop. Each server gets its own color so you can tell where a workspace lives at a glance.
- **Native `libghostty` terminals and persistent sessions.** GPU-accelerated terminal panes, splits, tabs, workspaces, floating panes, and always-on-top popups backed by a background terminal server so running shells survive app restarts.
- **Context-aware sidebars.** File tree and Git follow the working directory of whichever terminal or SSH pane you focus, and Ports follows its host — both locally and over SSH.
- **Built-in Git, diffs, and GitHub PRs.** Stage files or hunks, resolve merge conflicts, switch branches, inspect stashes and commit history, read diffs, and browse pull requests via `gh`.
- **Zero-config Neovim and tmux integration.** Automatically discovers running `nvim` and `tmux` (3.2+) locally, in forwarded workspaces, and over SSH to follow your active file and working directory. An optional bundled `ibudo.nvim` plugin adds `:IbudoComment` and `:IbudoOpen*` commands.
- **Universal composer and comment chips.** Draft multiline text with line-referenced comments from file previews, diffs, or Neovim, then paste cleanly into any terminal pane. Handy for shell workflows, CLI tools, and coding agents alike.
- **SSH, browser, and ports panes.** Open system `ssh` panes from `~/.ssh/config` with Keychain-assisted credentials, detect active local and SSH dev-server ports, and browse pages inside embedded WebKit browser panes.
- **Notifications and program status.** Programs and coding agents running in panes can emit OSC 9/777 notifications and OSC 7501 program status (`idle`, `working`, `blocked`, `done`, `error`). ibùdó surfaces them in the notifications bell, workspace attention indicators, and macOS notifications, synced across every Mac viewing the pane.
- **Scriptable over local sockets.** Coding agents and scripts can drive ibùdó over its local Unix sockets using the bundled [ibùdó skill](agents/skills/ibudo/SKILL.md) to inspect layouts, read or send input to local, SSH, and remote Mac panes, manage splits and tabs, or query ports and activity without using the GUI.
- **Keyboard-first control.** Fuzzy command palette with dedicated scopes (files, commands, open panes, programs, branches, PRs, stash, history, remotes, snippets, SSH, tmux, workspaces), leader key groups, and keybindings editable in **Settings → Keybindings** or `~/.config/ibudo/keymap.jsonc` (validated by an offline JSON Schema).

### Diff and composer

![Inline Git diff in the sidebar with the bottom composer open](design/showcase/diff-and-composer.png)

### Scoped command palette

![Command palette entering the Files scope and filtering results](design/showcase/command-palette.gif)

## Install

### Requirements

- macOS 26.0 or later on Apple Silicon (`arm64`)
- Optional tools detected automatically: `git`, `gh` (GitHub PRs), `tmux` 3.2+, `nvim`

### Download

Download the signed and notarized `Ibudo.dmg` from the [latest GitHub release](https://github.com/the-asylcreek-s/ibudo/releases/latest) and drag `ibùdó` into `/Applications`.

Installed builds check for updates automatically via Sparkle.

## Getting started

When you are not sure where a feature or keybinding lives, press `⌘K` to open the Command Palette (or `⌘P` for quick file search). From `⌘K` you can run commands, jump to open panes on this Mac or connected Macs, launch saved programs, and enter scopes for files, Git branches and PRs, SSH profiles, tmux sessions, snippets, and workspaces.

| Keybinding | Action |
| --- | --- |
| `⌘K` | Open Command Palette |
| `⌘P` | Quick file search |
| `⌘T` | New workspace tab |
| `⌘⇧T` | New terminal pane in the current slot |
| `⌘D` / `⌘⇧D` | Split pane right / split pane down |
| `⌘⌥←/→/↑/↓` | Move focus between slots |
| `⌘W` | Close active pane |
| `⌘,` | Open Settings |

Read the [User Guide](guide/README.md) for a walkthrough of everything ibùdó includes:

- [Start Here](guide/README.md) — workspaces, tabs, slots, and the UI layout
- [Panes & Layouts](guide/panes-and-layouts.md) — terminals, splits, slots, floating panes, popups, programs, browser, file previews, and diffs
- [Command Palette & Keybindings](guide/command-palette-and-shortcuts.md) — palette scopes, leader keys, default keybindings, Settings → Keybindings, and `keymap.jsonc`
- [Sidebars, Git, Composer & Snippets](guide/sidebars-and-workflows.md) — context-following panels, Git/PRs, ports, composer, and comment chips
- [Remote Macs & SSH](guide/remote-and-ssh.md) — remote Mac workspaces, managed SSH panes, uploads, and port forwarding
- [Integrations & Automation](guide/integrations.md) — Neovim, tmux, OSC notifications/status, and local socket control
- [Settings & Appearance](guide/configuration.md) — `config.toml`, floating vs. docked bar, themes, and Ghostty config

## Configuration

ibùdó stores user configuration under `~/.config/ibudo/`:

- `~/.config/ibudo/config.toml` holds app preferences, appearance, terminal defaults, and Ghostty config integration. See [Settings & Appearance](guide/configuration.md).
- `~/.config/ibudo/keymap.jsonc` layers your keybinding changes over the built-in defaults (editable directly or in **Settings → Keybindings**). New files reference the offline JSON Schema bundled at `/Applications/Ibudo.app/Contents/Resources/schemas/keymap.schema.json` for editor completions and validation. See [Command Palette & Keybindings](guide/command-palette-and-shortcuts.md).

To enable the optional Neovim commands, point your plugin manager at the copy ibùdó maintains on launch:

```lua
{
  dir = vim.fn.expand("~/.ibudo/integrations/ibudo.nvim"),
  name = "ibudo.nvim",
  lazy = false,
}
```

No configuration is needed for Neovim or tmux discovery on its own.

To let a coding agent control ibùdó over its local sockets, install or point your agent at [`agents/skills/ibudo`](agents/skills/ibudo/SKILL.md).

## Building from source

### Prerequisites

- Xcode with the macOS SDK and Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` if missing)
- Go 1.26+ (for `TerminalServer` and `RemoteHelpers/ibudo-remote`)
- [`just`](https://github.com/casey/just) and [`xcodegen`](https://github.com/yonaskolb/XcodeGen) (`brew install just xcodegen`)

### Build and run

```sh
just run
```

`just generate` builds the patched `GhosttyKit` framework and embeds the terminal server automatically before generating `Ibudo.xcodeproj`.

To run the core test suites:

```sh
just swiftpm-test
just terminal-server-test
just remote-helper-test
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full list of development and test commands.

## Origin of the name

*ibùdó* is a Yoruba word meaning station, camp, or base, so ibùdó is a home base you work from and connect back to wherever you are.

## Contributing

Bug reports, ideas, and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR, and see [SECURITY.md](SECURITY.md) for reporting security issues.

## License

ibùdó is released under the [MIT License](LICENSE).

Terminal emulation is powered by [Ghostty](https://github.com/ghostty-org/ghostty) (`libghostty`). Third-party licenses are included in the app bundle and under [`licenses/`](licenses).
