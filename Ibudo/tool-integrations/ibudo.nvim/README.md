# ibudo.nvim

Manual Neovim helper for Ibudo terminal context.

Load it from an Ibudo-launched Neovim session:

```lua
vim.opt.runtimepath:append("/path/to/ibudo.nvim")
require("ibudo").setup()
```

The helper does not mutate Neovim config, shell config, package-manager config,
or dotfiles.

## Behavior

When Ibudo identity and a local-control endpoint are available, the helper
registers the Neovim instance, sends lifecycle updates and heartbeats, and
unregisters on exit.

Inside a supported `ibudo-tmux` binding, an existing Neovim process
automatically re-registers after Ibudo restarts. File routing may be briefly
unavailable while the tmux binding and new app route converge; no
Neovim restart or tmux config reload is required for an ordinary app restart.

Recovery does not promise to recreate context after the tmux server terminates,
and one tmux pane supports one owning Ibudo Neovim instance.

Registered helper capabilities:

| Capability | Behavior |
| --- | --- |
| `open_file_current_window` | Open a file in the current Neovim window. |
| `open_file_vertical_split` | Open a file in a vertical split. |
| `open_file_horizontal_split` | Open a file in a horizontal split. |

The `IbudoOpen*` commands ask Ibudo to open files in the owning app context. If
the endpoint is unavailable or rejects the request, they fall back to native
Neovim editing.

## Remote sessions

Install this same plugin on the remote host and launch ordinary `nvim`. The
plugin sends remote context through `ibudo-remote` when the remote shell provides
its helper path. Inside tmux, it can also discover `~/.ibudo/tool-helper` and probe the live client
route. A remote route takes precedence over inherited local endpoint variables;
a confirmed local client keeps the local lifecycle. No Neovim launcher wrapper
is required.

The helper resolves the current tmux pane to a unique live owning client for
each report. Missing or ambiguous ownership leaves remote context unavailable
until a unique route exists. A shared tmux session's inherited channel does not
choose the owner.

Remote mode reports files, buffers, and cwd and exposes Neovim's RPC endpoint for
Ibudo's file-open actions. The local `IbudoOpen*` commands described above are not
installed in remote mode.

## Navigation Ownership

This helper does not implement or advertise split movement and does not install
keymaps. Neovim and the user's configuration own movement between Neovim splits.

## Source comments

The plugin installs no keymaps. Add these optional mappings to your own config:

```lua
local ibudo = require("ibudo")
ibudo.setup()
vim.keymap.set({ "n", "x" }, "<leader>ic", ibudo.comment_operator, { expr = true })
vim.keymap.set("n", "<leader>icc", ibudo.comment_line, { expr = true })
```

With those mappings, `<leader>ic` starts a native Neovim operator. Finish with a motion such as `2j`,
`gg`, `G`, or `ip`. `<leader>icc` comments the current line; `3<leader>icc`
comments three lines, like `3cc`. In Visual mode, `<leader>ic` captures the
inclusive span of selected lines, including character and block selections.
Dot repeat captures a fresh selection and opens a fresh prompt.

`:IbudoComment` comments the current line; `:2,5IbudoComment` accepts an Ex range.
The helper prompts with `vim.ui.input` and adds a source comment to the originating
Ibudo tab's composer. Named unsaved edits are captured directly from the buffer.
It does not edit the source, registers, or open a preview. Cancel or whitespace
submits nothing. Comment text is limited to 8192 UTF-8 bytes; long source excerpts
are truncated by Ibudo at 65536 UTF-8 bytes with a truncation indicator.

Remote comments use the authenticated helper registration and are acknowledged
only after the originating Ibudo composer accepts them. A missing, expired, or
replaced remote owner rejects the request; remote comments never fall back to a
local endpoint.

The file, selection, and owning transport are captured before the prompt opens.
Popup, cursor, buffer, or tab changes during an asynchronous prompt do not invalidate
or retarget the comment. Edits after capture do not change its saved source snapshot.
The original destination must still exist and its Neovim owner/session must still match.
Failed requests preserve their text and snapshot for `:IbudoCommentRetry`.
There is no automatic replay after a transport error. An explicit retry keeps the
same comment ID, so an accepted request with a lost response does not duplicate it.
If the captured owner is stale, start a new comment after registration recovers.

`comment_operator()` sets Neovim's `operatorfunc` and returns `g@` for an expr
mapping. `comment_line()` returns `g@_` for the counted current-line operation.
Choose any keys you prefer, or use the commands without mappings. Setup and
unload never create, replace, or delete your mappings.

Ibudo records bounded outcome diagnostics for submissions it receives. Local
requests use `local_control.request`; remote requests use
`terminal.ssh.remote_tool_operation` with operation `nvim_comment`. Acceptance
includes an identical retry and does not mean another comment was added.
Rejected submissions appear in Activity. Remote acknowledgement failures appear
as uncertain delivery with `:IbudoCommentRetry` recovery. Successful additions
stay silent in Activity. Diagnostics omit paths, selected code, and comment text.
Local response write failures have a correlated transport trace, without a second
comment Activity event. An undecodable local envelope has a generic request trace.
Errors before the app receives a request, such as an unreachable app, remain in
Neovim and cannot appear in app Activity. There is no telemetry replay connection.
