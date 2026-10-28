# Native terminal reconnect prototype

Goal: prove that a persistent PTY and headless Ghostty can restore a newly created native Ibudo Ghostty surface, and compare the same behavior with private tmux.

This is disposable experimental code. Managed SSH, production session persistence and backend selection are outside this implementation.

1. Create a dedicated worktree and standalone `IbudoTerminalLab` target. Use the existing native Ghostty package without normal Ibudo startup. The unique bundle ID and scratch state root isolate preferences, resources, shell home and evidence. The prototype does not open an Ibudo database.
2. Build the pinned headless Ghostty library and a persistent Unix-socket server. It owns PTYs and exposes attach/input/resize/snapshot/status. Client disconnect must only detach. A private tmux server supplies the comparison backend. Only prototype children may be stopped.
3. Implement a native app with visible backend selection, lifecycle controls, process identity and surface generations. Attach after native surface creation; explicitly destroy the old surface before reconnecting. Capture evidence from the native renderer, not just the wire stream.
4. Run identical checks for both backends: initial input, output while detached, actual shell PID continuity, primary/alternate-screen restoration, exit from alternate screen, resize and subsequent input. Record limitations and failures honestly. Reopen the whole app against the surviving server.
5. Review isolation and acceptance evidence with the quality reviewer; fix material issues. Run repository file-length lint and the focused build. Leave the isolated app runnable with one command and retain evidence and a backend recommendation.

Builds use the shared DerivedData path from justfile. No commits, production app launches, user tmux mutations, production configuration writes or managed SSH changes.
