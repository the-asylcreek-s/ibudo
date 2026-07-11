# Ibudo ssh.06 Completion Evidence

Date: 2026-07-11

Task: `ssh.06` SSH Profile Store And OpenSSH Config Import

Design: `docs/specs/2026-07-11-ibudo-ssh-06-design.md`

Plan: `docs/plans/2026-07-11-ibudo-ssh-06.md`

Status: **Complete**

## Implemented Scope

- Added immutable, non-secret SSH profile contracts and a normalized SQLite
  profile schema registered as migration `007_ssh_profiles`.
- Added typed profile reads and transactional imported-candidate insertion with
  fresh UUIDs, stable ordering, typed invalid-row results, and no destination or
  provenance reconciliation.
- Added a bounded, source-preserving OpenSSH config importer with deterministic
  include traversal, whole-block classification, typed directive handling,
  executable-local-command warnings, source provenance, cancellation, resource
  limits, and privacy-safe diagnostics.
- Added the payload-free `ssh.import_openssh_config` action, current-main-window
  routing, file selection, preview state, selection and warning acknowledgement,
  transactional confirmation, cancellation, and bounded result presentation.
- Fixed command-palette availability after live verification showed that the
  keyboard route uses an AppKit numeric window ID while the View-menu route uses
  the canonical `main-window` ID. Both current single-window identifiers now
  expose the action; nil and named detached contexts remain unavailable.

## Boundary Held

- No profile browser, editor, create/edit/delete workflow, credentials, Keychain,
  trust, connection lifecycle, profile-backed pane launch, remote capability
  transport, export, synchronization, reconciliation, or deduplication.
- Automated verification used deterministic test databases. The user later
  completed a live IbudoDebug import; the resulting database was inspected
  read-only to verify the transactional records.
- No integration-test artifact was added. No SSH-import change exists in a
  window factory. The existing single-window app-shell route owns presentation.
- Visual and interaction verification remained user-owned and was explicitly
  accepted after the live import.

## Exit-Criteria Evidence Map

| # | Exit criterion | Evidence | State |
| --- | --- | --- | --- |
| 1 | Profiles use immutable UUIDs and persist complete non-secret structured fields. | `SSHProfileContracts.swift`; `SSHProfileMigration.swift`; `SSHProfileStoreSwiftPMTests` profile reopen, ordered-child, and typed-invalid-row coverage. | Automated evidence recorded |
| 2 | Import previews accepted, warned, and rejected complete Host blocks. | `OpenSSHConfigImporter.swift`; importer classification tests; `AppShellSSHImportTests.testPreviewDefaultsAcceptedOnWarnedOffAndRejectedNeverSelectable`. | Automated evidence recorded |
| 3 | Ordinary accepted blocks are selected by default. | `SSHImportModels.swift`; Core selection-contract tests; focused component preview-default test. | Automated evidence recorded |
| 4 | Accepted blocks can be deselected individually, including down to zero selection. | Core selection-contract test; focused component zero-selection and production zero-write tests. | Automated evidence recorded |
| 5 | Enabled LocalCommand blocks require explicit warned-candidate opt-in. | Importer warning test; Core warned-selection contract; focused component acknowledgement-copy and preview-default tests. | Automated evidence recorded |
| 6 | One unsupported or conflicting directive rejects the complete Host block. | Importer unsupported, duplicate, conflicting, malformed, expansion, global, and Match tests. | Automated evidence recorded |
| 7 | Every selected candidate creates a fresh profile, including repeated imports. | `SSHProfileStore.insertImportedCandidates`; storage fresh-ID, identical-provenance, and order tests. | Automated evidence recorded |
| 8 | Provenance remains informational and does not deduplicate or reconcile profiles. | Core duplicate-destination/provenance contract test; storage repeated-batch tests. | Automated evidence recorded |
| 9 | Source SSH config and included files remain byte-for-byte unchanged. | Importer include/failure byte-preservation tests and storage source-hash sentinel tests. | Automated evidence recorded |
| 10 | The selected batch commits transactionally or leaves the profile store unchanged. | Storage rollback, cancellation, zero-selection, existing-row sentinel, and production confirmation tests. | Automated evidence recorded |
| 11 | Profile metadata, credential references, source content, and executable command text are absent from diagnostics. | Core bounds/redaction tests; storage diagnostic sentinel tests; focused component aggregate-metadata tests; fresh trace sentinel scan. | Automated evidence recorded |
| 12 | The import modal appears in the intended current window. | User verified the current-window modal during a live import. | User signoff recorded |
| 13 | The chooser defaults to `~/.ssh/config` and supports a custom file. | User opened the chooser, cancelled it, reopened it, and selected the config for import. | User signoff recorded |
| 14 | Accepted, warned, and rejected preview content is readable. | User reviewed the live preview and confirmed the UI is fine. | User signoff recorded |
| 15 | The LocalCommand after-connection warning is clear. | Live preview displayed the acknowledgement and warning; user confirmed the UI is fine. | User signoff recorded |
| 16 | Selection, deselection, and zero-selection behavior feels correct. | User exercised the live selection/import flow and confirmed the UI is fine. | User signoff recorded |
| 17 | Explicit cancel and system dismissal behave correctly. | User cancelled the chooser and reopened the import flow successfully; user confirmed the UI is fine. | User signoff recorded |
| 18 | Confirmation feedback is clear and the flow feels responsive. | User completed a live import and confirmed the UI is fine. | User signoff recorded |

## Fresh Automated Verification

### SwiftPM

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoStorageSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
```

- Core passed: 257 tests in 28 suites.
- Storage passed: 100 tests in 15 suites.
- Commands passed: 383 tests in 30 suites.
- The focused `OpenSSHConfigImporterSwiftPMTests` selector passed all 54 tests
  after the strict wildcard-inheritance correction. The importer suite also
  passed within the subsequent full Services run.
- Services did **not** pass as a full suite: 227 tests in 19 suites completed,
  with the remaining nonzero result confined to the same unrelated Git resolver
  flakes. Their exact selectors passed independently:
  - `GitRepositoryResolverSwiftPMTests.commandRunnerScrubsGitCeilingDirectoriesBeforeRepositoryDiscovery`
  - `GitRepositoryResolverSwiftPMTests.initializedRepositoryResolvesCanonicalRootFromRootSubdirectoryAndFile`

The isolated passes are flake evidence; they do not convert the nonzero full
Services result into a green full suite. The user explicitly directed that
these unrelated failures remain out of scope for `ssh.06`, so no further triage
or fixes were performed.

### Xcode component tests

```sh
just focused-test IbudoComponentTests \
  'IbudoComponentTests/AppShellSSHImportTests'
just component-test
```

- Focused SSH import tests passed: 20 tests, zero failures.
- The full component suite did **not** pass: 1,081 tests ran, four were skipped,
  and 35 failures were reported across unrelated Files, navigation,
  session-restore, tmux, trace, and terminal suites. The command exited 65. The
  SSH-focused suite remained green. The user explicitly directed that these
  unrelated failures remain out of scope for `ssh.06`, so they are recorded
  honestly and deferred without claiming a green full component suite.

### Debug build and startup trace

```sh
just build-debug-app
```

The `IbudoDebug` build passed with `** BUILD SUCCEEDED **`. The freshly built
`~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app`
was launched without driving its UI. Its executable remained running and
`~/Library/Logs/IbudoDebug/runtime.trace.ndjson` advanced after launch. Fresh
records included session-write and terminal lifecycle/action infrastructure.
A bounded scan of the latest trace records found no `LocalCommand`,
`IdentityFile`, `HostName`, username, credential, private-key, or PEM sentinel.

Subsequent user-owned live verification exercised the import action through the
View-menu command palette, chooser cancellation and reopening, preview selection,
and confirmation. Runtime traces recorded two successful previews, one cancelled
preview, and one successful confirmation of ten selected profiles. The user
confirmed the UI is fine.

### Repository and artifact checks

```sh
git diff --check
git diff --name-only
git status --short
```

- `git diff --check` passed with no output.
- Migration `007_ssh_profiles` is registered in
  `DatabaseMigration.defaultMigrations`.
- `Package.swift` target-directory membership covers the new SwiftPM sources and
  tests without a manifest change.
- `project.yml` includes `AppShellSSHImportTests.swift` in component coverage and
  excludes it from integration coverage. Fresh project generation produced no
  tracked `project.pbxproj` diff.
- No SSH-import window-factory diff and no integration-test artifact are present.
- The generated debug app exists at the repository's shared DerivedData path.

## Database Evidence Boundary

Deterministic storage and focused component tests created disposable databases
and proved migration v7 registration, reopen round trips, candidate ordering,
fresh identities, typed invalid-row coexistence, transaction rollback,
cancellation, zero-selection behavior, source immutability, sentinel-row
preservation, and diagnostic privacy. After the user completed the live import,
read-only inspection of the IbudoDebug database confirmed ten unique revision-1
profiles inserted with one shared commit timestamp, matching created/updated
timestamps, nil last-success timestamps, and valid foreign-key integrity.

## Tracker Gate

`docs/specs/2026-06-02-ibudo-task-completion.md` marks `ssh.06` complete and links
the design, plan, and this completion record.

## Current Assessment

**COMPLETE.** SSH-specific automated evidence is green, the focused component
suite passes, the debug app builds and starts, live trace/database evidence
confirms cancellation, preview, and transactional import, and the user accepted
the UI. The unrelated broad-suite failures are recorded above and deferred by
explicit user direction; this document does not claim either broad suite passed.
