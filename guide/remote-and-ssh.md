# Remote Macs & SSH

ibùdó supports two distinct remote workflows:

| Mode | Remote machine | Best for |
| --- | --- | --- |
| **Remote Mac workspaces** | Another Mac running ibùdó's server | Working on a Mac mini / desktop from your laptop with shared workspaces, persistent terminals, Files, Git/PRs, and notifications |
| **Managed SSH panes** | Any Linux or macOS host over SSH | Connecting to servers, VMs, or dev boxes with remote cwd tracking, Files/search, Git/PRs, uploads, and port forwarding |

---

## Remote Mac workspaces

Connect over SSH to another Mac running ibùdó's server so its workspaces, persistent terminal sessions, file trees, Git repos, and notifications appear natively in your window alongside your local workspaces.

### Setup

1. **On the remote Mac:** install ibùdó (same release/protocol version as your laptop).
   - Enable **Settings (`⌘,`) → Servers → Start ibùdó server at login** so your laptop can connect after login even when the ibùdó window is closed (approve ibùdó in macOS **System Settings → General → Login Items & Extensions** if prompted).
2. **On this Mac:** make sure **SSH key login** works to the remote Mac (verify the host key once with `ssh` if needed), and create a saved **SSH profile** for it.
3. Open **Settings (`⌘,`) → Servers → Add Server…**, pick that SSH profile, and optionally set a display name.

### Working with remote servers

- **Color coding:** assign each remote server a color in **Settings → Servers** so you can tell which Mac owns a workspace at a glance.
- **Switching:** switch between local and remote workspaces from the bottom bar switcher or **`<leader> f w`** (`Workspaces` scope in `⌘K`).
- **Shared state & transfers:** terminal sessions, Files/Git panels, and pane notifications stay synced across every Mac viewing the same workspace. You can also drag and drop files or paste images/media directly into a remote Mac pane to upload them, or use **Copy Files…** (`⌘K` or the menu bar) to copy files in any direction between this Mac, connected remote Macs, and active SSH sessions.
- **Managing servers:** add servers or turn them on/off from `⌘K` or **Settings → Servers**; rename, retry offline connections, or remove a server (only removes it from this Mac) in **Settings → Servers**.

---

## Managed SSH panes

Managed SSH panes connect to any Linux or macOS machine using system OpenSSH while powering ibùdó's context-aware sidebars and remote features.

> **Note:** Typing plain `ssh host` inside a local terminal runs an ordinary shell command and does not create a managed SSH pane. Connect through a saved SSH profile to get remote cwd, Files, Git, Ports, uploads, and tool discovery.

### Creating and importing SSH profiles

- Open the **SSH** sidebar, press **`<leader> f h`** (`SSH` scope — `Return` connects, `⌘K` edits or deletes), or run **Create SSH Profile** in `⌘K`.
- **Import from `~/.ssh/config`:** click **Import** in the SSH sidebar (or run **Import OpenSSH Config** in `⌘K`) to preview and import host blocks without modifying your config file.
- **Using OpenSSH aliases:** create a profile with your SSH alias in **Address** and leave **Username**, **Port**, and other fields blank. ibùdó leaves unset fields to OpenSSH (it does not force port `22`), so wildcards, `Match` blocks, and `SetEnv` in `~/.ssh/config` keep working automatically. Any field you fill in overrides your SSH config.
- Profiles also support favorites, Keychain-saved credentials, and OpenSSH fields (`ProxyCommand`, `ConnectTimeout`, `StrictHostKeyChecking`, `UserKnownHostsFile`, `LogLevel`). Saved credentials are not auto-filled; insert them when prompted via `⌘K` (**Insert SSH Login Password**, **Insert SSH Key Passphrase**, or **Insert SSH Administrator Password**).

### What managed SSH panes provide

- **Automatic remote cwd tracking:** bootstraps over the pane's authenticated SSH connection without editing remote shell startup files or `AcceptEnv`. The status dot on the pane header's profile badge shows connection health — hover it to see details (**Connected** when active, plus **Reconnect** and **Retry helper** controls). If a connection or helper fails, an overlay card explains why. **Reconnect SSH Pane** in **`⌘K`** does the same for the current pane once its connection has dropped, and you can give it a key in **Settings → Keybindings**.
- **Remote Files, previews & search:** the **Files** sidebar and **`⌘P`** quick search work on the remote directory (respecting your custom noise filters). Remote file previews include a **Download** action (saved to **Settings → Startup & Storage → Downloads folder**, or prompting for a destination if unset).
- **Remote Git & GitHub PRs:** the **Git** sidebar, pinned **Diff panes**, and Git palette scopes (branches, stashes, history, remotes, and PRs when `gh` is available on the remote host) work directly on repositories inside the SSH pane.
- **File transfers:** drag and drop files or paste images/media directly into a remote pane to upload them, or use **Copy Files…** (menu bar or `⌘K`) to copy files in any direction between this Mac, connected remote Macs, and SSH sessions.
- **SSH Ports & browser forwarding:** the **Ports** sidebar lists listening ports on the SSH host with **Copy URL** and **Open** (opens in your system browser over a forwarded local URL). Opening a `localhost` URL in an embedded **Browser pane** from an SSH pane badges the pane with that host and automatically forwards extra `localhost` ports the page requests.
- **Remote Neovim & tmux:** ibùdó discovers `nvim` and `tmux` (3.2+) on the remote host automatically and deploys/refreshes its optional Neovim plugin to `~/.ibudo/integrations/ibudo.nvim`. See [Integrations & Automation](integrations.md).
- **Auth prompts:** OpenSSH handles host trust, password, and passphrase prompts directly in the terminal (use `⌘K` to insert Keychain-saved credentials at the prompt); panes left waiting at an auth prompt for two minutes close automatically.
