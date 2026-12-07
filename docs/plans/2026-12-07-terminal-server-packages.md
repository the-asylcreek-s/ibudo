# TerminalServer packages

Implementation plan, per commit: [2026-12-07-terminal-server-packages-implementation.md](2026-12-07-terminal-server-packages-implementation.md).

One PR, one commit per step below. Every commit builds and passes the Go suite on its own.

## Problem

All 143 non-test Go files (28.5k lines) and 128 test files (29.3k lines) in `TerminalServer/` are `package main`.
Counts are from main at `3b0f79b6`.

- Nothing enforces boundaries. Every file can reach every unexported name, so feature code calls into the
  session and SSH runtime and back. File prefixes (`host_git_*`, `ssh_profile_*`) and identifier prefixes
  (`hostStorage`, `sshProfile`) mark packages the compiler doesn't know about.
- `go test` caches results per package. Any change reruns all 29k lines of tests under `-race`.
- Go's guide for server projects says to keep "the Go packages implementing the server's logic in the
  `internal` directory" ([go.dev/doc/modules/layout](https://go.dev/doc/modules/layout)).
  `RemoteHelpers/ibudo-remote` already does this with `cmd/` and `internal/`.

The layout was never designed. The prototype was a single folder, and `35e2b5e5` moved it as-is. Since then
the restart check has kept it that way: a subpackage would not be part of the server's build identity.

## Build identity (commit 1)

`server_fingerprint()` in `scripts/build-terminal-server.sh` hashes `find . -maxdepth 1` Go files. That one
hash is three things:

- the `--check` stamp, which the Xcode embed phase enforces
- `main.buildID`, which the server reports in `hello`
- what `serverOutdated` compares, which leads to the app's restart offer

A change in a subpackage would leave all three unchanged. The app would then keep running an old server
without saying so.

Change: hash every `.go` (non-test) file, `go.mod`, `go.sum` and `Info.plist` under the module, recursively.
Skip `testdata`, which Go doesn't build. This is the same approach the `ibudo-remote` half of the
fingerprint already uses. Prune with `-name '.?*'`, not `'.*'`, because `'.*'` matches `.` itself and
prunes the whole tree.

The fingerprint stays a source hash and doesn't switch to a binary hash. Signing rewrites the binary, so the
same sources built in another worktree would ask for a restart.

Requirement: changing only test files must never restart the server on install. That covers `_test.go` in any
package and anything under `testdata/`. The current hash already meets it. Checked on main: `c9a11113..3b0f79b6`
changes 40 test files and 7 production files. With the 7 production files put back to `c9a11113`, the
fingerprint is the same as `c9a11113`'s. The restart main does ask for comes from `c6db4ad7` ("perf(test): speed
up the slowest go tests"). That commit added test timing hooks to production code: `hostStorage.busyTimeout`,
`hostActivity.retryBaseDelay`, `server.hangupGrace`, and `commentTimeout` in `ibudo-remote`. Those are server
changes, and a source hash can't tell that their defaults behave the same.

`-X main.buildID` becomes `-X ibudo-terminal-server/internal/server.buildID` in the last commit, when
`buildID` moves. `service_test.go` overrides the variable in place, so it stays a package variable and isn't
passed in. `go build` ignores an `-X` path that names no symbol, and an empty `buildID` makes `serverOutdated`
always false (`service.go:127-129`), so the app would never offer a restart. Commit 14 checks that the
fingerprint string is inside both built binaries.

Not in scope: changes that only touch comments still change the hash and still ask for a restart. They did
before this PR too.

## Target layout

```
TerminalServer/
  go.mod  Info.plist  PROTOCOL.md  Patches/  Experiments/  testdata/  verify-startup.py  smoke.py
  cmd/terminal-server/main.go     calls server.Main; the flags stay in server
  internal/
    hostapi/        host-service envelope: request/response/error, identity, versions, payload limit,
                    change domains, strict JSON decode, request errors, UUID helpers
    layout/         workspace layout model and operations
    vt/             libghostty-vt emulator (cgo), appearance, PNG images
    linktarget/     link parsing and path containment
    ports/          host port scan
    sshprofile/     profile model, validation, rows, fingerprint, OpenSSH import, argv and owner command
    storage/        SQLite store, migrations, schema, probe
    activity/       activity log, display text, retry, owner event constructors
    trace/          host trace
    files/          host file reads and watch
    git/            host git jobs, leases, watch
    exchange/       staged request exchanges
    github/         GitHub reads, mutations, journal, worker, recovery
    remoteservers/  remote server list, probe, SSH transport
    server/         the terminal, session and SSH-connection runtime, and the host-service handlers
```

Imports run one way. Arrows point down to dependencies:

```
server → remoteservers, github, exchange, git, files, trace, activity, storage, sshprofile,
         ports, linktarget, vt, layout, hostapi
remoteservers → sshprofile, activity, hostapi
github → git, storage, trace, hostapi
git → files, activity, hostapi
trace → activity, hostapi
activity → storage, hostapi
storage, sshprofile, exchange, files → hostapi
layout, vt, linktarget, ports → (nothing in the module)
```

Sizes today, non-test: `server` is about 17.0k lines and the other packages total about 11.5k. The largest
are `sshprofile` (2.8k, with the import and command files), `github` (1.9k), `remoteservers` (1.3k),
`activity` (1.2k), `git` and `files` (1.1k together) and `storage` (1.1k).

## Rules

**`server` stays one package.** Session code holds `sessionMu` and then the server's `mu` 69 times (via
`h.owner.mu`). It does this to commit layout changes, launches and SSH connection state together.
`host_session.go:176` gives the reason: "Fence accepted launches before releasing owner.mu". The terminal
registry, ledgers, `sshConnections` and session state are one consistency domain. Splitting them would
change the locking, not the file organisation. That is out of scope.

**Handlers stay in `server`, engines move.** The `hostServices.execute` switch and every `*hostServices` or
`*server` method stay in `server`. What moves is code that runs without them: types, stores, pure logic. A
file that mixes the two is split. For example, `host_owner_events.go` keeps its `*server` methods, while
`ownerEvent`, `ownerEventID` and `gitOwnerMutation` move to `activity` and `git`.

**Methods go with their receiver type.** Go can't define methods on a type from another package. Three files
define methods on types that move before them:

- `context.go`: the two cgo `*emulator` methods (`context`, `imagePlacements`) move to `vt`. The
  `*terminal` and `*server` methods stay in `server`.
- `host_github_journal.go` has 9 `*hostStorage` methods. Commit 7 turns them into functions that take
  `*storage.Store`. They only call `withDatabase`, which `storage` exports. They move with the rest of
  `github` in commit 12.
- `host_github_mutation.go:427` defines `(*hostGit).acquireGitHubWorkflowLease`, which uses git's lease
  internals. Commit 10 moves it into `git` as an exported method.

**`main` stays in `server`.** Two re-exec children (`TestShutdownServerProcess`, `TestSelfCheckServerProcess`)
reset `flag.CommandLine` and `os.Args` and call `main()` (`shutdown_test.go:25-48`). So `func main()` becomes
`server.Main()`, flags included, and `cmd/terminal-server/main.go` only calls it.

**GitHub gets a service struct.** Ten `*hostServices` methods and the `githubRunners` map hold the
worker and recovery state. They become `github.Service`, with its dependencies passed in at construction:
storage, git, trace and an `invalidate` callback. This is the same pattern `newRemoteServers` already uses.
`hostServices` keeps a `github *github.Service` field. GitHub records no owner events, so no recorder is
passed. Its only use of `activity` is `activityErrorCode`, which maps storage and context errors. That
mapping moves to `storage.ErrorCode` in commit 7, so `github` doesn't import `activity`. `activity` keeps only
its own `activity_record_too_large` case and falls through to `storage.ErrorCode`; callers outside `activity`
never see that error (`host_activity.go:120,172`). This is the only real refactor in the PR; everything else
is moving code.

**Shared helpers move down, under their real names.** `decodeSSHRequest` is the strict decoder for every
host request, so it becomes `hostapi.Decode`. `sshUUID` and `sshNewUUID` become `hostapi.ValidUUID` and
`hostapi.NewUUID`. `terminalNotificationEvent` moves to `activity`. `validTerminalID` and `contained` move
to `hostapi` and `linktarget`. `sshOwnerEnvironment`, `sshShellCommand` and the rest of
`ssh_connection_command.go` move to `sshprofile`, which `remoteservers` already imports. A name-level scan
shows that file has no other in-module dependencies.

**Exports.** Only names used from another package are exported, and they drop the package prefix:
`layoutState` → `layout.State`, `hostStorage` → `storage.Store`, `sshProfile` → `sshprofile.Profile`,
`hostGit` → `git.Service`. File names drop it too: `host_storage_migrate.go` → `storage/migrate.go`.

**Tests follow what they exercise.** A test that calls only package API moves with the package. A test that
drives the socket or `hostServices` (`newHostServices`, `hostPeerAuthorization`, `connectTest`) stays in
`server`, renamed if it would otherwise be misleading. The scan finds these in every extracted package
except `layout`, `ports` and `sshprofile`. Most are in `github` (5 files), `storage` (5), `activity` (4)
and `remoteservers` (3).

**Re-exec tests stay with their child.** A test that re-runs its own test binary (`os.Args[0]` or
`os.Executable()`) with `-test.run=^TestX$` must be in the same package as `TestX`. That covers six pairs:

- through `os.Args[0]`: `TestHostStorageInterruptedWriterProcess`, `TestShutdownServerProcess`,
  `TestGitHubDebugCloseProcess`
- through `os.Executable()`: `TestHostPeerFixture`, `TestRemoteSSHListenerFixture`,
  `TestSelfCheckServerProcess`. The last one is defined in `shutdown_test.go` and started from
  `service_test.go`. Both files stay in `server`.

Two children have more than one parent:

- `TestHostStorageInterruptedWriterProcess` is started from `host_storage_adoption_test.go`,
  `host_storage_hot_journal_test.go` and `host_storage_startup_test.go`, which use `newHostServices`. The child
  and all three files stay in `server`. Only the tests that use storage API alone move to `storage`.
- `TestRemoteSSHListenerFixture` is started through `fakeRemoteSSH`, which the server test
  `TestRemoteServersVersionMismatchDoesNotPublishEndpoint` also uses. The fixture moves to `remoteservers` and
  is copied into server tests, so the test list shows that name twice.

**Build-tagged tests move with their package.** Three test files compile only under one tag setting:

- `vt_upgrade_test.go` (`vt_upgrade`) calls `*emulator` internals. The default suite never builds it. It
  moves to `vt` in commit 4.
- `host_github_pause_debug_test.go` (`ibudo_debug`). The default suite never builds it either. Commit 12
  splits it. `TestGitHubClosePersistsAfterPauseCancellation` builds `githubMutationWorker` directly and moves
  to `github`, seeded from storage only. The re-exec pair (`TestGitHubAcceptancePause`,
  `TestGitHubDebugCloseProcess`) drives `hostServices.execute` and stays in `server`.
- `host_github_pause_release_test.go` (`!ibudo_debug`) only calls `pauseAfterGitHubClose`. It moves to `github`
  with that function.

**Tests outside the server package import the SQLite driver themselves.** Today `host_storage.go` registers
`sqlite3` for the whole package. Four sshprofile tests (fingerprint, store, recovery, mutations) call
`sql.Open("sqlite3", …)`, so one sshprofile test file imports `_ "github.com/mattn/go-sqlite3"`. They skip
unless the interop fixture is set, so only the interop run would catch a missing driver.

**Interop runs one package at a time.** Over `./...`, `go test` runs packages in parallel against the one
shared fixture, and `TestSSHProfileReadsMatchNativeCodec` opens it `mode=rw`. The interop recipe's `go test`
gets `-p 1`.

**Test helpers are copied, never shared.** A helper needed in more than one package is copied into a
`_test.go` file in each. A shared helper package would be non-test `.go` files, which count toward the
fingerprint, so changing a helper would ask for a restart. Production files export only the test-only names
listed in the implementation plan.

**Swift builds the server's test binary in one place.** `IbudoTests/TestSupport/SSHCredentialOwnerFixture.swift:98`
runs `build-terminal-server.sh go test -c … .`. Commit 14 changes `.` to `./internal/server`.

**`testdata/` stays at the module root.** Swift tests read `TerminalServer/testdata/*`, so it is a
cross-language contract. Go tests in subpackages read it by relative path.

**No wire changes.** `PROTOCOL.md` and every fixture stay as they are. The only Swift changes are the
fixture build path above and comments that name Go file paths.

## Commits

1. `build(terminal): fingerprint every package in the server module`
2. `refactor(terminal): extract hostapi`. This commit has the most identifier renames. Doing it first keeps
   them out of the later commits.
3. `refactor(terminal): extract layout`
4. `refactor(terminal): extract vt`. `ghostty.go`, `appearance.go`, `image_png.go`, the emulator half of
   `context.go` and `vt_upgrade_test.go`.
5. `refactor(terminal): extract linktarget and ports`
6. `refactor(terminal): extract sshprofile`. The interop recipe's `-run … .` becomes `-p 1 -run … ./...`
   here, so the interop tests cover the first package that moves.
7. `refactor(terminal): extract storage`. `host_services.go` sets `startupError` directly, so `storage.Store`
   gets a setter for it. `storage.ErrorCode` replaces the shared part of `activityErrorCode`.
8. `refactor(terminal): extract activity`. `host_activity_recovery_test.go:14-15` sets `busyTimeout` and
   `retryBaseDelay` through `hostServices`, and that test stays in `server`. Commits 7 and 8 export the two
   timings as options (`storage.Store.BusyTimeout`, `activity.Log.RetryBaseDelay`), not as test-only setters.
9. `refactor(terminal): extract trace`
10. `refactor(terminal): extract files and git`
11. `refactor(terminal): extract exchange`
12. `refactor(terminal): extract github behind a service`
13. `refactor(terminal): extract remoteservers`. `TestRemoteServersTurnOffAfterReconnectBudget` moves with
    `remoteReconnectBudget`; no seam.
14. `refactor(terminal): move the runtime to internal/server and main to cmd`. `main()` becomes
    `server.Main()`. Update the build script (`./cmd/terminal-server`, `-X` path), the justfile owner fixture
    (`go test -c ./internal/server`), `SSHCredentialOwnerFixture.swift` and the Swift path comments.

Use `git mv` so history follows the files, and check rename detection with `git diff -M --stat` per commit.
Renaming identifiers with `gofmt -r` is optional; the compiler catches anything missed.

## Verification

Every commit:

- `just terminal-server-lint`, `just terminal-server-test` (`go test -race ./...`) and
  `just terminal-server-verify-fresh`.
- Tagged builds, which the recipes above don't compile:
  `build-terminal-server.sh go vet -tags ibudo_debug ./...` and
  `build-terminal-server.sh go test -tags vt_upgrade -c -o /dev/null <vt package>`.
- Test inventory: `go test -list '.*' ./... | grep '^Test' | sort`, run with and without
  `-tags ibudo_debug`, matches the list from before the PR. No test is lost or skipped by a move.

Commit 1 also gets a negative check:

- Add a `.go` file in a temporary subdirectory: `--check` must fail and the fingerprint must change.
- Edit a `_test.go` file at the root, add a `_test.go` file in a temporary subdirectory, and edit a
  `testdata/` file: the fingerprint must not change for any of them.
- Remove both changes afterwards.

Commit 14 also checks that the fingerprint in `.build/terminal-server/terminal-server.fingerprint` is inside
both `terminal-server` and `terminal-server-debug` (`strings -a … | grep -qx`).

End of PR:

- `just terminal-server-interop-test`. This covers the Swift fixtures, the owner fixture process
  replacement and the session interop.
- `just terminal-server-verify-startup`.
- `just fresh-mac-test`. AGENTS.md requires it before landing test changes. It runs the Go suite with an
  empty `HOME`, plus the unit and component schemes. The component scheme includes
  `SSHCredentialRuntimeCompositionTests`, which builds the server's test binary through
  `SSHCredentialOwnerFixture`.
- Build and launch `IbudoDebug`. The new `buildID` makes the restart offer appear once. Accept it, open a
  pane, and check that a session restores.

## Risks

- **Size.** About 58k lines move. Review per commit. Each one is mechanical except commit 12.
- **Hidden package-level state.** Package `var`s such as `changesWaitTimeout` and `recoverHandlerPanics`,
  which tests override, may end up in a different package from the test that overrides them. The
  test-inventory check plus `-race` will catch most of these. Fix each one where it lands. Known cases:
  - `remoteReconnectBudget` (`remote_servers_test.go:712`) is set by one test that uses only `remoteservers`
    API. That test moves with the variable.
  - `busyTimeout` and `retryBaseDelay`, handled in commits 7 and 8.
  - `defaultHangupGrace` and `hangupGrace` stay in `server` with the tests that set them.
- **cgo.** `ghostty.go`, `image_png.go`, `context.go`, `host_files_watch_darwin.go`, `host_peer_darwin.go`
  and `host_storage_probe_sqlite.go` use cgo. The build script's `CGO_CFLAGS` and `CGO_LDFLAGS` apply to
  every package, so nothing changes there. `--check` and the startup check confirm the linked binary.
- **Landing restarts the server.** Every install that picks up this PR asks for a restart once, because the
  `buildID` changes.

## Not in scope

- Splitting `server` further. That means changing the session, terminal and SSH locking.
- Pulling handler-only code such as snippets, composer and SSH credentials out of `server`. It has no engine
  of its own to extract.
- Restart prompts for changes that only touch comments.
