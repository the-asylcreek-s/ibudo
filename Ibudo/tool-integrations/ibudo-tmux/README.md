# ibudo-tmux

Manual tmux helper for Ibudo terminal context.

Enable and load the plugin from tmux:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

The root `ibudo.tmux` file also works with TPM's plugin convention.

Loading before the first session exists reports `awaiting-session` and installs
one temporary `session-created` hook. The first session triggers full capability
validation and removes that hook. Disabling or unloading also removes it. This
allows synchronous configuration jobs, including TPM, to finish without retries.

The plugin never mutates user tmux, TPM, shell, package-manager, or dotfile
configuration.

When Ibudo identity is available, the plugin registers the tmux client and keeps
its identity synchronized automatically.

Each accepted heartbeat refreshes active-pane context so shell CWD changes reach
panels without another user action; the default heartbeat interval remains 10 seconds.

Registered tmux lifecycle behavior is local to tmux: bootstrap stores bounded
per-client identity, hooks synchronize client/pane changes, heartbeat keeps the
client alive, and unregister removes helper-owned state. It does not require
Neovim or any pane-navigation plugin.

After Ibudo restarts, an already loaded helper automatically discovers the new
local-control route and rebinds attached clients. Ordinary app restart does not
require sourcing tmux configuration or reloading this plugin. Recovery is
bounded and may be briefly unavailable while the new route converges.

Sourcing tmux configuration remains appropriate after changing this plugin or
its configuration. Manual bootstrap is a diagnostic fallback, not a normal app
startup or restart step.

Unsupported tmux surfaces and disabled plugin configuration exit successfully
without installing hooks, starting heartbeat, or syncing identity.

Missing local-control endpoints or missing Ibudo identity exit successfully and
no-op without disrupting tmux.

Automatic rebinding does not promise recovery after the tmux server itself
terminates. A tmux pane may have only one owning Ibudo Neovim instance.

For diagnostics or explicit recovery, manually bootstrap a tmux client from an
Ibudo-launched shell:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

Manual bootstrap reads the bounded `IBUDO_*` terminal identity variables from
the calling shell and stores a per-client tmux option mapping.

## Navigation Ownership

Tmux and user configuration own movement between tmux panes. Neovim and user
configuration own movement between Neovim splits. The same remains true for nested
and SSH-hosted tools: Ibudo supplies no movement protocol or capability.

Tool-navigation keys must be unbound in applicable Ibudo terminal shortcut scopes so
the terminal delivers them unchanged. Separate user-selected shortcuts may invoke
Ibudo's `pane.focus_left`, `pane.focus_right`, `pane.focus_up`, and
`pane.focus_down` actions; those actions move only between Ibudo panes.

Entering an Ibudo terminal pane preserves its active tmux pane and Neovim split. This
helper does not install directional keybindings, select panes for directional
movement, detect edges, delegate outward, or advertise movement capabilities.

Options:

| Option | Default |
| --- | --- |
| `@ibudo-tmux-enabled` | `on` |
| `@ibudo-tmux-heartbeat-seconds` | `10` |
| `@ibudo-tmux-hook-index-base` | `7700` |
| `@ibudo-tmux-helper` | plugin-local helper path |
