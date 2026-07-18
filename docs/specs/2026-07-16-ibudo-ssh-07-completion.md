# Ibudo ssh.07 Completion Evidence

Date: 2026-07-18

Task: `ssh.07` SSH Profiles Panel And Profile Editing

Design: `docs/specs/2026-07-16-ibudo-ssh-07-design.md`

Plan: `docs/plans/2026-07-16-ibudo-ssh-07.md`

Status: **Complete**

## Implemented Scope

- Replaced the SSH right-sidebar placeholder with an app-global profile panel backed
  by one shared runtime snapshot for the panel and Root Search.
- Added profile search, favorite and tag filters, selection, truthful launch-attempt
  recency, and all-workspace counts for the six locally provable SSH process states.
- Added structured create, edit, duplicate, delete, favorite, and bounded invalid-row
  recovery through typed actions and transactional `SSHProfileStore` mutations.
- Added migration 8 for nullable `lastLaunchAttemptAt` and recorded it only after an
  accepted profile-pane launch. The unprovable `lastSuccessfulConnectionAt` value
  remains inert.
- Added bounded, versioned profile-draft payloads, canonical decimal revisions,
  optimistic conflict handling, opaque recovery tokens, and exact-operation
  confirmation for enabled `LocalCommand` values and destructive actions.
- Added panel Connect through asynchronous action dispatch, retained Manual Connect
  and Import as their existing typed actions, and kept profile-backed Root Search
  entries on the shared fuzzy-search path with dispatch-time profile re-resolution.
- Added a separate structured editor sheet with required display name, address,
  username, and port fields; port defaults to 22. Advanced typed options preserve
  ordered identity and environment values.
- Added explicit loading, empty, no-results, refresh-failure, mutation-failure,
  invalid-profile, recovery, and confirmation presentation.

## Boundary Held

- `SSHProfileStore` remains the only profile writer. AppShell receives presentation
  models and action closures and does not read or write SQLite directly.
- System OpenSSH remains authoritative for trust, authentication, effective SSH
  configuration, terminal interaction, and protocol output.
- Ibudo does not label local process liveness as connected, authenticated, trusted,
  online, or remote-ready.
- Profile edits and deletion do not mutate immutable snapshots already held by live
  panes. Confirmed pane close removes the pane from the current aggregate rather than
  retaining synthetic connection history.
- Sidebar sizing remains owned by the shared right-sidebar host. SSH adds no
  feature-specific panel-width policy.
- No credential storage, Keychain behavior, secret insertion, askpass, known-host
  management, test connection, retry/reconnect, raw directives, export,
  reconciliation, or stale-import behavior was added.
- Manual SSH panes retain their existing native-config launch identity; profile panes
  retain the isolated profile launch identity established by `ssh.09`.

## Accepted Follow-up Corrections

The implementation was followed by focused corrections accepted during review and
manual UI iteration:

- malformed stored rows are byte-bounded before materialization, including action
  reads, and identity-less invalid rows remain safely representable;
- Core and Storage use consistent UTF-8 byte limits for profile fields;
- invalid deletion uses the registered typed delete action and store-issued token;
- unavailable and terminal failures remain visible while Retry is offered only for
  requests that can actually be replayed;
- recovery preserves safe source provenance;
- confirmation emissions are deduplicated, consumed confirmations cannot replay, and
  failed confirmed Delete or Duplicate operations retain the exact request while
  requiring fresh confirmation;
- profile palette discovery and panel Connect were restored through the shared action
  path, and the obsolete SSH-specific query policy was removed;
- the profile panel, filter row, row metadata, editor fields, advanced disclosure,
  and select layout were refined from direct manual feedback; and
- ordered array-option removal, including `SetEnv`, no longer mutates SwiftUI-bound
  collections during view reconciliation.

## Exit-Criteria Evidence Map

| Criterion | Evidence | State |
| --- | --- | --- |
| Valid and invalid SQLite-backed profiles replace the placeholder. | `SSHProfileRuntimeStore`; `SSHProfilesPanelModel`; runtime integration and publication suites. | Verified |
| Search and app-global favorite/tag filters use one bounded in-memory projection. | `SSHProfilesPanelContracts`; `SSHProfileRootSearchSource`; panel model and Root Search tests. | Verified |
| Recency and pane counts remain locally factual. | Migration 8, accepted-launch recorder, all-workspace pane projection, Core and runtime tests. | Verified |
| CRUD, favorite, import, connect, manual-connect, duplicate, delete, and recovery route through typed actions. | SSH action registry/handlers and runtime integration coverage. | Verified |
| Enabled executable commands and destructive operations require exact validated confirmation. | Draft codec, confirmation handlers, conflict-state and review tests. | Verified |
| Eligible invalid rows recover transactionally; unsafe or invalid-revision rows expose only bounded Delete/Re-import guidance. | Recovery codec/store, panel projection, and privacy acceptance coverage. | Verified |
| Profile changes do not rewrite existing pane snapshots. | Pane launch-identity and workspace-store SSH tests. | Verified |
| Root Search and the panel share current data while dispatch re-resolves the selected profile. | Shared runtime observers, profile Root Search source, and panel-connect integration tests. | Verified |
| Profile values, commands, tokens, and credentials remain absent from diagnostics and Activity Events. | Privacy sentinels, hosted privacy checks, and fresh runtime-trace inspection. | Verified |
| Shared-host sizing and prohibited protocol-state wording remain intact. | AppShell source contract, scope scans, tool-assisted rendering, and user-owned UI verification. | Verified |

## Recorded Verification

### Implementation verification

- The initial final evidence run passed 1,152 SwiftPM tests.
- SSH.07 runtime integration passed 27 tests at implementation handoff; runtime
  publication passed 9; privacy acceptance passed 3; hosted privacy passed 3; and
  mounted AppShell publication passed 1.
- A fresh `IbudoDebug` build succeeded. The inspected runtime-trace interval contained
  no sampled profile, draft, token, command, credential, private-key, or PEM values.
- Tool-assisted AppShell inspection exercised panel rendering, search and filters,
  favorite persistence, editor presentation, per-tab sidebar state, app-global
  filter state, live refresh, and shared-host sizing. Temporary acceptance data was
  restored and did not replace user-owned verification.

### Review and hardening verification

- The five-pass implementation review fixed confirmed bounds, recovery, failure,
  privacy, Unicode, and confirmation defects. The fifth pass found one final defect,
  which was fixed afterward; this record does not claim a sixth clean review pass.
- After the final review fix, the SSH profile SwiftPM selector passed 168 tests and
  the Commands suite passed 427 tests.
- Runtime integration passed 33 tests, publication passed 9, privacy passed 3,
  hosted AppShell publication passed, import regression coverage passed 24, and the
  debug build succeeded.

### Post-UI and merge verification

- `just format` completed after the final UI and crash corrections.
- `just focused-test IbudoComponentTests
  IbudoComponentTests/SSH07RuntimeIntegrationTests` passed 34 tests with zero
  failures after the final formatting pass.
- `just build` completed with `** BUILD SUCCEEDED **`.
- `git diff --check` passed before the implementation push.
- The repository-wide `file_length` audit still reports exactly the fixed nine-file
  pre-existing error-level baseline and no new error-level path:
  - `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  - `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
  - `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  - `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
  - `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
  - `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`
  - `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/GhosttyTerminalRuntimeSwiftPMTests.swift`
  - `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  - `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`

The lint command remains nonzero because of this recorded repository baseline. This
completion record does not represent the repository as globally lint-clean.

### User-owned manual UI verification

On 2026-07-18, after rebuilding and restarting the app and iterating directly on the
Profiles panel and editor, the user explicitly confirmed completion of their manual
UI verification and asked for that verification to be recorded here.

The manual pass supplied direct acceptance feedback for the final filter/search row,
profile-row metadata and Connect placement, editor field and advanced-option layout,
select presentation, and ordered option-removal behavior. This explicit signoff
closes the separate user-owned visual and interaction gate required by the design and
plan. Automated and tool-assisted rendering evidence remains supporting evidence and
is not presented as a substitute for the user's acceptance.

## Publication State

The shipped SSH.07 implementation and accepted follow-up corrections are present on
`main` through:

- `8e7f76d9` `feat(ssh): add profiles panel and editing`
- `a57c29a9` `fix(ssh): restore profile search and panel connect`
- `1702e49d` `refactor(search): remove ssh-specific query policy`
- `3ec1435c` `fix(ssh): refine profiles panel layout`
- `08f88d23` `fix(ssh): refine profile editor form`
- `5623b7dd` `fix(ssh): prevent profile option removal crashes`
- `c3469e97` `test(ssh): split runtime integration support`

Commit `c3469e97` is the current implementation tip on `origin/main` at closeout
preparation time.

## Tracker Gate

`docs/specs/2026-06-02-ibudo-task-completion.md` marks only `ssh.07` as `Complete`
and links the design, plan, and this completion record.

## Current Assessment

**COMPLETE.** The app-global Profiles panel, structured editing and recovery,
typed-action and exact-confirmation boundaries, shared runtime projection, truthful
recency and pane counts, diagnostic privacy, and OpenSSH ownership boundary are
implemented. Focused automated verification is green, the exact pre-existing
file-length baseline remains recorded without expansion, and the user has completed
the required manual UI verification.
