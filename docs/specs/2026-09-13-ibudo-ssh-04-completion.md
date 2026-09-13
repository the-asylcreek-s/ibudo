# Ibudo ssh.04 completion evidence

Date: 2026-09-13

Task: `ssh.04` Remote Files Capability Reads

Status: Complete. Automated implementation, protocol, and headless real-OpenSSH evidence; UI acceptance was not exercised.

## Implemented contract

The authenticated filesystem helper now implements `fs.list`, `fs.stat`, and
`fs.read`. Swift exposes an asynchronous runtime API for a focused SSH pane's trusted
remote context. Remote Files UI remains owned by `file-preview.06`.

Requests retain pane, SSH process generation, launch identity, connection generation,
helper session, and remote root ownership. Tool contexts additionally validate the
tool address and registration generation. Store validation checks authoritative
context; registry validation checks focus and projected context around the await.
Revision checks reject changes away and back.

The helper confines descendant operations through `os.OpenRoot`, rejects noncanonical
paths, and returns bounded results. Lists contain at most 1,024 entries, ordered with
directories first. Reads accept byte offsets and a maximum of 65,536 bytes. Valid
UTF-8 samples return text; binary samples return metadata only. Stat preserves
symlink metadata. Reads refuse final symlinks and special files, using nonblocking
open and descriptor checks to handle replacement races. Payloads are capped at
512 KiB. Filesystem work has bounded concurrency and cancellation suppresses pending
results.

Read errors use stable codes without OS error text. The existing manual/profile
OpenSSH launch and authentication policies remain in place. Failures before the
authenticated helper handshake remain unclassified. The runtime separates helper,
protocol, deadline, cancellation, and filesystem-operation failures.

## Privacy evidence

`terminal.ssh.remote_files_operation` emits only method, result, stable read-error
code, and bounded duration/count/byte values. Its persistence adapter explicitly
allowlists these fields and drops pane, workspace, path, profile, credential,
destination, helper, tool, and payload data. It uses the existing NDJSON trace writer.

The Xcode component test injects private sentinel values into identity, cwd,
configuration, and metadata fields, then verifies their absence from the recorded
trace. A second test verifies rejection of unknown enum values and out-of-range
numbers. Both passed.

## Verification

- `swift test --no-parallel --disable-code-coverage --filter 'SSHRemote|RemoteTool'`:
  211 tests in 26 suites passed on the final implementation.
- `just focused-test IbudoComponentTests IbudoComponentTests/SSHRemoteFilesTraceRecordingTests`:
  2 tests passed, using shared DerivedData and disabled coverage.
- `go test ./...`: passed.
- `go test -race ./internal/remotefs ./internal/server`: passed.
- `go vet ./internal/remotefs ./internal/server`: passed.
- Focused helper tests also passed on the declared Go 1.26.5 toolchain.
- `just remote-helper-sync` and `just remote-helper-verify`: passed. All three shipped
  helper artifacts and the manifest were regenerated.
- Repository `swiftlint lint --no-cache --only-rule file_length`: passed with warnings
  and no errors.
- Tracked and untracked whitespace checks passed.
- Independent helper/protocol and runtime reviews finished without shipping blockers.
  Runtime regression tests cover focus/root changes away and back, delayed failures,
  and shell-root clear arriving before the degraded-state callback.

The filesystem tests exercise real files and authenticated helper framing. Swift
store tests exercise the authenticated primary/filesystem transport pair with
controlled delayed responses. The additional live checks below exercise the
production registry over real OpenSSH without launching app UI.

## Headless real-OpenSSH verification

Ran a disposable loopback `sshd` with isolated keys, configuration, remote home, and
helper installation. Tests invoke the production capability coordinator and registry,
run a live Bash session over OpenSSH, and wait for authenticated shell cwd reports.
The context target comes from that observed report, without injected trusted state.
The unhosted `IbudoEnvironmentTests` target uses a capturing terminal adapter and
does not create a window or launch IbudoDebug.

```sh
IBUDO_SSH_REMOTE_FILES_ACCEPTANCE=1 just focused-test IbudoEnvironmentTests IbudoEnvironmentTests/SSHRemoteFilesOpenSSHAcceptanceTests
```

Final result: 2 tests executed, 0 failures, 0 skips, in 29.377 seconds. Manual and
profile connections each verified:

- Separate authenticated primary and filesystem helper processes.
- Directory listing, stat, text and metadata-only binary reads, and offset/byte limits.
- Stable missing-file and symlink-read errors.
- A real remote cwd change rejects the old target; the fresh target reads successfully.
- Terminating the filesystem helper degrades the capability and makes reads unavailable.
- The same live SSH shell remains usable after helper failure.

Async teardown waits for fixture-owned transports to exit before deleting fixture
files. Post-run inspection found no fixture directories, socket aliases, or
fixture-scoped processes remaining. File-length lint and whitespace checks passed.
Independent review found no remaining acceptance-test blockers.

The existing manual/profile capability readiness test also passed separately. An
intermediate expanded run failed once during manual helper startup, before any file
operation, with `remote capability unavailable`. The profile case and subsequent
final manual/profile run passed. The startup cause was not established; the passing
rerun does not prove that the teardown improvement caused or fixed it. Test-owned
startup failure reporting now includes the bounded capability diagnostic code.

Evidence logs:

- `/Users/asyl/Library/Logs/ibudo-ssh04-live-preflight.log`
- `/Users/asyl/Library/Logs/ibudo-ssh04-files-openssh-cleanup.log`
- `/Users/asyl/Library/Logs/ibudo-ssh04-files-openssh-final.log`, intermediate startup failure.

Final xcresult:
`/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Logs/Test/Test-IbudoEnvironmentTests-2026.09.13_19-42-44-+0100.xcresult`.

This verifies a real macOS loopback SSH connection. It does not establish behavior
on a separate Linux host, over a remote network, or through the app's visible UI.

Repository-wide `go vet ./...` still reports the pre-existing unreachable return at
`RemoteHelpers/ibudo-remote/internal/remotetool/actions.go:78`. The same statement is
present in the starting commit. It was left outside this task's scope.

## Live Files trace persistence evidence

The headless acceptance tests now connect actual registry Files events to the
production `TerminalRuntimeBootstrap.recordTraceEvent` adapter, `RuntimeTraceRecorder`,
and `RuntimeTraceFileWriter`. Assertions read the flushed NDJSON file from disk.
Both manual and profile tests passed with trace capture enabled, with no skips.

Each connection produces exactly 10 ordered records: six successful operations,
two read failures (`not_found` and `invalid_path`), one stale-context rejection, and
one unavailable read after helper termination. Tests assert method, result, status,
unique trace/span IDs, exact allowlisted attributes, directory count, text byte count,
and bounded `files_duration_ms`. Request latency is recorded in that attribute;
the generic wrapper span duration measures trace recording.

Privacy assertions reject extra envelope/attribute fields, nonempty span events,
remote paths embedded in strings, pane/helper-session/profile/reporter IDs, channel
secrets, destination data, filenames, and file contents. The pre-existing component
tests separately cover injected credential/helper metadata and invalid attribute
values. These assertions concern Files-operation traces, not all app trace categories.

The final live run retained and exported 20 verified records:

- `/Users/asyl/Library/Logs/ibudo-ssh04-trace-evidence-20260913-1952/manual.ndjson`
- `/Users/asyl/Library/Logs/ibudo-ssh04-trace-evidence-20260913-1952/profile.ndjson`
- Run log: `/Users/asyl/Library/Logs/ibudo-ssh04-live-traces-final.log`
- Result bundle: `/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Logs/Test/Test-IbudoEnvironmentTests-2026.09.13_19-52-54-+0100.xcresult`

Both tests passed, repository file-length lint passed, and no fixture directories or
socket aliases remained. No production tracing changes were needed.

## Deferred scope

Remote tree and preview UI, captured file panes, `fs.home`, remote nvim preview
actions, SFTP fallback, and remote writes remain deferred. No interactive SSH
authentication behavior or remote configuration was changed.

Implementation contract and ownership:
[plan](../plans/2026-09-13-ibudo-ssh-04.md).
