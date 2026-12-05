# Local Tool Integrations

Ibudo installs its bundled Neovim and tmux integrations into stable local paths
when the application launches.

## Release

`Ibudo.app` refreshes:

```text
~/.ibudo/integrations/ibudo.nvim
~/.ibudo/integrations/ibudo-tmux
```

Example Neovim configuration:

```lua
{
  dir = vim.fn.expand("~/.ibudo/integrations/ibudo.nvim"),
  name = "ibudo.nvim",
  lazy = false,
}
```

Example tmux configuration:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b "$HOME/.ibudo/integrations/ibudo-tmux/ibudo.tmux"
```

## Debug

`IbudoDebug.app` refreshes only:

```text
~/.ibudo/integrations/dev/ibudo.nvim
~/.ibudo/integrations/dev/ibudo-tmux
```

Use these paths only while developing an integration:

```lua
dir = vim.fn.expand("~/.ibudo/integrations/dev/ibudo.nvim")
```

```tmux
run-shell -b "$HOME/.ibudo/integrations/dev/ibudo-tmux/ibudo.tmux"
```

## Local control discovery

Helpers use `IBUDO_SOCKET_PATH` when it is set. Otherwise they read
`/tmp/ibudo-<uid>/<namespace>/endpoint.json` and connect to the record’s
`socket_path`. The default namespace is `Ibudo`. Set `IBUDO_NAMESPACE` to
select `IbudoDebug` or the storage namespace configured for a custom build.

## Updates

Each application compares its bundled integration trees with its installed
channel. Matching trees are left untouched. Changed trees are staged, verified,
and replaced without creating version directories. Stale files from the previous
installed copy are removed.

Ibudo does not edit user configuration, reload Neovim or tmux, or change tmux
runtime state. A newly built or installed application must launch once before its
channel is available.

## Remote SSH tools

Each managed SSH connection installs or refreshes the bundled canonical plugins on
the remote host before starting remote services:

```text
~/.ibudo/integrations/ibudo.nvim
~/.ibudo/integrations/ibudo-tmux
```

These paths are the same on Linux and macOS and contain no version component.
Both Ibudo and IbudoDebug use these canonical remote paths. The connecting app's
bundled files determine their contents; local release/debug isolation is unchanged.
The helper compares file contents and executable permissions, reuses matching trees,
and replaces changed trees while removing stale files. Concurrent installations
are serialized, and an interrupted replacement is recovered on the next attempt.

Configure Neovim and tmux once using the release-path examples above. Ibudo deploys
the files but does not edit tool configuration or reload running tools. Start a new
tool or explicitly reload its configuration after an update. A reconnect also
retries a failed installation. Plugin installation failures appear in SSH startup
details and do not prevent the terminal or remote file services from working.

Managed SSH sessions activate shell integration through their session launcher.
They do not require manual shell startup sourcing or SSH `AcceptEnv` changes.

Run ordinary `tmux` and `nvim`. The tmux plugin starts remote context publication
from its existing hooks. The Neovim plugin selects the remote bridge automatically;
no alternate tool launch command is required.

Load the Neovim plugin for remote sessions too. A plugin-manager condition that
requires `IBUDO_SOCKET_PATH` prevents loading over SSH, where the remote bridge
provides the transport instead.

`ibudo-remote` owns authenticated transport and remote action execution. Its
executable discovery path does not identify a connection. Context is bound to the
current SSH client, rather than inherited from a shared tmux session's environment.
Inside tmux, Neovim requires one unambiguous remote owner for its pane. Missing,
expired, or ambiguous ownership leaves remote actions unavailable.


## Background actions

A pending operation stays pending until its handler returns. After success,
`operation.status` returns the action's response data in `data.result`.

### Starting an SSH file transfer

Send an `action.run` for `transfer.start` with `collision_policy` set to
`skip` or `keepBoth`. For `replace`, use `transfer.start_replace`.
Supply the workspace, workspace tab, and SSH pane handles in `address` with
the current `app_boot_id` and `context_generation` from `app.identify`.
The payload takes `source_paths` as an array of 1 to 64
unique absolute paths and `destination` as an absolute remote directory path.

```json
{
  "kind": "action.run",
  "action_id": "transfer.start",
  "payload": {
    "source_paths": ["/tmp/notes.txt"],
    "destination": "/tmp/inbox",
    "collision_policy": "skip"
  }
}
```

The response reports `data.status: "pending"` and `data.operation_id`.
Ibudo attaches an approval sheet to the window hosting the addressed SSH pane.
The sheet shows the caller-supplied tool name, source paths, SSH profile and
address, pane title, remote directory, and collision policy. The address
identifies any fields left to the SSH configuration. Deny is the default and
Escape denies.

Poll with `{"kind":"operation.status","operation_id":"<uuid>"}` as the intent.
The operation stays pending while the sheet is open. Once approved and started,
`data.status` becomes `succeeded` and `data.result.transfer_id` identifies the
copy. Use `transfer.status` to track the copy and `transfer.cancel` to stop it.

A rejected operation reports `data.status: "failed"` and `data.error.code`.
`approval_denied` means the user denied the request. If the window cannot show
the sheet, the operation returns `control_unavailable` with diagnostic
`approval_unavailable`.
`approval_expired` means the two-minute approval window elapsed.
`approval_mismatch` means a source identity, SSH session, or pane window
could no longer be validated at startup. Ibudo captures file identities before
showing the sheet, validates them again before returning a transfer ID, and
keeps validating each file during copying.
An operation ID only supports polling. Supplying a well-formed socket
`confirmation_token` to either transfer start action returns `approval_mismatch`.

## Local control reads

Send these intents in a version 1 local-control envelope with an explicit
`address.workspace_tab` handle or selector:

- `{"kind":"git.status"}` reads the local repository for the addressed tab.
  It returns the repository identity, branch and tracking information, and
  staged, unstaged, untracked, and conflicted paths. A successful status read
  includes `truncated: true` if Git output or the socket response exceeds its
  size limit. In that case the path lists may omit changes. Detached HEAD has a
  null upstream and zero ahead and behind counts. SSH contexts return
  `available: false` with reason `remote_git_unavailable`. When you run plain
  `ssh` inside a local terminal pane, the app may still report the local checkout
  because it cannot reliably detect that SSH session.
- `{"kind":"search.query","payload":{"query":"new tab","limit":10}}` returns
  ranked results. The query accepts up to 512 UTF-8 bytes. The limit accepts
  integers from 1 to 50 and defaults to 20. A result's `request` field can be
  replayed by moving its `address` to the envelope and using the remaining
  fields as the `intent`. The address pins the target and freshness from search
  time. A focus change that advances the context generation makes a
  generation-checked request stale. Visible results without a socket request
  carry `replayable: false`, including actions that require confirmation.
  The optional `scope` accepts only `"files"`. It returns only file rows for
  the addressed pane's folder, as the palette's Files scope does: a local
  terminal's working directory, otherwise the Files panel's indexed folder when
  the addressed pane is the selected one.
  Without `scope`, no file rows are returned and no folder is indexed. Forwarded
  workspaces refuse `search.query`.

Example `request` from a Split Right search result:

```json
{
  "kind": "action.run",
  "action_id": "pane.split_right",
  "payload": {},
  "address": {
    "window": "window:main",
    "workspace": "workspace:example",
    "workspace_tab": "tab:example",
    "pane": "pane:example",
    "app_boot_id": "example-boot",
    "context_generation": 42
  }
}
```
