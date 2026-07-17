# ibudo-tmux

Manual tmux helper for Ibudo terminal context.

Enable and load the plugin from tmux:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

The root `ibudo.tmux` file also works with TPM's plugin convention.

The plugin never mutates user tmux, TPM, shell, package-manager, or dotfile
configuration.

When Ibudo identity is available, the plugin registers the tmux client and keeps
its identity synchronized automatically.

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

Inside Ibudo, Ibudo keymaps are the expected default route for navigating across
Neovim splits, tmux panes, and Ibudo panes. When Ibudo binds a chord in terminal
context, that chord is handled by Ibudo and is not delivered to tmux or Neovim.

Users who want raw terminal, tmux, or Neovim handling for a chord can unbind or
remap the corresponding Ibudo `pane.focus_*` action.

This helper does not install default keybindings. Copy-mode bindings and
default helper keybinding snippets are out of scope for v1.

Options:

| Option | Default |
| --- | --- |
| `@ibudo-tmux-enabled` | `on` |
| `@ibudo-tmux-heartbeat-seconds` | `10` |
| `@ibudo-tmux-hook-index-base` | `7700` |
| `@ibudo-tmux-helper` | plugin-local helper path |
