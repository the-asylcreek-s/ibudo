# Preserve failed saved SSH sessions for recovery

## Runtime evidence

Two disposable mega-dev panes in IbudoDebug used independent owned connections. A 12-second pause of one pane's same-user server-side SSH process recovered automatically and delivered a queued directory change. The other pane remained usable throughout.

A 105-second pause reproduced a recovery problem. The pause began at 16:22:10 UTC. Remote capability degraded and directory context cleared at 16:23:14. SSH exited with status 255 at 16:23:28, after which `TerminalExitRouter` closed the pane and destroyed its renderer. The user lost the terminal output and its Reconnect action. The other pane remained Ready. The paused process was automatically resumed and exited; the failed connection's local socket directory was removed.

This simulates an unresponsive SSH peer, not packet loss or a whole-machine network outage. It leaves SSH configuration and unrelated sessions unchanged. Evidence is under `.build/ssh-network-loss/`.

## Change

Retain a saved-profile SSH pane when its process exits with code 255. Preserve terminal output and the existing footer/Reconnect action while ending process authority, remote cwd/tools, and the private connection. Reconnect continues to open a fresh pane. Explicitly closing the retained pane releases its renderer.

Apply this to both single-pane and multi-pane layouts and handle duplicate exit notifications. Keep ordinary logout, other remote exit codes, local terminals, and manual SSH behavior unchanged. A remote command explicitly returning 255 cannot be distinguished from an SSH error using exit status alone; preserve that output too. Do not parse terminal output, change keepalive settings, or introduce automatic retries.

Configuration correction cannot address this behavior: the exit router currently closes every exited non-last pane regardless of SSH failure status.

## Verification

Add a regression through the actual application exit-routing seam, demonstrate failure before the fix, and verify retained renderer, ended authority, normal logout, explicit close, and pane isolation. Run focused component/runtime tests, the repository file-length check, and a Debug build. Independently review specification compliance and code quality. Repeat the long peer-pause scenario in IbudoDebug, use Reconnect, confirm fresh authenticated cwd and independent control-pane operation, and close disposable test panes.

## Results

- The new application regression failed before the fix because the last saved SSH pane was replaced and its renderer destroyed. After the fix, all 47 close-policy component tests passed, including both last-pane policies, multiple panes, duplicate notifications, explicit close, ordinary saved-session exits, and manual SSH failure.
- The existing Ghostty adapter exit test now verifies that input after exit cannot reach the ended SSH session and that a duplicate exit emits no second report. It passed. Project generation, Debug build, diff checking, and repository file-length lint passed with zero errors. Independent specification and quality reviews passed.
- Repeated the 105-second peer pause in the updated Debug app. The failed pane stayed selected after SSH exited with status 255. Its remote directory context was unavailable, its private connection directory was removed, and its footer showed Connection ended with Reconnect. A screenshot confirmed that both the test output marker and SSH timeout output remained visible.
- Reconnect opened a separate pane with a fresh private connection, reached Ready, and reported authenticated `/tmp` cwd. The original failed pane remained available. The comparison pane stayed Ready with authenticated `/var` cwd throughout. Explicitly closing the failed pane worked; ordinary logout closed the replacement and comparison panes. The paused server process was resumed and exited, and all disposable connections were cleaned up.
- Keepalive timing is unchanged. A silent unresponsive peer still requires SSH or an in-flight remote request to time out. This test does not cover laptop sleep, whole-machine network transitions, or packet loss.

## Exit banner follow-up

The retained terminal initially included Ghostty's generic “Press any key to close the terminal” message, which conflicted with Ibudo's retained-pane policy. An isolated probe linked against the same binary used by IbudoDebug confirmed that returning true from the existing `SHOW_CHILD_EXITED` callback suppresses the default banner while preserving output and marking the process exited. This works with either value of `wait_after_command`; normal close callbacks still occur when waiting is disabled. Evidence is under `.build/ghostty-exit-check/`.

The approved follow-up is a narrow opt-in in the existing Swift wrapper. Ibudo handles the exit presentation for saved-profile SSH status 255 through its existing footer. Other sessions and wrapper clients keep the default behavior. Preserve exit notifications and cleanup without blocking the callback thread or introducing unsafe actor access. No Ghostty engine patch or binary rebuild is needed.

Implemented `TerminalSurfaceOptions.hostPresentedChildExitCodes`, defaulting to an empty set. Saved-profile SSH surfaces opt into 255. The C callback reads a lock-protected presentation policy synchronously and still delivers the existing delegate notification. `NSLock` preserves the wrapper's existing platform support; configuration equivalence includes the policy.

The actual C callback regression failed with the previous unconditional false return and passed with the change. All three wrapper tests and 63 runtime tests passed, including default/manual/local scope, other exit codes, background callback delivery, duplicate notifications, early/late exit ordering, and blocked input after exit. Debug build, repository file-length lint with zero errors, diff checking, and independent specification/quality reviews passed.

In the updated IbudoDebug, interrupted a disposable mega-dev pane's owned master after it reached Ready and printed a marker. Traces confirmed exit 255 and cleared remote cwd. A screenshot showed the marker and SSH connection-closed output intact, with no Ghostty exit banner. The footer showed Connection ended and exposed Reconnect. Reconnect opened a fresh pane, reached Ready, and reported authenticated `/tmp` cwd. Ordinary logout closed that pane; explicit close removed the retained failure pane. All test-owned connections were cleaned up and the original local pane and unfiltered profile list restored. Evidence is under `.build/ghostty-exit-check/` and `.build/ssh-exit-*.log`.
