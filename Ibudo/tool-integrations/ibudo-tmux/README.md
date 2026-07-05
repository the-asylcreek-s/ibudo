# ibudo-tmux

Load directly from tmux:

```tmux
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

The root `ibudo.tmux` file also works with TPM's plugin convention.

The plugin never mutates user tmux, TPM, shell, package-manager, or dotfile
configuration.

Bootstrap a tmux client from an Ibudo-launched shell:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

Bootstrap reads the bounded `IBUDO_*` terminal identity variables from the
calling shell and stores a per-client tmux option mapping. Hooks and heartbeat
sync no-op until that mapping exists.

Unsupported tmux surfaces and disabled plugin configuration exit successfully
without installing hooks, starting heartbeat, or syncing identity.

Missing local-control endpoints or missing Ibudo identity exit successfully and
no-op without disrupting tmux.

Optional tmux environment import can make the bootstrap command easier after
attach, but it is not an identity path by itself:

```tmux
set -g update-environment "IBUDO_SOCKET_PATH IBUDO_APP_BOOT_ID IBUDO_WORKSPACE_ID IBUDO_WORKSPACE_TAB_ID IBUDO_PANE_ID"
```

Options:

| Option | Default |
| --- | --- |
| `@ibudo-tmux-enabled` | `on` |
| `@ibudo-tmux-heartbeat-seconds` | `10` |
| `@ibudo-tmux-hook-index-base` | `7700` |
| `@ibudo-tmux-helper` | plugin-local helper path |
