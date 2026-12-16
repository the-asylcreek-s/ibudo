# ibudo.nvim

Optional Neovim commands for Ibudo.

Ibudo finds a running Neovim by itself, locally, in forwarded workspaces and over
SSH, and needs no configuration for that: it follows the editor's current file,
working directory and buffers. This plugin only adds the commands below, which
ask Ibudo to act. Without it, Ibudo still shows the editor and can open files in it.

Load it from your Neovim configuration:

```lua
{
  dir = vim.fn.expand("~/.ibudo/integrations/ibudo.nvim"),
  name = "ibudo.nvim",
  lazy = false,
}
```

or `vim.opt.runtimepath:append("/path/to/ibudo.nvim")`. `plugin/ibudo.lua` defines the
commands; the plugin changes no configuration and installs no keymaps.

## How it talks to Ibudo

When Ibudo attaches to a Neovim it sets `vim.g.ibudo_channel`, and the commands
send their requests on that channel. Without it, a comment reports
"Ibudo is not attached to this Neovim" and is kept for `:IbudoCommentRetry`.

To stop Ibudo attaching to Neovim (and so disable these commands), set
`tool_discovery = false` in the `[terminal]` section of the Ibudo configuration.

## Open in Ibudo

| Command | Opens |
| --- | --- |
| `:IbudoOpenCurrent` | the current file |
| `:IbudoOpenPath {path}` | the given path |
| `:IbudoOpenUnderCursor` | the path under the cursor |
| `:'<,'>IbudoOpenSelection` | the selected text as a path |

Ibudo opens only the editor's current file or files loaded in its buffers. For any
other path, or when the request fails, the command opens the file with `:edit` and
shows the error code Ibudo answered with.

## Source comments

Add these optional mappings to your own config:

```lua
local ibudo = require("ibudo")
vim.keymap.set({ "n", "x" }, "<leader>ic", ibudo.comment_operator, { expr = true })
vim.keymap.set("n", "<leader>icc", ibudo.comment_line, { expr = true })
```

`<leader>ic` starts a native operator: finish with a motion such as `2j`, `gg`, `G`
or `ip`. `<leader>icc` comments the current line; `3<leader>icc` comments three
lines. In Visual mode `<leader>ic` takes the selected lines.

`:IbudoComment` comments the current line; `:2,5IbudoComment` takes an Ex range. The
plugin prompts with `vim.ui.input` and adds a source comment to the composer of the
Ibudo tab the editor runs in. Named unsaved edits are captured from the buffer. A
cancelled or blank prompt sends nothing. Comment text is limited to 8192 UTF-8
bytes; Ibudo truncates source excerpts at 65536 bytes.

A failed comment keeps its text and snapshot for `:IbudoCommentRetry`, which resends
it with the same comment ID, so a comment whose reply was lost is not added twice.
Error codes: `not_attached`, `stale_tool_identity`, `stale_tool_context` (the file
is not loaded in the editor, or the pane is gone), `invalid_comment`,
`invalid_remote_path`, `tool_unavailable`.
