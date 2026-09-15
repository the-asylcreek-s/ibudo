# SSH session bootstrap spike

## Finding

Saved-profile SSH sessions can obtain authenticated cwd without `AcceptEnv` or a manually sourced Ibudo hook. The spike changes activation and initial session-context delivery; the existing reporter protocol and runtime generation checks remain in use.

This is a feasibility result, not a claim of complete login-shell compatibility.

## Implementation

- Saved profiles launch `SSHSessionLauncher`, carrying only the nonauthorizing locator. The cwd channel is absent from the SSH child environment, SendEnv, and profile SetEnv.
- The launcher establishes a 30-second deadline on the remote host and waits for an owner-checked, compatible `ibudo.session` file. Installation and channel acquisition share the remaining budget. Unavailable setup falls back to a usable shell.
- Existing verified helper installation also installs `ibudo.session` transactionally.
- Managed Bash/Zsh startup claims the current channel from its exact owner-only helper socket, using the same deadline. Missing acquisition leaves a usable shell without trusted cwd.
- The channel stays private while the existing hook activates, including when user configuration enables tracing or allexport. Existing tool-route activation remains in place.
- Temporary startup files contain code and the reporter path, not the channel secret. They are owner-only and cleaned after normal exit and handled signals.
- Manual SSH connections retain the old behavior because their custom effective RemoteCommand is not resolved at this synchronous launch point.

The initial claim deliberately relies on remote-account ownership instead of prior knowledge of the channel secret. A process with the same remote user authority can acquire a known locator's channel. Authenticated reporting remains unchanged. The locator may appear in the managed launch arguments; the secret may not.

## Evidence

The final bundled helper passed the isolated OpenSSH probe in `.build/ssh-bootstrap-spike/openssh_probe.py`:

- `sshd -T` confirmed no accepted environment names.
- No user Bash/Zsh startup files existed in either fixture home.
- Two same-account sessions per shell received separate channels and reported their own cwd changes through real helper primary connections.
- The probe verified the primary handshake HMAC before configuring each channel.
- Channel values were absent from terminal output and the shell's ordinary exported environment.
- A missing helper publication still produced a usable Bash shell after the bounded wait.
- Temporary startup files, helper sessions, daemon, keys, and fixture homes were cleaned up.

Other checks:

- Relevant Go packages `internal/remotecwd`, `internal/server`, and `cmd/ibudo-remote` passed again after the readiness correction. New regression checks cover delayed publication, shared expiry, and a claim attempt constrained by the remaining deadline.
- Quality review found ignored startup-file write failures. The corrected path falls back to the ordinary login shell. All ten real Bash/Zsh failure cases failed before the fix and passed afterward, checking user configuration, umask, exit status, and cleanup.
- Initial focused Swift run passed 31 tests across profile identity, process binding, launcher, and installer suites. After the readiness correction, 15 launcher/process-binding tests passed, including late installation, stale-script replacement, and bounded fallback.
- Full installer suite passed 15 tests when run alone. An earlier concurrent run exceeded an existing two-second test barrier; the unchanged test passed in isolation.
- `swiftlint lint --no-cache --only-rule file_length` exited successfully with zero errors.
- `just build-debug-app` succeeded.
- Built app helper resources matched the generated shipping helper bundle.

The initial live IbudoDebug test exposed a readiness race. Cold helper installation completed after approximately 19 seconds and its session became ready after 23 seconds; the original ten-second launcher wait had already fallen back. A warm connection became ready after approximately 13 seconds, also exceeding the original eight-second claim wait. Both shells remained usable, but `context.current` correctly showed trusted remote cwd unavailable. The correction gives installation and acquisition one shared 30-second deadline and excludes older installed launchers. Specification and quality review both passed after the correction.

Live acceptance on `adapt-dev` in the rebuilt `com.ibudo.app.debug` passed:

- The first corrected session acquired trusted cwd automatically after upgrading the existing remote script.
- Two same-account panes independently followed `/etc` and `/usr`. Both terminal titles and Files sidebar roots matched; switching back retained the first pane's directory.
- The local context endpoint reported `cwd_source: ssh_remote`, `has_remote_cwd: true`, and the SSH provider available for both panes.
- Ctrl-C interrupted `sleep 30`, the shell remained usable, and a following `cd /tmp` produced another trusted cwd update.
- Closing and reconnecting created fresh trusted context; `cd /var` updated it successfully.
- Remote `.bashrc` and `.profile` hashes remained unchanged. Session startup directories were mode 0700; none remained after normal exits. All test panes were closed and the original app pane selection restored.

## Known limitations

- Managed startup waits for helper readiness before the first prompt. The live host required approximately 23 seconds cold and 13 seconds warm in the initial trace; a failed setup can consume the full 30-second budget. Reducing this delay or providing startup feedback remains product work.

- The initial Bash `--rcfile` path sources normal login configuration but remains non-login. The [Bash login follow-up](../plans/2026-09-15-ssh-bash-login.md) adds genuine login behavior for Bash 5.x; older and unrecognized versions retain this limitation.
- OpenSSH first invokes the account shell with `-c`. That outer shell can run noninteractive startup before the managed interactive shell starts. The managed wrapper avoids duplicate sourcing within its own startup stages; it cannot promise a single global startup execution.
- SIGKILL can leave owner-only temporary startup files. Normal exit and handled signals clean them.
- Manual connections still need the old setup. Extending managed startup there needs effective-configuration handling that preserves custom RemoteCommand behavior.
- Both authorized dev hosts already have the old AcceptEnv and source-line setup. Their configuration must remain untouched; the isolated fixture is the explicit no-setup proof.

## Decision

The bootstrap is technically viable and removes server-administrator setup for saved profiles. Production adoption needs work on first-prompt latency and a deliberate decision on shell startup compatibility and the initial owner-only claim boundary. No generic relay or replacement cwd protocol is needed.

The spike was implemented on `spike/ssh-session-bootstrap` in the normal repository checkout. There is no debug switch or additional worktree.
