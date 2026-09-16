# Authenticate saved SSH sessions once

## Evidence and scope

The isolated OpenSSH reproduction in `.build/ssh-first-auth/unknown_trust.py` confirms that the helper's BatchMode probe fails while the interactive connection still awaits host trust. Accepting the terminal prompt later succeeds, after helper startup has already ended. Independent helper connections also cannot use password or encrypted-key credentials entered into the terminal. Correcting configuration or clearing data cannot fix this normal first-use sequence.

Saved profiles will use one authenticated SSH connection per terminal process generation. OpenSSH continues to own trust and credential prompts in the PTY. The terminal session and helper processes reuse only that connection. Manual SSH keeps its existing contract. Existing Bash-login changes remain uncommitted and must be preserved.

## Connection ownership

- Create a fresh local directory owned by the user, mode 0700, for each process generation. Reject pre-existing paths and symlinks. Keep its socket path short enough for macOS and OpenSSH's temporary suffix. Do not persist or trace paths, credentials, or connection identifiers.
- A local wrapper owns a non-detached OpenSSH master and an interactive slave. The master authenticates through the existing PTY, with no credential capture, askpass broker, or copied passwords.
- Wait for bounded, cancellable `ssh -O check` readiness before starting the slave and helper bootstrap. Do not infer authentication from terminal text or socket existence. Time spent awaiting user authentication must not consume helper setup deadlines.
- Slave/helper invocations use the exact private socket and prevent a new network connection if the master disappears. Keep forwarding, local-command, batch, and non-PTY restrictions for helper roles. The master alone performs profile-authorized connection behavior.
- Normal logout preserves the interactive shell's exit status. Cancellation, launch failure, pane destruction, replacement, and app teardown release the owned children and private directory. Reconnect creates a fresh generation. No host-wide or cross-app connection reuse.
- Keep progress at connecting while OpenSSH awaits user input, with terminal-prompt guidance. Show environment and installation stages only after authentication. Ready still requires authenticated cwd.

The owned-master approach was tested in `.build/ssh-first-auth/mux_wrapper.py`, `mux_interrupt.py`, and `mux_cancel.py`. Normal logout exits and closes helper channels; Ctrl-C reaches the remote command without killing the master; cancellation during trust stops startup. A master attached directly to the visible remote session failed the logout test because live helpers kept it alive.

This deliberately replaces SSH.12's no-multiplexing rule only for app-owned saved-profile connections. Manual configuration snapshots and their process safety options remain unchanged.

## Ownership and verification

The implementation worker owns connection ownership, argv integration, registry/coordinator lifecycle, progress integration where necessary, and focused regressions. Root owns this record and independent SSH fixtures/live checks. Specification review precedes independent quality review.

Verify delayed trust acceptance, rejected trust, encrypted-key/passphrase and password-only login, cancellation before and after authentication, remote Ctrl-C, ordinary logout with active helpers, master death without fallback, two independent generations, cleanup, and unchanged manual argv. Run relevant SwiftPM and component coverage, Debug build, repository file-length lint, and live saved-profile checks. Do not modify real user SSH configuration or credentials. No commits or pushes are authorized for this next change.

Run the opt-in authentication fixture with `uv run --with paramiko==5.0.0 python scripts/ssh-first-auth/run.py`. It uses the production-generated launcher, the system OpenSSH client, and a loopback test server with disposable credentials. It leaves user SSH files untouched and removes its temporary files and server on completion. The six cases cover password-only authentication delayed beyond the former probe deadline, encrypted-key passphrases, rejected trust, cancellation at either prompt, and PTY hangup. They also assert a single TCP connection, helper reuse, original exit status, teardown, no credential echo, and no direct network fallback.

## Results

- Implemented `SSHOwnedConnection` and typed generation binding. Saved-profile launch requests own a local wrapper with separate master and interactive slave processes. Helper resolution waits for authenticated local control readiness; helper argv uses that private connection with direct network fallback blocked. Manual launches retain their prior behavior.
- The authentication-gate regression failed before the gate and passed afterward. The relevant SwiftPM run passed 161 tests across 11 suites. A reviewer reproduced a stalled mux check blocking cancellation; the corrected wrapper bounds each check, owns its child PID, and passes seven focused tests including the silent-socket case.
- All six real authentication cases passed against the final code in 17.6 seconds. The password case waits 16 seconds at the prompt, then serves the terminal and multiple helpers over one TCP connection with one password authentication. Logout preserves status 7 and terminates active helper channels. Encrypted-key passphrase, trust rejection, both prompt cancellations, and PTY hangup also pass.
- All six SSH remote-cwd component tests pass. The obsolete source-filename ban was removed; the existing real Bash 5, Bash 3.2, and Zsh session test now checks both startup-file contents and absent files before/after execution. Those three cases pass. Generation/reconnect, manual behavior, privacy, and bounded process checks passed.
- Debug build, project generation, repository file-length lint with zero errors, diff checking, specification review, and independent quality review passed.
- In IbudoDebug, a mega-dev saved-profile pane reached Ready with genuine Bash login status and authenticated `/etc` cwd. It used one TCP connection for terminal and helpers. A second simultaneous pane had its own connection and authenticated `/usr` cwd. Closing the second removed only its connection while the first stayed Ready.
- App quit removed the remaining owned connection and socket. Relaunch restored the saved pane with a fresh private directory, reached Ready, and exposed authenticated cwd. Final logout removed the test connection; no owned SSH directories or test connections remained. The updated Debug app is left running with the original preview selected and unfiltered SSH profiles.

Evidence is under `.build/ssh-first-auth/` and `.build/ssh-first-auth-*.log`. No commits were created for the Bash-login or first-authentication changes.
