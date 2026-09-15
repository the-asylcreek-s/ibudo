# SSH remote cwd setup

Saved SSH profiles bootstrap remote cwd reporting automatically. They do not require
AcceptEnv changes or shell startup-file edits. OpenSSH handles host trust, password,
and key-passphrase prompts in the terminal. Remote services reuse that pane's
authenticated connection and start after authentication completes.

Manual SSH connections require both SSH environment forwarding and the shell
integration installed by Ibudo. The following setup applies to manual connections.

Add this setting to the applicable SSH server configuration:

```text
AcceptEnv IBUDO_REMOTE_CWD_CHANNEL
```

Source the matching integration from the remote account's Bash or Zsh startup file:

```sh
[ -r "$HOME/.ibudo/shell-integration/ibudo.bash" ] && . "$HOME/.ibudo/shell-integration/ibudo.bash"
[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] && . "$HOME/.ibudo/shell-integration/ibudo.zsh"
```

Users own these configuration edits and any required server reload. Ibudo never edits
shell startup files or SSH server configuration, reloads the SSH server, or elevates
privileges. If any setup step is missing, the SSH session remains usable and Ibudo
leaves trusted remote cwd context unavailable without classifying the missing step.
