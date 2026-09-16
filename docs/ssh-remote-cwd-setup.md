# SSH remote cwd setup

Saved SSH profiles bootstrap remote cwd reporting automatically. They do not require
AcceptEnv changes or shell startup-file edits. OpenSSH handles host trust, password,
and key-passphrase prompts in the terminal. Remote services reuse that pane's
authenticated connection and start after authentication completes.

Connect from a saved profile and follow the status row beneath the terminal. Ready
means Ibudo has received authenticated remote cwd information. If remote services
are unavailable, expand the details and check the terminal for prompts or errors.
Reconnect opens a fresh connection.

Ibudo never edits shell startup files or SSH server configuration, reloads the SSH
server, or elevates privileges. When bootstrap cannot complete, the terminal can
remain usable while trusted remote cwd is unavailable.

Manual Connect has been retired. A plain `ssh` command typed in a local terminal
does not automatically become an Ibudo-managed SSH pane.
