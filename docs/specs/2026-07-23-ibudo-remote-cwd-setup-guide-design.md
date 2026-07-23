# Ibudo Remote Cwd Setup Guide Design

Date: 2026-07-23

## Purpose

Add a profile-specific manual setup guide for trusted remote cwd reporting. The guide
explains the required SSH server and shell startup changes without connecting to the
remote host, inspecting configuration, running commands, or changing files.

## Scope

- Add `View Remote Cwd Setup Guide…` to each valid SSH profile row's options menu.
- Present the guide as a sheet using the Guided Checklist layout.
- Identify the selected profile by display name and destination.
- Tailor instructions with `Linux` / `macOS` and `Bash` / `Zsh` selectors.
- Explain where each change belongs, what to add, and why it is required.
- Provide copy buttons for exact paths, configuration lines, and commands.
- Explain validation, SSH service reload, reconnection, and rollback.
- Use a distinct tinted background for checklist step containers.

The first version covers remote cwd only. Tmux, Nvim, remote Files, Git, and other
remote integrations remain outside this guide until their owning tasks exist.

## Ownership Boundary

The guide is read-only:

- It performs no SSH connection or remote capability request.
- It does not inspect local or remote configuration.
- It does not edit shell startup files or SSH server configuration.
- It does not execute copied commands.
- It does not request credentials or administrator authorization.
- It does not infer whether setup is complete.
- Closing the sheet does not record success.

Copy buttons write only the displayed public setup text to the local pasteboard. No
profile credential, live remote-cwd authority, helper path, or capability identity is
displayed or copied.

## Entry And Presentation

The valid SSH profile row options menu places `View Remote Cwd Setup Guide…` after
`Duplicate` and before credential and profile deletion actions.

The action presents one immutable snapshot containing:

- profile ID and revision;
- display name;
- username when present;
- address; and
- effective port.

The guide remains readable if the underlying profile changes or is deleted while the
sheet is open. Closing and reopening resolves the current profile again. Only one SSH
profile presentation sheet is active at a time.

## Guided Checklist

The sheet header contains:

- `Remote cwd setup`;
- the profile display name;
- `username@address:port`, omitting the username when absent;
- a platform selector with `Linux` and `macOS`; and
- a shell selector with `Bash` and `Zsh`.

Linux and Bash are the initial selections each time the sheet opens. Selector state is
ephemeral and does not update the SSH profile or persisted settings.

### 1. Update The SSH Server

Show:

- the primary SSH server configuration path, `/etc/ssh/sshd_config`;
- the Linux alternative of an already-included file under
  `/etc/ssh/sshd_config.d/`;
- the exact setting:

```text
AcceptEnv IBUDO_REMOTE_CWD_CHANNEL
```

Explain that OpenSSH rejects custom environment variables unless the server
allowlists them, and that Ibudo sends a fresh live-only reporter channel for each SSH
process generation.

Tell the user to preserve any existing `AcceptEnv` names and add the Ibudo name rather
than replacing the directive blindly.

### 2. Activate The Shell Hook

For Bash, tell the user to add the guarded source line to the personal startup file
read by their interactive SSH login shell. Explain the Bash lookup order:
`~/.bash_profile`, `~/.bash_login`, then `~/.profile`; use the first existing file.

```sh
[ -r "$HOME/.ibudo/shell-integration/ibudo.bash" ] && . "$HOME/.ibudo/shell-integration/ibudo.bash"
```

For Zsh, use `~/.zshrc`:

```sh
[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] && . "$HOME/.ibudo/shell-integration/ibudo.zsh"
```

Explain that SSH.12 already installs the referenced scripts as part of the verified
`ibudo-remote` bundle. The guarded source line leaves shell startup usable when the
bundle is unavailable.

Tell the user to place the source line after existing prompt integration so the Ibudo
hook composes with the final prompt configuration.

### 3. Validate, Reload, And Reconnect

For Linux:

- validate the server configuration with `sudo sshd -t`;
- reload the distribution's SSH service with the applicable command,
  `sudo systemctl reload ssh` or `sudo systemctl reload sshd`;
- explain that non-systemd hosts require their operating system's service manager;
- keep the current SSH connection open until a new connection succeeds; and
- open a new Ibudo SSH pane because existing panes retain their launch environment.

For macOS:

- validate with `sudo /usr/sbin/sshd -t`;
- apply the change using the host's Remote Login administration workflow; and
- open a new Ibudo SSH pane because existing panes retain their launch environment.

The guide must not present a single Linux service command as universal. It explains
that service names differ and shows `ssh` and `sshd` as the common names.

The final card explains the expected result: after reconnecting, changing directory
at a Bash or Zsh prompt updates the focused SSH pane's trusted remote cwd context. It
does not provide a `Check Again` button or claim that silence identifies a missing
step.

## Rollback

Explain that rollback consists of:

- removing `IBUDO_REMOTE_CWD_CHANNEL` from the applicable `AcceptEnv` directive;
- removing the guarded Ibudo source line from the selected shell startup file;
- validating and applying the SSH server configuration; and
- reconnecting.

Rollback instructions warn against removing unrelated names from a shared
`AcceptEnv` directive.

The rollback chevron and label form one full-width clickable disclosure row.

## Components

- Extend the SSH profile action presentation request with a remote-cwd setup case that
  owns the immutable public profile snapshot.
- Add one profile-row action request and route it through the existing SSH profile
  action registry and presentation state.
- Add a focused setup-guide model that owns platform and shell selections and derives
  all displayed paths, explanations, and copy payloads.
- Add a SwiftUI sheet and checklist view under `IbudoAppShell/SSH`.
- Reuse the existing app chrome typography, fills, separators, button treatments, and
  sheet presentation patterns.

No setup logic belongs in `ibudo-remote`, SSH capability transport, terminal runtime,
or profile persistence.

## Accessibility And Privacy

- The profile-row menu item and every copy button have descriptive accessibility
  labels.
- Platform and shell selectors expose selected state.
- Code snippets remain selectable and readable without relying on color.
- Copy confirmation is local and contains no remote path or secret material.
- The sheet works with keyboard navigation and supported text scaling.
- The footer contains only the `Done` action and no configuration-status callout.
- Instructions never include stored passwords, identity-file contents, environment
  values from the profile, or live capability data.

## Verification

- Pure tests cover endpoint formatting, default selector state, Bash/Zsh paths and
  source lines, Linux/macOS validation guidance, rollback text, and exact copy
  payloads.
- Action tests prove only a current valid profile can open the guide and that the
  presentation snapshot contains no credential or live capability state.
- App-shell tests prove the row menu entry, one-sheet ownership, selector switching,
  copy actions, dismissal, accessibility labels, and profile mutation/deletion while
  open.
- Source checks prove the feature adds no remote execution, configuration mutation,
  credential request, capability probe, or setup-success persistence.
- User acceptance confirms the Guided Checklist is readable, copyable, and clearly
  manual.

## Completion Contract

The feature is complete when a user can open `View Remote Cwd Setup Guide…` from a
valid SSH profile row and follow accurate Linux/macOS and Bash/Zsh instructions
without Ibudo connecting to or modifying the remote host.
