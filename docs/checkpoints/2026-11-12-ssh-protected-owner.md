# Protected owner credential adapter checkpoint

## Source manifest

- `TerminalServer/ssh_protected.go`: dedicated one-request protocol, post-read owner authentication, exact resource checks, pending ordinary input gate, single nonblocking protected write, managed pollable PTY setup.
- `TerminalServer/main.go`: terminal gate, ordinary input routing, managed-only pollable PTY setup before emulator setup, raw descriptor resize.
- `TerminalServer/lifecycle.go`: raw descriptor foreground ioctl preserves nonblocking mode.
- `TerminalServer/ssh_protected_test.go`: framing, invalid secret, peer timing, exact generation, pending input, exited resource, backpressure, single-write partial outcomes, pollable descriptor, real PTY ordinary input/output.
- `IbudoTerminalRuntime/SSH/SSHProtectedOwnerConnection.swift`: exclusive CLOEXEC socket under native fork lock, signed server validation before preflight returns, one delivery or cancellation, uncertain acknowledgement never replayed.
- `IbudoTerminalRuntime/SSH/SSHProtectedOwnerPeer.swift`: LOCAL_PEERTOKEN full audit token, expected helper designated requirement, canonical executable path.
- `IbudoServices/SSH/SSHSecretInsertionCoordinator.swift`: `insertResult(target:authorizeBeforeRetrieval:deliver:)`, async MainActor preflight hook runs before retrieval and rechecks cancellation. Default remains true for existing local PTY path.
- `SwiftPMTests/IbudoServicesSwiftPMTests/SSHProtectedOwnerAuthorizationSwiftPMTests.swift`: rejected preflight never reaches fake Keychain or delivery.

## Root integration contract

Register `server.serveSSHProtected(net.Conn)` only on a private owner Unix listener at the ordinary terminal socket path plus `.protected`. No generic host method or forwarding registration.

`SSHProtectedOwnerConnection.init(socketPath: String, resource: Data, expectedServerBundle: URL) throws` verifies the running signed helper and waits for server-side owner GUI authorization before returning. `resource` is JSON encoding of the full exact `sshConnectionResource` including owner serverID/epoch, connection/process generation, terminal/profile identity and profile revision. Derive `expectedServerBundle` from this actual signed GUI bundle's `Contents/Helpers/IbudoTerminalServer.app`, never from remote data.

Call construction in coordinator `authorizeBeforeRetrieval`. Retain the resulting connection only for that invocation, call `deliver(Data) -> SSHSecretDeliveryResult` after existing focus/profile/generation checks, and always `cancel()` on cancellation, retrieval failure, or completed execution. Do not reuse a prepared connection. The server also reauthenticates after reading the complete secret frame and repeats resource/state/input checks immediately before delivery.

Native protocol: UInt32 big-endian JSON header byte count plus JSON bytes; server ready byte 1 or unavailable byte 2. After native Keychain authorization, UInt32 big-endian secret byte count plus raw UTF8. Final byte 1 delivered, 2 unavailable, 3 failed before PTY delivery, 4 partial/uncertain. A missing final byte means uncertain delivery. The server discards/clears secret buffers and closes the socket after one request. No secret enters exchange jobs, receipts, diagnostics, or logs.

Remote viewers receive no protected adapter or native credential controls. Existing Keychain access policy remains untouched. Unsupported platform owner peer hooks reject access.

## Verification status

Focused Go check passed: `./scripts/build-terminal-server.sh go test -run '^TestSSHProtected' -count=1 .` reported `ok ibudo-terminal-server 0.430s`. Linker duplicate flag warnings only. Swift formatting passed for owned files using a temporary `.build/ssh-protected-swift-format.json` config copy adding the missing `orderedImports.shouldGroupImports=false` key. Both installed formatters rejected the existing config without that key; repository config is unchanged.

Whole-repository file_length and native Swift tests are coordinated by root. No actual Keychain authorization or live app operations were triggered by this worker. Signed owner GUI acceptance remains separate and unrun.

The managed-only PTY setup follows creack/pty v1.1.24 `pty_darwin.go` and Go `os/file_unix.go`: an already-nonblocking descriptor passed into `os.NewFile` gets Go poller support. Managed descriptor operations use `SyscallConn`, because `File.Fd` can revert a pollable descriptor to blocking. Emulator protocol replies execute while `terminal.mu` is held, excluding protected writes; ordinary input uses the shared input gate.
