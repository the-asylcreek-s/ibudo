# SSH remote cwd setup

Saved SSH profiles bootstrap remote cwd reporting automatically. They do not require
AcceptEnv changes or shell startup-file edits. OpenSSH handles host trust, password,
and key-passphrase prompts in the terminal. Remote services reuse that pane's
authenticated connection and start after authentication completes.

Connect from a saved profile and follow the status row beneath the terminal. Ready
means Ibudo has received authenticated remote cwd information. If remote services
are unavailable, expand the details and check the terminal for prompts or errors.
Reconnect opens a fresh connection that starts in the folder the pane was last
in.

The same connection installs or refreshes the bundled Neovim and tmux plugins at
stable paths under `~/.ibudo/integrations/`. SSH startup details report plugin
installation separately from shell directory tracking. Configure each tool once
using the [tool integration paths](local-tool-integrations.md#remote-ssh-tools);
plugin updates do not require changing those paths. Ibudo does not reload running
tools automatically.

Ibudo never edits shell startup files or SSH server configuration, reloads the SSH
server, or elevates privileges. When bootstrap cannot complete, the terminal can
remain usable while trusted remote cwd is unavailable.

Manual Connect has been retired. A plain `ssh` command typed in a local terminal
does not automatically become an Ibudo-managed SSH pane.

## SSH config aliases in saved profiles (2026-09-29)

For an SSH config alias, create a saved profile with a display name and the
concrete alias in Address. Leave Username, Port, and other settings blank to inherit
OpenSSH configuration. Blank port remains unset; Ibudo does not fill in `22`.
Explicit profile fields override configuration values. Existing profiles with an
explicit port of `22` keep it until that field is cleared. Ordinary and Coder
aliases use the same connection path.

The initial master and interactive terminal session read normal OpenSSH
configuration, including matching wildcard and `Match` rules and `SetEnv`. A later
connection sees configuration changes wherever the saved profile leaves a field
unset. The session reuses its private authenticated socket, omits identity-file
arguments, disables proxy and local-command execution, and clears forwardings.
Helpers, master checks, and shutdown use `-F /dev/null` with that owner-only socket.
They fail closed if the master disappears. Ibudo retains its keepalive values of
15 seconds and 5 missed replies, plus its `LC_CTYPE` policy. The SSH launch factory
uses `xterm-256color` when local `TERM` is missing or empty and preserves a
nonempty value; OpenSSH `SetEnv` still applies.

The editor also supports `ProxyCommand`, `ConnectTimeout`,
`StrictHostKeyChecking`, one `UserKnownHostsFile`, and `LogLevel`. A single
known-hosts path may contain spaces. **Import from SSH Config** remains a separate,
previewed, nonexecuting flow for supported literal blocks. It never changes source
files. There is no configuration-loading button or Coder-specific handler, and
Ibudo does not change workspace autostart. See the [completion evidence](specs/2026-09-29-openssh-profile-compatibility-completion.md).
