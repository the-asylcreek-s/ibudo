# Integrations & Automation

## Neovim

No setup is needed for ibùdó to discover a running Neovim — locally, in remote Mac workspaces, or inside a managed SSH pane (including Neovim running inside `tmux`). ibùdó automatically follows the editor's active file, working directory, and open buffers.

### Optional `ibudo.nvim` plugin

On launch (and on managed SSH connect), ibùdó keeps a bundled Neovim plugin up to date at `~/.ibudo/integrations/ibudo.nvim`. Load it with your plugin manager to add commands that talk back to ibùdó:

```lua
{
  dir = vim.fn.expand("~/.ibudo/integrations/ibudo.nvim"),
  name = "ibudo.nvim",
  lazy = false,
}
```

**Open in ibùdó:**
- `:IbudoOpenCurrent` — open the current file in a File Preview pane
- `:IbudoOpenPath {path}` — open a specific loaded buffer path
- `:IbudoOpenUnderCursor` — open the path under the cursor
- `:'<,'>IbudoOpenSelection` — open the selected text as a path

**Send comments to the Composer:**
- `:IbudoComment` (or `:2,5IbudoComment`) — prompt for a comment on the current line or range and add it as a comment chip in the current tab's Composer (including unsaved buffer edits)
- `:IbudoCommentRetry` — resend the last comment if ibùdó wasn't attached when you submitted it

You can also bind native Lua operators in your Neovim config:

```lua
local ibudo = require("ibudo")
vim.keymap.set({ "n", "x" }, "<leader>ic", ibudo.comment_operator, { expr = true })
vim.keymap.set("n", "<leader>icc", ibudo.comment_line, { expr = true })
```

To turn off automatic attachment for newly opened terminals, disable **Settings → Terminal → Detect Neovim** (`terminal.nvim_discovery = false`).

---

## tmux

No `tmux.conf` changes are required. Run ordinary **`tmux` (3.2 or newer)** locally, in remote Mac workspaces, or over SSH:

- ibùdó detects running tmux clients automatically and follows your active session, window, and pane.
- Press **`<leader> f t`** (or `⌘K` → **tmux**) to browse and jump between tmux sessions, windows, and panes.
- Automatic Neovim discovery inside tmux relies on tmux discovery.

To turn off automatic attachment for newly opened terminals, disable **Settings → Terminal → Detect tmux** (`terminal.tmux_discovery = false`).

---

## Notifications & program status

Shell commands, build tools, and coding agents running inside your panes can surface progress and attention states directly in ibùdó:

- **Notifications:** supports **OSC 9** and **OSC 777** terminal notifications.
- **Progress bars:** supports **OSC 9;4** progress reports.
- **Program status:** supports **OSC 7501** (`idle`, `working`, `blocked`, `done`, `error`), including blocked kinds (`permission`, `question`, `auth`).

ibùdó displays these in the **notifications bell** on the bottom bar, workspace and tab attention indicators, and the macOS Dock badge. When a pane you aren't currently viewing finishes or needs attention, the bell says so in words while ibùdó is in front, and you get a macOS notification when it isn't. Finished panes stay marked unread while the window is closed, and status syncs across every Mac viewing the same remote workspace.

Configure macOS notifications, sounds, and the Dock badge in **Settings → General → Notifications**. With macOS notifications off, everything waits in the bell and there is no sound.

---

## Scripting & coding agents

ibùdó exposes two local Unix sockets so scripts and coding agents can inspect and control your workspace without touching the GUI:

- **Terminal server (`IbudoServer`):** headless access to list panes, read screen/scrollback text, send input (with prompt-idle guards), run/spawn shells, reach connected remote Macs, and query ports, files, SSH profiles, and activity.
- **App local control (`Ibudo.app`):** inspect live focus/split layouts, create or arrange workspaces/tabs/splits/panes, run allowlisted actions, and query Command Palette search results.

Point your coding agent at the bundled skill in [`agents/skills/ibudo/SKILL.md`](../agents/skills/ibudo/SKILL.md), which ships with a zero-dependency Python helper (`scripts/ibudo.py`).
