# ibudo-tmux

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

Unsupported tmux surfaces and disabled plugin configuration exit successfully
without installing hooks, starting heartbeat, or syncing identity.

Missing local-control endpoints or missing Ibudo identity exit successfully and
no-op without disrupting tmux.

For diagnostics or explicit recovery, manually bootstrap a tmux client from an
Ibudo-launched shell:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

Manual bootstrap reads the bounded `IBUDO_*` terminal identity variables from
the calling shell and stores a per-client tmux option mapping.

Options:

| Option | Default |
| --- | --- |
| `@ibudo-tmux-enabled` | `on` |
| `@ibudo-tmux-heartbeat-seconds` | `10` |
| `@ibudo-tmux-hook-index-base` | `7700` |
| `@ibudo-tmux-helper` | plugin-local helper path |
