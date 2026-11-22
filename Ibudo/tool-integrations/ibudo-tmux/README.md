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

Managed SSH clients use the bundled remote helper to publish active-pane context.
Remote monitor startup uses standard shell utilities and does not require Ruby.
It checks the private integration directory and helper ownership/permissions before
executing the helper, including when the helper is a versioned-file symlink.

For immediate directory updates, the shell inside tmux must emit OSC 7 at its
prompt, and tmux must forward it to Ibudo. With tmux 3.7c, add these settings to
your tmux configuration to enable forwarding for all future client attachments:

```tmux
set -g set-titles on
set -as terminal-features ",*:osc7"
```

The wildcard advertises OSC 7 support for every terminal client. With this
configuration loaded, ordinary `tmux attach-session -t SESSION` and
`tmux new-session -s SESSION` commands need no additional flag.

To advertise OSC 7 only for an Ibudo client instead, keep `set-titles on`, omit
the wildcard setting, and attach from an Ibudo shell with:

```sh
tmux -T osc7 attach-session -t SESSION
```

Use `tmux -T osc7 new-session -s SESSION` when creating a session with this
alternative. The `-T` flag applies to that client only and is needed on each
attachment. The plugin does not change either setting automatically.

For an already attached client, detach with your tmux prefix followed by `d`,
then attach again from the outer Ibudo shell after loading the configuration,
or use the `-T osc7` alternative. Detaching preserves the session, panes, and
running processes. Existing clients must reattach once to acquire the capability;
reloading the plugin or setting `TERM_FEATURES` does not enable it on tmux 3.7c.

Check `tmux list-clients -F '#{client_name}: #{client_termfeatures}'` for `osc7`
on the Ibudo client, and `tmux show-options -v set-titles` for `on`.
Without forwarding or shell OSC 7 output, the heartbeat remains the fallback.

Ibudo also observes ordinary OSC 133 command-completion markers and OSC 9/777
notifications through a shared control client for each registered session. This
covers existing shells and background windows when their programs emit those
sequences. Completion timing requires a start marker observed after attachment.
Command completion retains Ibudo's diagnostic behavior; notifications
enter Activity and remain unread when their originating tmux pane is not focused.
The observer leaves pane pipes, dimensions, and the session environment unchanged
and detaches when the last registered Ibudo client leaves. Control clients are
excluded from plugin ownership discovery.

Sequences already wrapped in tmux DCS passthrough retain native tmux behavior,
including its visibility restrictions. They are excluded from observation to
avoid delivering the same notification twice. Past events cannot be recovered.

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
