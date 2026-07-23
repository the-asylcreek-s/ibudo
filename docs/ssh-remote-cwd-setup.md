# SSH remote cwd setup

Trusted remote cwd reporting requires both SSH environment forwarding and the shell
integration installed by Ibudo.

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
