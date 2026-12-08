# TerminalServer packages: implementation plan

This is the writer's contract for IBD-485. The design is [2026-12-07-terminal-server-packages.md](2026-12-07-terminal-server-packages.md).
Where the two disagree, this file wins. Code references are to `3b0f79b6`.

**How this was derived.** A scratch `go/types` analyzer (stub importer, `FakeImportC`) resolved every identifier
to its object through `types.Info.Uses`: package-level names, methods and struct fields. It ran under three tag
sets: default, `ibudo_debug` and `vt_upgrade`. It mapped each declaration to its target package and checked the
design's import graph. Because it resolves objects rather than names, local variables such as `request` or
`event` are not counted. A second `go/ast` pass found unkeyed composite literals. `grep` found re-exec tests,
relative paths and package variables that tests override. With the declaration splits below, the import graph
matches the design with no violations, and the commit order is a valid topological order.

## Rules for the writer

- **Test helpers are copied, never shared.** A helper needed in more than one package is copied into a
  `_test.go` file in each package. Never create a shared test-helper package: it would be non-test `.go` files,
  which count toward the fingerprint, so changing a helper would ask for a server restart. That breaks the rule
  that test-only changes never restart the server.
- **Test-only exports are fixed.** Production files export, for tests only, exactly the names listed in
  §Test-only exports. Do not add any beyond that list. If a test seems to need one, stop and report.
- Use `git mv` for every move. Check rename detection with `git diff -M --stat` per commit.
- Every commit builds and passes the per-commit check `V` below on its own.

## Findings that change the design

| # | Finding | Evidence | Change |
|---|---|---|---|
| 1 | `protocolVersion` is used by remoteservers. | `service.go:20`, `remote_server_probe.go:55` | Move it to `hostapi.TerminalProtocolVersion` in commit 2. |
| 2 | `errSnapshotTooLarge` is used by the emulator. | `event_writer.go:13`, `ghostty.go:166` | Move it to `vt.ErrSnapshotTooLarge` in commit 4. |
| 3 | No `remoteReconnectBudget` seam is needed. Only `TestRemoteServersTurnOffAfterReconnectBudget` sets it, and that test never calls `newHostServices`; it uses only remoteservers, activity and sshprofile API. | `remote_servers_test.go:711-714` | Move that test into `remoteservers` with the variable. No seam. |
| 4 | Two of the six re-exec pairs have more than one parent. `TestHostStorageInterruptedWriterProcess` is started from 4 places in 3 files. `TestRemoteSSHListenerFixture` is started through `fakeRemoteSSH`, which a server test also uses. | `host_storage_adoption_test.go:24`, `host_storage_hot_journal_test.go:50,98`, `host_storage_startup_test.go:315`; `remote_server_ssh_test.go:94-122,116`; `remote_servers_test.go:287` | (a) The storage child and all its parents stay in `server`, including `host_storage_adoption_test.go`. (b) The SSH fixture lives in `remoteservers` and is copied into server tests (about 95 lines). The test list then shows `TestRemoteSSHListenerFixture` twice. |
| 5 | Tests call `main()`. The `TestShutdownServerProcess` and `TestSelfCheckServerProcess` children reset `flag.CommandLine` and `os.Args`, then call `main()`. The self-check script forwards arbitrary server flags into them. | `shutdown_test.go:25-48`, `service_test.go:181` | Flags stay in `server`: `func main()` becomes `server.Main()`. `cmd/terminal-server/main.go` only calls `server.Main()`. |
| 6 | `host_github_pause_debug_test.go` cannot move whole to `github`. The re-exec pair uses `githubWorkflowFixture.host`, which builds `*hostServices`, and `fixtureMutationRPC`, which calls `h.execute`. | `host_github_worker_test.go:236-271,296-308` | Split the file. `TestGitHubClosePersistsAfterPauseCancellation` moves to `github`; `completeGitHubClose` only needs pause plus finish (`host_github_worker.go:231-234`), so its setup becomes a storage-only seed. The pair and the debug `TestGitHubAcceptancePause` stay in `server`. Both test lists are unchanged. |
| 7 | There are 10 `*hostServices` methods in the GitHub files, not about 14. | `grep '^func (h \*hostServices)' host_github_*.go` | — |
| 8 | `github.Service` breaks tests that swap `h.git` or `h.storage` after construction. | `host_github_mutation_test.go:16`, `host_github_effects_test.go:606-611`, `host_github_worker_test.go:260-264`, `host_github_read_test.go:15,64` (builds `&hostServices{git: g}` with no GitHub service) | Fixed in commit 12. Server wrappers accept a nil `h.github`. |
| 9 | Small test helpers are used across the new package boundaries. | Scan of test helper users | Copy them (§Copied test helpers). |
| 10 | Relative paths in tests break when files move: 17 sites in 13 files. Some `t.Skip` instead of failing, so the `-list` check cannot catch a broken path. | `grep '"\.\./\|"testdata'` | Fix the paths in the commit that moves the file, and compare the SKIP list against the baseline. |
| 11 | `go vet` composites: 61 unkeyed literals of moved structs used from another package would fail `just terminal-server-lint`. | AST pass: `hostIdentity{…}` ×29, `githubMutationRef` ×12, `githubMutationScope` ×11, `sshCredentialID` ×6 (`host_ssh_credentials.go:177`), `remoteServerVersion` (`host_remote_servers.go:83`), `githubCreatePublish` ×2 | Add field keys in the commit that moves each type. |
| 12 | Tests that stay in server reach into moved packages' internals. | §Test-only exports | Moving a test, copying a helper or adding a narrow accessor removes most of them. Locks, maps and timers are never exported. |
| 13 | Four sshprofile test files call `sql.Open("sqlite3",…)`, not one. | fingerprint, store, recovery and mutations tests | One blank `_ "github.com/mattn/go-sqlite3"` import in any sshprofile test file covers all four. |
| 14 | Server `retryStorage` locks `hostActivity.mu` directly. | `host_storage_status.go:103-111` | `activity.Log.AdoptStorage` in commit 8. |
| 15 | `ssh_helpers.go:352` builds a `hostGit` literal with 7 unexported fields. | | `git.NewRemote` constructor in commit 10. |
| 16 | `executeFiles` reads page-set internals for `files.page`. | `host_files.go:126-137` | `files.Page` function in commit 10. |
| 17 | Interop over `./...` runs packages in parallel against one shared fixture. `TestSSHProfileReadsMatchNativeCodec` opens it `mode=rw`. Today it is one process. | `ssh_profile_store_test.go:26`, `justfile:50` | Add `-p 1` to that one `go test` line in commit 6. |
| 18 | A wrong `-X` path fails silently: `go build` ignores an unknown symbol. An empty `buildID` makes `serverOutdated` always false (`service.go:127-129`), so no restart is ever offered. | | Commit 14 checks that the fingerprint string is inside both binaries. |
| 19 | The owner-fixture lines in the interop recipe build a binary nothing uses. `LocalOwnerProcessReplacementTests` is an empty suite, and `IBUDO_RESTART_TEST_HELPER` is read nowhere. | `justfile:53-54`, `SwiftPMTests/IbudoServicesSwiftPMTests/ServerActivityWriterTests.swift:166` | Still change `.` to `./internal/server`, or the recipe fails with "no Go files". Deleting it is out of scope. |
| 20 | `activityErrorCode` callers outside activity never see `errActivityTooLarge`; it is only returned at `host_activity.go:120,172`. | | `github` and the server storage status use `storage.ErrorCode`. `activity.errorCode` stays unexported. |

## Copied test helpers

The original stays where shown. Copies go into a `_test.go` file in each listed package.

| Helper (lines) | Original | Copies |
|---|---|---|
| `storageFixture` (8) | storage | activity, github, server (the server copy uses `storage.New`, `StartupFailure()`, `Path()`) |
| `readStartupFile` (8) | server | storage (`v14_test`) |
| `activityFixture`, `activityEvent`, `activityRead` (16) | activity | server; git (owner-event tests) |
| `gitCall`, `gitFixture`, `gitLease`, `gitWait` (47) | git | server |
| `layoutTestLeaf`, `layoutTestSlot`, `layoutTestSplitNode`, `layoutTestOldStamp` (16) | layout | server (used by 125 server tests) |
| `loadAppearance` (14) | vt | server |
| `nativeSSHDatabase` (21) | sshprofile | server (`host_ssh_import_test.go`) |
| SSH remote fixture (about 95: `fakeRemoteSSH`, `TestRemoteSSHListenerFixture`, `serveFakeRemoteProbe`, the `remoteProbeFrames` family, `remoteVersionFixtures`, `testRemote*` constants) | remoteservers | server |
| `ownerGitExecutor`, `ownerSecret`, a recorder copying `recordOwnerEvent`'s two calls | server | git |

## Baseline (before commit 1)

```sh
cd /Users/asyl/Documents/ibudo && B=.build/ibd485 && mkdir -p $B
just terminal-server-build
S=./scripts/build-terminal-server.sh; T='^(Test|Benchmark|Fuzz|Example)'
$S go test -list '.*' ./... | grep -E "$T" | sort > $B/list-default.txt                     # expect 568
$S go test -tags ibudo_debug -list '.*' ./... | grep -E "$T" | sort > $B/list-debug.txt    # expect 570
$S go test -tags vt_upgrade -list '.*' ./... | grep -E "$T" | sort > $B/list-vtupgrade.txt # expect 570
$S go test -race -count=1 -v ./... > $B/run-0.log 2>&1; grep -E '^(FAIL|ok)' $B/run-0.log
grep -E '^\s*--- SKIP' $B/run-0.log | sed -E 's/ \([0-9.]+s\)$//' | sort > $B/skips.txt
```

The counts 568/570/570 come from the AST scan. If `-list` gives different numbers, stop and reconcile before
commit 1. Delete `.build/ibd485` after the PR (AGENTS.md: no `/private/tmp`).

## Per-commit check `V(<vt>)`

`<vt>` is `.` for commits 1–3 and `./internal/vt` from commit 4. `$N` is the commit number.

```sh
just terminal-server-lint && just terminal-server-verify-fresh
$S go test -race -count=1 -v ./... > $B/run-$N.log 2>&1; ! grep -E '^(FAIL|--- FAIL)' $B/run-$N.log
grep -E '^\s*--- SKIP' $B/run-$N.log | sed -E 's/ \([0-9.]+s\)$//' | sort | diff $B/skips.txt -
$S go vet -tags ibudo_debug ./...
$S go test -tags vt_upgrade -c -o /dev/null <vt>
diff $B/list-default.txt <($S go test -list '.*' ./... | grep -E "$T" | sort)
diff $B/list-debug.txt   <($S go test -tags ibudo_debug -list '.*' ./... | grep -E "$T" | sort)
git diff -M --stat HEAD~1 | grep '=>'        # every git mv shows as a rename
```

The `go test -v` line is `just terminal-server-test` plus `-v`. The only expected list difference is one extra
`TestRemoteSSHListenerFixture` line from commit 13 on.

---

## Commit 1 — `build(terminal): fingerprint every package in the server module`

**Moves:** none.

**Production change:** `scripts/build-terminal-server.sh`, `server_fingerprint()`:

```diff
     vt_fingerprint
     cd "$SERVER"
-    find . -maxdepth 1 \( -name '*.go' ! -name '*_test.go' -o -name go.mod -o -name go.sum -o -name Info.plist \) | LC_ALL=C sort |
+    # Every package in the module. testdata and dot-directories are not built; '.?*' leaves '.' itself.
+    find . \( -name testdata -o -name '.?*' \) -prune -o -type f \
+      \( -name '*.go' ! -name '*_test.go' -o -name go.mod -o -name go.sum -o -name Info.plist \) -print | LC_ALL=C sort |
       while read -r file; do printf '%s\n' "$file"; cat "$file"; done
```

On today's tree the old and new `find` lists are byte-identical (146 entries: 143 `.go` files plus `go.mod`,
`go.sum` and `Info.plist`; no `.go` file below depth 1). So commit 1 leaves the fingerprint unchanged and
causes no restart. `--check` should pass right after the change, before any rebuild.

**Negative checks** (all reverted afterwards):

```sh
just terminal-server-build
mkdir TerminalServer/internal/zzprobe && printf 'package zzprobe\n' > TerminalServer/internal/zzprobe/p.go
! $S --check                                                   # must fail: new non-test .go
rm TerminalServer/internal/zzprobe/p.go
printf 'package zzprobe\n' > TerminalServer/internal/zzprobe/p_test.go && $S --check   # must pass
echo '// probe' >> TerminalServer/layout_test.go && $S --check                            # must pass
echo ' ' >> TerminalServer/testdata/layout/$(ls TerminalServer/testdata/layout | head -1) && $S --check  # must pass
rm -r TerminalServer/internal/zzprobe && git checkout -- TerminalServer/layout_test.go TerminalServer/testdata && git status --short
```

**Verify:** `V(.)`. **Size:** 0 files, about 3 lines.

## Commit 2 — `refactor(terminal): extract hostapi`

**Moves:**

| From | To |
|---|---|
| `host_identity.go` | `internal/hostapi/identity.go` |
| `host_request_error.go` | `internal/hostapi/request_error.go` |
| from `host_services.go`: `hostProtocolVersion`, `hostPayloadLimit`, `hostChangeDomain` and its 9 constants, `hostRequest`, `hostServiceError`, `hostResponse`, `hostInfo`<br>from `host_connection.go`: `hostEnvelopeLimit`, `hostRequestLimit`, `hostUploadRequestLimit`, `hostRequestSizeLimit`<br>from `service.go`: `protocolVersion` | new `internal/hostapi/envelope.go` |
| `decodeSSHRequest` (`host_ssh_profiles.go`), `sshUUID` (`ssh_profile_validation.go`), `sshNewUUID` (`ssh_profile_mutations.go`), `validTerminalID` (`main.go`) | new `internal/hostapi/decode.go` |

**Exports:**

| Old | New |
|---|---|
| `hostProtocolVersion`, `protocolVersion` | `Version`, `TerminalProtocolVersion` |
| `hostPayloadLimit`, `hostEnvelopeLimit`, `hostRequestSizeLimit` | `PayloadLimit`, `EnvelopeLimit`, `RequestSizeLimit` |
| `hostRequestLimit` | `RequestLimit` (only tests use it from outside) |
| `hostUploadRequestLimit` | stays unexported |
| `hostChangeDomain`, `hostDomainX` | `Domain`, `DomainSession`/`Composer`/`Snippets`/`SSHProfiles`/`SSHConnections`/`Servers`/`Activity`/`GitHub`/`Storage` |
| `hostRequest`, `hostResponse`, `hostServiceError`, `hostInfo` | `Request`, `Response`, `Error`, `Info` |
| `hostIdentity`, `loadHostIdentity`, `readHostIdentity` | `Identity`, `LoadIdentity`, `ReadIdentity` |
| `decodeSSHRequest`, `sshUUID`, `sshNewUUID`, `validTerminalID` | `Decode`, `ValidUUID`, `NewUUID`, `ValidTerminalID` |
| `fieldProblem`, `uuidFieldProblem`, `terminalIDProblem`, `invalidRequestMessage`, `requestErrorDetail` | `FieldProblem`, `UUIDFieldProblem`, `TerminalIDProblem`, `InvalidRequestMessage`, `RequestErrorDetail` |
| `exchange{BeginOnlyFields, ChunkProblem, DigestMismatch, DigestProblem, Incomplete, MethodProblem, NotStaging, PageProblem, Running, UnexpectedChunk}` | `Exchange…` with the same suffixes |

**Production changes:** renames only, 332 cross-package references. Key all `hostapi.Identity{…}` literals (29,
including `host_services.go:111`).

**Tests:** none move. Pure hostapi helpers such as `requireHostWaitRevision` are only used by server tests.
About 770 test references are renamed.

**Verify:** `V(.)`, plus check that the `json:"…"` tag lines removed and added in `git diff HEAD~1` match one
to one.

**Size:** 2 files moved (214 lines), about 110 lines cut into new files, about 1.1k lines of renames. This is
the largest diff.

## Commit 3 — `refactor(terminal): extract layout`

**Moves:**
- `layout_model.go` → `internal/layout/model.go`
- `layout_ops.go` → `internal/layout/ops.go`
- `layout_test.go` → `internal/layout/layout_test.go`; `layoutTestFixtureDir` becomes `"../../testdata/layout"`

**Exports:**

| Old | New |
|---|---|
| `layoutState`, `layoutPayload`, `layoutNode`, `layoutSlot`, `layoutSplit` | `State`, `Payload`, `Node`, `Slot`, `Split` |
| `decodeLayoutPayload`, `layoutTimestamp` | `DecodePayload`, `Timestamp` |
| `layoutVersion`, `layoutKindLeaf`, `layoutAxisHorizontal`/`Vertical`, `layoutEnd` | `Version`, `KindLeaf`, `AxisHorizontal`/`AxisVertical`, `End` |
| `errLayoutSlotNotFound`, `errLayoutBranchNotFound` | `ErrSlotNotFound`, `ErrBranchNotFound` |
| methods `encode`, `validate`, `leafSlotIDs`, `appendPane`, `movePane`, `removePane`, `reorderPane`, `replacePane`, `setRatio`, `slot`, `slotHolding`, `splitSlot`, `splitSlotWithPane` | same names, capitalised |

**Tests:** the 4 `layoutTest*` helpers are copied into a new root `layout_helpers_test.go`.

**Verify:** `V(.)`. **Size:** 3 files (1.3k lines), about 160 reference edits.

## Commit 4 — `refactor(terminal): extract vt`

**Moves:**

| From | To |
|---|---|
| `ghostty.go` (+ `errSnapshotTooLarge` from `event_writer.go`) | `internal/vt/ghostty.go` |
| `appearance.go`, `image_png.go` | `internal/vt/appearance.go`, `internal/vt/image_png.go` |
| `context.go` (`terminalContext`, `(*emulator).context`, `(*emulator).imagePlacements`; all the C calls are in lines 32–88) | `internal/vt/context.go` |
| `(*terminal).contextEvent`, `(*server).observeContext` | new root `terminal_context.go`, without `import "C"` |

**Tests:**
- Move to vt: `continuation_test.go`, `image_replay_test.go`, `queries_test.go`, `snapshot_regression_test.go`,
  `vt_upgrade_test.go` (tag kept).
- `ghostty_test.go` moves to vt, except `TestRemoteOwnerResizeReplay`, which stays in a new root
  `remote_owner_resize_test.go` because it uses `terminal`, `viewer` and `event`.
- `appearance_test.go` moves to vt with paths `../../testdata/appearance/appearance.json`, except
  `TestConfigureUpdatesAttachedCursorWithoutReplacingProcess`, which goes to a new root
  `appearance_configure_test.go` (uses `connectTest`) with the copied `loadAppearance`.

**Exports:**

| Old | New |
|---|---|
| `emulator`, `newEmulator`, `newEmulatorWithScrollback`, `defaultScrollbackLimit` | `Emulator`, `New`, `NewWithScrollback`, `DefaultScrollbackLimit` |
| `appearance` (+ `.validate`) | `Appearance` (+ `.Validate`) |
| `terminalContext`, `errSnapshotTooLarge` | `Context`, `ErrSnapshotTooLarge` |
| methods `write`, `resize`, `snapshotWithLimit`, `titleReport`, `pwdReport`, `cursorSequence`, `close`, `configureTerminfo`, `applyAppearance`, `context` | `Write`, `Resize`, `SnapshotWithLimit`, `TitleReport`, `PWDReport`, `CursorSequence`, `Close`, `ConfigureTerminfo`, `ApplyAppearance`, `Context` |
| (tests only) `activeText`, `cursorPosition`, `snapshot`, `visibleText` | `ActiveText`, `CursorPosition`, `Snapshot`, `VisibleText` (for `wrapped_zsh_resize`, `multi_terminal`, the tmux tests, `remote_owner_resize`) |

**Verify:** `V(./internal/vt)`. **Size:** 9 files (about 1.4k lines), about 75 reference edits.

## Commit 5 — `refactor(terminal): extract linktarget and ports`

**Moves:**
- `link_target.go` + `contained` (from `host_session_pane_create.go:428`) → `internal/linktarget/linktarget.go`
- `link_target_test.go` → `internal/linktarget/linktarget_test.go`, except `TestResolveLinkPath`, which uses
  server's `validRemotePath` and stays in a new root `link_resolve_test.go`
- `host_ports.go` → `internal/ports/ports.go`; `host_ports_test.go` → `internal/ports/ports_test.go`

**Exports:**
- linktarget: `Parse`, `ResolvePath`, `Root`, `Escaped`, `LocalEscape`, `Contained`
- ports: `Scan`

**Verify:** `V(./internal/vt)`. **Size:** 4 files (about 480 lines), about 12 edits.

## Commit 6 — `refactor(terminal): extract sshprofile`

**Moves** (`ssh_` / `ssh_profile_` prefix dropped, all into `internal/sshprofile/`):

| From | To |
|---|---|
| `ssh_argv.go`, `ssh_connection_command.go` | `argv.go`, `connection_command.go` |
| `ssh_import.go`, `ssh_import_candidate.go`, `ssh_import_files.go`, `ssh_import_parse.go` | `import.go`, `import_candidate.go`, `import_files.go`, `import_parse.go` |
| `ssh_profile.go`, `ssh_profile_children.go`, `ssh_profile_fingerprint.go`, `ssh_profile_mutations.go`, `ssh_profile_recovery.go`, `ssh_profile_recovery_operations.go`, `ssh_profile_recovery_values.go`, `ssh_profile_rows.go`, `ssh_profile_store.go`, `ssh_profile_validation.go`, `ssh_profile_write.go` | `profile.go`, `children.go`, `fingerprint.go`, `mutations.go`, `recovery.go`, `recovery_operations.go`, `recovery_values.go`, `rows.go`, `store.go`, `validation.go`, `write.go` |

That is 17 files, 2.8k lines.

**Tests:**
- `ssh_argv_test.go`, `ssh_import_test.go`, `ssh_profile_fingerprint_test.go`, `ssh_profile_mutations_test.go`,
  `ssh_profile_recovery_test.go`, `ssh_profile_store_test.go` → `sshprofile/*_test.go`. Add one
  `_ "github.com/mattn/go-sqlite3"` import (finding 13).
- `TestSSHSlaveAndOwnerEnvironmentCannotUseViewerLaunchSettings` (from `ssh_connection_test.go`) →
  `sshprofile/connection_command_test.go`.
- `nativeSSHDatabase` is copied into the root `host_ssh_import_test.go`.

**Exports:**

| Old | New |
|---|---|
| `sshProfile`, `sshProfileOptions`, `sshIdentityFile`, `sshCredentialID`, `sshCredentialLink` | `Profile`, `Options`, `IdentityFile`, `CredentialID`, `CredentialLink` |
| `sshProfileDraft` (+ `.profile`; its embedded `sshProfileOptions` becomes `Options`) | `Draft` (+ `.Profile()`) |
| `sshProfileMutation`, `sshProfileMutationResult` (`nameChanged` field) | `Mutation`, `MutationResult` (`NameChanged`) |
| `sshProfileReadResult`, `sshProfileProjection`, `sshRow` (+ `.text`) | `ReadResult`, `Projection`, `Row` (+ `.Text`) |
| `sshRecoveryRequest`, `sshImportPreview` | `RecoveryRequest`, `ImportPreview` |
| `listSSHProfiles`, `readSSHProfile`, `writeSSHProfile`, `mutateSSHProfile`, `decodeSSHProfile`, `validateSSHProfile`, `validateSSHAddress`, `readSSHRows` | `List`, `Read`, `Write`, `Mutate`, `Decode`, `Validate`, `ValidateAddress`, `ReadRows` |
| `readSSHRecovery`, `mutateSSHRecovery`, `readSSHRecoveryCandidate`, `previewSSHImport`, `exactSSHProfileFingerprint` | `ReadRecovery`, `MutateRecovery`, `ReadRecoveryCandidate`, `PreviewImport`, `ExactFingerprint` |
| `sshProfileArguments`, `appendSSHKnownHosts`, `appendSSHProfileDestination`, `appendSSHProfileOption` | `Arguments`, `AppendKnownHosts`, `AppendDestination`, `AppendOption` |
| `sshBoundedText`, `sshFinite`, `foundationEpochOffset` | `BoundedText`, `Finite`, `FoundationEpochOffset` |
| `sshMasterCheckArguments`, `sshOwnerCommand`, `sshOwnerEnvironment`, `sshShellCommand`, `sshSlaveArguments` | `MasterCheckArguments`, `OwnerCommand`, `OwnerEnvironment`, `ShellCommand`, `SlaveArguments` |
| (tests only) `sshEnvironmentAssignment`, `sshOwnerScript`, `sshShellQuote` | `EnvironmentAssignment`, `OwnerScript`, `ShellQuote` |

Key the 6 `CredentialID{…}` literals.

**Tooling:** `justfile:50`, the interop `go test` line: `-run '…' .` becomes `-p 1 -run '…' ./...`. Test
names are kept, so the regex still matches.

**Verify:** `V(./internal/vt)`. **Size:** 24 files (about 3.4k lines), about 360 edits.

## Commit 7 — `refactor(terminal): extract storage`

**Moves:**
- `host_storage.go` → `internal/storage/storage.go`
- `host_storage_adoption.go` → `adoption.go`
- `host_storage_migrate.go` → `migrate.go`
- `host_storage_probe_sqlite.go` → `probe_sqlite.go`
- `host_schema_v12.go` → `schema_v12.go`

**Production changes:**

```go
// storage: BusyTimeout replaces busyTimeout (option, read in WithDatabase).
func (s *Store) SetStartupError(err error) { s.readinessMu.Lock(); s.startupError = err; s.readinessMu.Unlock() }
func (s *Store) Path() string          { return s.databasePath } // unguarded, as the existing readers are
func (s *Store) Generation() string    { return s.generation }
func (s *Store) Recovered() bool       { return s.recovered }
func ErrorCode(err error) string { /* activityErrorCode minus errActivityTooLarge: FailureCode, Canceled→"cancelled", DeadlineExceeded→"timeout", default "storage_unavailable" */ }
```

- `activityErrorCode` (still in main) becomes `if errors.Is(err, errActivityTooLarge) {…}; return storage.ErrorCode(err)`.
- `githubMutationError` and `host_storage_status.go:84` call `storage.ErrorCode`.
- The 9 `*hostStorage` methods in `host_github_journal.go:278-455` become package functions in main that take
  `s *storage.Store` (`checkpointGitHubMutation(ctx, s, …)` and so on). They only call `withDatabase`, now
  `WithDatabase`.
- Setter call sites: `host_services.go:122`, `host_storage_status.go:110`.
- Reads of `startupError` (`host_storage_status.go:99,117`) become `StartupFailure()`.

**Exports:** `Store`, `New`, `Open`, `SchemaVersion`, `ErrUnavailable`, `ErrBusy`, `ErrSchemaTooOld`,
`ErrSchemaTooNew`, `FailureCode`, `ErrorCode`, `SQLiteBusy`, `StartupFailure`, `PublishStartup`, `WithDatabase`,
`SetStartupError`, `Path`, `Generation`, `Recovered`, `BusyTimeout`. For tests only: `OpenDatabase` (from
`openHostDatabase`).

**Tests:**
- Move: `host_storage_v14_test.go` → `storage/v14_test.go` (with a copied `readStartupFile`);
  `host_storage_v15_test.go` → `storage/v15_test.go`.
- From `host_storage_test.go`, move `storageFixture`, `TestStorageCreatesRollbackJournalOwnerOnly` and
  `assertStorageFileOwnerOnly` to `storage/storage_test.go`. `TestStorageNativeSchemaInterop` (uses
  `nativeSSHHost`) stays, with the server `storageFixture` copy.
- From `host_storage_startup_test.go`, `TestHostStorageFreshCreateAdoptsDatabaseThatAppearedBeforePublish`
  (uses `beforeCreatePublish`, `start`) → `storage/startup_test.go`.
- Stay in server: `host_storage_adoption_test.go`, `host_storage_hot_journal_test.go`,
  `host_storage_retry_test.go`, and the rest of `host_storage_startup_test.go` (finding 4a).
- `&hostStorage{startupError: X}` in tests becomes `s := &storage.Store{}; s.SetStartupError(X)`.

**Verify:** `V(./internal/vt)`, plus `just terminal-server-interop-test` (the storage probe is cgo against the
go-sqlite3 symbols).

**Size:** 9 files (about 1.5k lines), about 160 edits plus about 40 lines of new code.

## Commit 8 — `refactor(terminal): extract activity`

**Moves:**
- `host_activity.go` → `internal/activity/activity.go`
- `host_activity_display.go` → `display.go`, minus `(*hostServices).recordSSHProfileMutation`, which goes to
  the root `host_ssh_profiles.go`, its only caller (`:35`)
- `host_activity_owner.go` → `owner.go`
- `host_activity_retry.go` → `retry.go`
- `host_activity_store.go` → `store.go`
- `ownerEventID` and `ownerEvent` (`host_owner_events.go:25-46`) → `owner_event.go`
- `terminalNotificationEvent` and `(*hostActivity).acknowledgeTerminalNotifications` (`terminal_notification.go`)
  → `terminal_notification.go`

**Production changes:**

```go
// activity: NotificationCommitted func() and RetryBaseDelay time.Duration become exported fields.
func (a *Log) AdoptStorage(ctx context.Context, current, opened *storage.Store) {
	a.mu.Lock() // events queued during startup flush before the next producer writes
	defer a.mu.Unlock()
	if err := a.repairStorage(ctx, opened); err != nil {
		a.recordFailure(err)
		opened.SetStartupError(storage.ErrUnavailable)
	}
	current.PublishStartup(opened)
}
```

`retryStorage` becomes:

```go
opened := storage.Open(store.Path())
if opened.StartupFailure() != nil { store.PublishStartup(opened); return }
h.activity.AdoptStorage(ctx, store, opened)
if opened.StartupFailure() == nil { … }
```

The lock order and the publish point are the same as today.

**Exports:**

| Old | New |
|---|---|
| `hostActivity`, `newHostActivity` | `Log`, `New` |
| `hostActivityEvent`, `hostActivityContext`, `hostActivityHealth` | `Event`, `Context`, `Health` |
| `activityText`, `activityTimestamp`, `boundedActivityDisplayText`, `gitActivityOperation` | `Text`, `Timestamp`, `BoundedDisplayText`, `GitOperation` |
| `ownerEvent`, `ownerEventID`, `sanitizeHostActivityEvent`, `terminalNotificationEvent` | `OwnerEvent`, `OwnerEventID`, `Sanitize`, `TerminalNotificationEvent` |
| methods `execute`, `executeOwnerWrite`, `health`, `write`, `storageReady`, `acknowledgeTerminalNotifications` | `Execute`, `ExecuteOwnerWrite`, `Health`, `Write`, `StorageReady`, `AcknowledgeTerminalNotifications` |
| (new) | `AdoptStorage` |
| (tests only) `hostActivityPage`, `hostActivityRecord`, `errActivityConflict` | `Page`, `Record`, `ErrConflict` |

**Tests:**
- `host_activity_test.go` → `activity/activity_test.go`, with the `storageFixture` copy.
- `host_activity_display_test.go`: `TestActivityDisplayPersistsEveryOwnerFamily` and
  `TestGitActivityLabelsNeverCopyArguments` → `activity/display_test.go`; the other 3 stay.
- `host_activity_recovery_test.go`: `TestActivityRetryBurst…` and `TestActivityConflictingPendingRow…` →
  `activity/recovery_test.go`. `TestOwnerActivityRecoversAfterSQLiteWriterTimeout` stays and sets
  `h.storage.BusyTimeout` and `h.activity.RetryBaseDelay`.
- Root gets the `activityFixture`, `activityEvent` and `activityRead` copies. The copy returns
  `(*activity.Log, *storage.Store, hostapi.Identity)`, so `ownerActivityHost` and
  `host_activity_owner_test.go:14,107` stop reading `a.identity` and `a.storage`.

**Verify:** `V(./internal/vt)`. **Size:** 10 files (about 1.7k lines), about 340 edits plus about 25 new lines.

## Commit 9 — `refactor(terminal): extract trace`

**Moves:** `host_trace.go` → `internal/trace/trace.go`; `host_trace_test.go` → `internal/trace/trace_test.go`.

**Exports:** `Trace`, `New`, `Record`, `Append`, `FailureCount`, `OwnerEvent`, `ServiceFailure`, plus a new
`Path()` for `host_files.go:171`.

**Verify:** `V(./internal/vt)`. **Size:** 2 files (244 lines), about 40 edits.

## Commit 10 — `refactor(terminal): extract files and git`

**Moves, files:**
- From `host_files.go`, move `fileSearchPages`, `fileSearchPageSet`, `resolveCode`, `fileTreeWatchExclusions`
  and `storeFilePages` to a new `internal/files/files.go`. `executeFiles` stays in `host_files.go`.
- `host_files_watch_darwin.go` → `internal/files/watch_darwin.go`.

**Moves, git:**
- `host_git.go` → `internal/git/git.go`, plus `acquireGitHubWorkflowLease` from `host_github_mutation.go:427`.
- `host_git_command.go` → `command.go`, plus `gitOwnerMutation` from `host_owner_events.go:152`.
- `host_git_watch.go` → `watch.go`.

**Production changes:**

```go
// files: the block that host_files.go:126-137 runs for files.page
func Page(token, root string, page int, owner hostapi.Identity) (json.RawMessage, string)
// git
func NewRemote(e Executor) *Service // leaseIdle: gitLeaseIdle, retainActiveLeases: true, empty maps; ssh_helpers.go:352 uses it
func (g *Service) Counts() (jobs, leases, bytes int) // takes mu; for tests
```

`RecordOwnerEvent`, `ActivityScope`, `ActivityContext`, `Executor` (from `service`) and `ReceiptTTL` (from
`receiptTTL`, an option like `BusyTimeout`) become exported fields.

**Exports:**
- files: `StorePages`, `Page`, `ResolveCode`, `TreeWatchExclusions`, `Wait` (used by git), `WaitTarget`.
- git: `Service`, `New`, `NewRemote`, `Executor`, `Request`, `OpaqueToken`, `Execute`, `AcquireWorkflowLease`,
  plus the 4 fields above.
- git, for tests only: `ReceiptTTL` and `Counts()`. These serve `host_git_expiry_test.go:28,57-59` and
  `ssh_git_test.go:152,250`.

**Tests:**
- Move: `host_files_expiry_test.go` → `files/expiry_test.go`; `TestHostFilesWatchReplaysBetweenConnections` →
  `files/watch_test.go`.
- Move: `host_git_test.go`, `host_git_capacity_test.go`, `host_git_input_expiry_test.go` → `git/`.
- `host_git_activity_test.go` (2 tests) and the 3 lease-injecting tests from `host_owner_events_test.go`
  (`TestOwnerGitAcceptedAndFinal…`, `TestOwnerSSHGitDispatched…`, `TestOwnerGitHubHTTPStatus…`) →
  `git/owner_events_test.go`. Their only server dependency is `ownerActivityHost`. It is replaced by a git-side
  recorder that copies `recordOwnerEvent`'s two calls (`log.Write`, then `tr.OwnerEvent`). `ownerGitExecutor`
  and `ownerSecret` are copied with them.
- `host_git_expiry_test.go` stays (it uses `sshGitFixture`).
- Root gets the 4 `git*` helper copies.

**Verify:** `V(./internal/vt)`. **Size:** 11 files (about 1.9k lines), about 220 edits plus about 30 new lines.

## Commit 11 — `refactor(terminal): extract exchange`

**Moves:** `host_exchange.go` → `internal/exchange/exchange.go`.

**Exports:**
- `Exchanges`, `New`, `Lifetime`, `Execute`.
- For tests only: `ChunkSize`, `Receipt`, `Request`, `Len()` and `Clear()`. These replace `h.sessions.entries`
  and `.remove` at `host_session_test.go:269-271` and `snippets.mu` / `.remove` at `host_snippets_test.go:159`.

**Tests:** no test files move.

**Verify:** `V(./internal/vt)`. **Size:** 1 file (236 lines), about 50 edits.

## Commit 12 — `refactor(terminal): extract github behind a service`

**Moves** (all `host_github_*.go` → `internal/github/`): `cleanup.go`, `journal.go`, `mutation.go`,
`pause_debug.go`, `pause_release.go`, `read.go`, `recovery.go`, `worker.go`.

**Production change, the only real refactor:**

```go
type Service struct {
	storage    *storage.Store
	git        *git.Service
	trace      *trace.Trace
	invalidate func()
	runners    sync.Map // was hostServices.githubRunners
}
func NewService(s *storage.Store, g *git.Service, t *trace.Trace, invalidate func()) *Service
func (s *Service) Mutator() Mutator                                          // was githubMutator; nil if git/storage nil
func (s *Service) Execute(ctx context.Context, method string, p json.RawMessage) (any, string) // executeGitHubMutation
func (s *Service) RecoverAtStartup()                                         // recoverGitHubMutationsAtStartup
func ReaderFor(g *git.Service) Reader                                        // githubReader; nil-safe
```

- The other 6 hostServices methods become unexported `Service` methods: `githubStatus`, `beginGitHubMutation`,
  `scheduleGitHubRecovery`, `openOriginalGitHubCheckout`, `runGitHubWorker`, `applyGitHubMutation`.
- `githubMutationWorker.host` becomes `service *Service`. `w.host.storage`, `.git`,
  `.invalidate(hostDomainGitHub)` and `.openOriginalGitHubCheckout` become `w.service.…` /
  `w.service.invalidate()`.
- In server:
  - `hostServices` gets `github *github.Service` and loses `githubRunners`.
  - `newHostServices` builds it after `trace`/`git` with `func() { h.invalidate(hostapi.DomainGitHub) }`, then
    calls `RecoverAtStartup()`.
  - `retryStorage` calls `h.github.RecoverAtStartup()` behind a nil guard.
  - Nil-safe wrappers `h.githubMutator()` and `h.githubExecute()` (returns `"unavailable"` when nil) keep
    `host_services.go:225-229,283-285,483` unchanged in behaviour.

**Exports:**
- `Service`, `NewService`, `Mutator`, `Reader`, `ReaderFor`, `MutationMethods`, `ReadMethods`.
- For server tests only (31 names):
  - wire types: `Scope`, `Input`, `CloseInput`, `CreateInput`, `CreatePublish`, `CreateMetadata`, `MergeInput`,
    `Ref`, `Status`, `Intent`, `Cleanup`, `CleanupIssue`, `Request`, `Phase`;
  - phase constants: `Admitted`, `PublishDispatch`, `Dispatch`, `MetadataDispatch`, `CleanupPending`;
  - cleanup steps: `SwitchedBranch`, `DeletedLocal`, `DeletedRemote`, `AllCleanup`;
  - journal functions: `Begin`, `Advance`, `Receipt`, `Unfinished`.
- Key 25 literals (`Scope` ×11, `Ref` ×12, `CreatePublish` ×2).

**Tests:**
- Move: `host_github_journal_test.go` → `github/journal_test.go` (with the `storageFixture` copy);
  `host_github_pause_release_test.go` → `github/pause_release_test.go`.
- `TestGitHubClosePersistsAfterPauseCancellation` → `github/pause_debug_test.go` (`ibudo_debug`): seed with
  `beginMutation`/`advanceMutation` on a `storageFixture`, then call
  `worker{service: &Service{storage: s, invalidate: func(){}}, record: row}.completeGitHubClose(ctx, 7)`.
- Stay with setup edits:
  - `host_github_worker_test.go`: `host()` adds `h.github = github.NewService(h.storage, h.git, nil, …)` after
    `h.git.Executor = service`, and the `seed` helper uses `github.Begin`/`Advance`.
  - `host_github_mutation_test.go:16`: rebuild `h.github` after `h.git = g`.
  - `host_github_effects_test.go:606-611`: `h.storage.SetStartupError(storage.ErrUnavailable)`, then
    `SetStartupError(nil)`.
  - `host_github_effects_test.go:109,349,429,437`: `Path()`, `storage.OpenDatabase`, `github.Unfinished`.
  - The rest of `host_github_pause_debug_test.go` uses `github.Receipt`.
  - `host_github_read_test.go`, `host_github_review_test.go`: no change.

**Verify:** `V(./internal/vt)`, plus `go test -tags ibudo_debug -race -count=1 ./internal/github ./` (the debug
pause tests only build with that tag).

**Size:** 11 files (about 2.1k lines), about 90 lines of real refactor plus about 320 test reference edits.

## Commit 13 — `refactor(terminal): extract remoteservers`

**Moves** (all into `internal/remoteservers/`):
- `remote_server_color.go` → `color.go`, `remote_server_name.go` → `name.go`, `remote_server_probe.go` →
  `probe.go`, `remote_server_process.go` → `process.go`, `remote_server_ssh.go` → `ssh.go`, `remote_servers.go`
  → `remoteservers.go`, `remote_servers_file.go` → `file.go`
- Tests: `remote_server_color_test.go`, `remote_server_probe_test.go`, `remote_server_ssh_test.go` →
  `color_test.go`, `probe_test.go`, `ssh_test.go`

**Exports:**

| Old | New |
|---|---|
| `remoteServers`, `newRemoteServers` | `Registry`, `New` |
| `remoteServerRow`, `remoteServerVersion`, `remoteServerLink`, `remoteServerFailure` (fields `Code`, `Phase`) | `Row`, `Version`, `Link`, `Failure` |
| `savedRemoteServer` | `SavedServer` |
| `remoteServerNameLimit`, `remoteServerPalette`, `remoteServerSocketRelative`, `validRemoteServerColor`, `connectRemoteSSH` | `NameLimit`, `Palette`, `SocketRelative`, `ValidColor`, `Connect` |
| methods `add`, `close`, `list`, `remove`, `rename`, `retry`, `setColor`, `setEnabled` | `Add`, `Close`, `List`, `Remove`, `Rename`, `Retry`, `SetColor`, `SetEnabled` |
| (tests only) `defaultRemoteServerSocket`, `loadRemoteServers`, `saveRemoteServers`, `remoteServerProbe` | `DefaultSocket`, `Load`, `Save`, `Probe` |
| (tests only) `Link` fields `close`/`exited`/`info`/`socketPath` | `Close`/`Exited`/`Info`/`SocketPath` |
| (tests only) registry `path` | `Path()` |

Key the `Version{…}` literal at `host_remote_servers.go:83`.

**Tests:**
- `remote_servers_test.go`: `TestRemoteServersFileRoundTrip`, `TestRemoteServersTurnOffAfterReconnectBudget`
  and the `testRemote*` constants → `remoteservers/remoteservers_test.go`. `remoteReconnectBudget` stays
  unexported (finding 3).
- 4 tests stay in root (`HostService`, `VersionMismatch…`, `ToggleEnabled`, `RapidToggle…`). A new root
  `remote_servers_fixture_test.go` holds the copied SSH fixture (finding 4b).

**Verify:** `V(./internal/vt)`. The list gains exactly one `TestRemoteSSHListenerFixture` line.

**Size:** 12 files (about 2.4k lines), about 110 edits plus about 95 lines copied.

## Commit 14 — `refactor(terminal): move the runtime to internal/server and main to cmd`

**Moves:**
- All remaining root `.go` files, including `host_peer_other.go`, about 74 non-test and about 95 test files:
  `git mv` to `internal/server/` under the same names, with `package server`.
- In `main.go`, `func main()` becomes `func Main()`.
- New `cmd/terminal-server/main.go`:
  `package main; import "ibudo-terminal-server/internal/server"; func main() { server.Main() }`.
- `shutdown_test.go:35,48`: `main()` becomes `Main()`.

**Relative-path fixes** (cwd becomes `internal/server`):

| Change | Sites |
|---|---|
| `"../Ibudo/…"` → `"../../../Ibudo/…"` | `host_session_link_open_ssh_test.go:26`, `ssh_connection_test.go:242`, `ssh_copy_test.go:18,171,179`, `ssh_helper_recovery_test.go:25`, `ssh_git_test.go:94`, `ssh_tmux_notification_test.go:28`, `ssh_upload_test.go:19`, `wrapped_zsh_resize_test.go:26` |
| `filepath.Join("..","Ibudo",…)` → three `".."` | `launch_test.go:328` |
| `"../.build/…"` → `"../../../.build/…"` | `host_tool_launch_test.go:18` |
| `"testdata/…"` → `"../../testdata/…"` | `host_composer_test.go:180`, `host_session_diff_open_test.go:24`, `appearance_configure_test.go`, `multi_terminal_test.go:300,313` |

Regeneration comments that give `go test … .` become `./internal/server`. The `$PWD/testdata` values are still
right when run from `TerminalServer/`.

**Tooling:**
- `scripts/build-terminal-server.sh`: both `go build` lines go from `.` to `./cmd/terminal-server`;
  `-X main.buildID=` becomes `-X ibudo-terminal-server/internal/server.buildID=`.
- `justfile:53`: `go test -c -o "$dir/owner-fixture" .` becomes `./internal/server`.
- `IbudoTests/TestSupport/SSHCredentialOwnerFixture.swift:98`: `"."` becomes `"./internal/server"`. The
  freshness check already walks the tree recursively.
- Swift comments:
  - `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/LayoutFixtureExportSwiftPMTests.swift:6` →
    `TerminalServer/internal/layout/model.go`
  - `SwiftPMTests/IbudoServicesSwiftPMTests/ServerComposerServiceTests.swift:7,75` →
    `TerminalServer/internal/server/host_composer{_test,}.go`
  - `SwiftPMTests/IbudoServicesSwiftPMTests/ServerSessionStreamFixtureTests.swift:8` →
    `TerminalServer/internal/server/host_session_stream_fixture_test.go`
- Historical `docs/` reports are left as they are.

**Exports:** `server.Main` only.

**Verify:** `V(./internal/vt)`, plus:

```sh
fp=$(cat .build/terminal-server/terminal-server.fingerprint)
for b in terminal-server terminal-server-debug; do strings -a .build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/$b | grep -qx "$fp" || echo "MISSING buildID in $b"; done
```

Then the end-of-PR checks: `just terminal-server-interop-test`, `just terminal-server-verify-startup`,
`just fresh-mac-test`, and an IbudoDebug launch where the restart offer appears once, is accepted, and a session
restores.

**Size:** about 170 renames, about 30 lines of real edits.

---

## Test-only exports

Production files export these names for tests only. This list is closed.

| Package | Names | Reason |
|---|---|---|
| hostapi | `RequestLimit` | `fixtureBeginViaExchange` and credential tests |
| vt | `ActiveText`, `CursorPosition`, `Snapshot`, `VisibleText` | runtime tests read the screen |
| sshprofile | `EnvironmentAssignment`, `OwnerScript`, `ShellQuote` | |
| storage | `OpenDatabase` | |
| activity | `Page`, `Record`, `ErrConflict` | |
| git | `ReceiptTTL` (option, like `BusyTimeout`), `Counts()` | |
| exchange | `ChunkSize`, `Receipt`, `Request`, `Len()`, `Clear()` | |
| github | the 31 names in commit 12 | wire types, phases, journal functions; GitHub tests drive `h.execute` for peer authorisation, so they stay in server |
| remoteservers | `DefaultSocket`, `Load`, `Save`, `Probe`, `Link.Close`/`Exited`/`Info`/`SocketPath`, `Registry.Path()` | |

## Riskiest steps and stop conditions

1. **Commit 12** (runner map, recovery order, invalidation). Stop if any GitHub test needs a changed
   **assertion** rather than setup, or if `-race` reports anything new in `github` or server.
2. **Commit 14.** Stop if the buildID string is missing from either binary, the SKIP list differs, or two
   packages' tests interfere under parallel `go test ./...`. Report rather than add `-p 1` to
   `terminal-server-test`, because that would undo the caching benefit.
3. **Commit 8** (lock moved into `AdoptStorage`). Stop if `host_storage_retry_test` or the activity recovery
   tests change behaviour.
4. **Any commit.** Stop and report if a test needs a lock, map, timer or any name outside §Test-only exports.
   Also stop for a test rename, a test-list difference other than the expected one, a JSON tag or wire-fixture
   difference, or a package-level variable a test overrides landing in another package. Known variables are
   checked: `changesWaitTimeout`, `recoverHandlerPanics`, `hangupGrace`, `defaultHangupGrace` and
   `newSessionID` stay in server; `fileSearchPages` moves with its test; `remoteReconnectBudget` moves with its
   test.
5. Local variables named `storage`, `git`, `trace`, `layout` and so on will shadow the new packages (for
   example `host_activity_test.go:234`, `host_storage_status.go:89`). The compiler catches these; rename the
   local. This is not a reason to stop.

## Size summary

| Commit | Files moved | Real edits (≈ references or new lines) |
|---|---|---|
| 1 | 0 | 3 |
| 2 | 2 + 2 new | 1.1k renames, 29 keyed literals |
| 3 | 3 | 160 |
| 4 | 9 | 75 |
| 5 | 4 | 12 |
| 6 | 24 | 360 + 1 recipe line |
| 7 | 9 | 160 + 40 new |
| 8 | 10 | 340 + 25 new |
| 9 | 2 | 40 |
| 10 | 11 | 220 + 30 new |
| 11 | 1 | 50 |
| 12 | 11 | 90 refactor + 320 test |
| 13 | 12 | 110 + 95 copied |
| 14 | ~170 | 30 + 17 path sites + 4 tooling files |

"Real edits" counts declaration-level cross-package references from the analyzer, not changed lines. Expect
roughly the same number of changed lines.
