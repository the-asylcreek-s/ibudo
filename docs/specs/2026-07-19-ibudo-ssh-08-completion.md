# Ibudo ssh.08 Completion Evidence

Date: 2026-07-19

Task: `ssh.08` SSH Keychain Credential Store

Design: `docs/specs/2026-07-18-ibudo-ssh-08-design.md`

Plan: `docs/plans/2026-07-18-ibudo-ssh-08.md`

Status: **Complete**

## Implemented Scope

- Added optional Login password, Private-key passphrase, and Administrator password
  inputs to the existing SSH profile create/edit form.
- Added explicit Administrator reuse of the Login credential through **Use login
  password**, including one Keychain item referenced by two profile purposes.
- Added local-device-only generic-password Keychain items keyed by credential UUID,
  with synchronization disabled and
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with
  `.userPresence`.
- Added bounded SQLite credential metadata, typed profile-purpose links, transactional
  profile/link mutations, and restart-safe pending-deletion cleanup without storing
  secret values.
- Added Save-only credential creation, preservation, replacement, sharing, and cleanup.
  Editing never retrieves an existing secret; blank fields preserve configured values.
- Added purpose-specific credential deletion to the existing profile-row menu and
  exact unreferenced-item cleanup during profile deletion.
- Added a dedicated in-process credential-save authorization and coordination path so
  secret-bearing requests do not enter generic actions, Codable drafts, restoration,
  diagnostics, or persistence.
- Added an exact-item retrieval seam for later `ssh.10` and `ssh.11` insertion actions
  without adding insertion UI or terminal delivery to `ssh.08`.
- Added signed development entitlements and target-specific signing configuration for
  protected Keychain access in `Ibudo` and `IbudoDebug`.
- Added bounded credential diagnostics, production runtime publication, hosted privacy
  evidence, signed-host Keychain coverage, and focused Core, Commands, Services,
  Storage, AppShell, and runtime tests.

## Boundary Held

- Keychain owns secret bytes and release authorization. SQLite owns only bounded
  metadata, purpose links, and non-secret cleanup claims.
- Secrets remain absent from generic `ActionRequest` payloads, profile drafts,
  restoration, files, argv, environment, pasteboard writes, accessibility output,
  diagnostics, crash metadata, backups, and exports.
- System OpenSSH still owns trust, authentication negotiation, prompts, terminal
  interaction, and protocol output. No prompt detection, askpass, automatic delivery,
  automatic submission, or terminal-output classification was added.
- No credential library, picker, browser, label, link-management surface, orphan UI,
  cross-profile sharing workflow, or selectable protection policy was added.
- Profile duplication remains credential-free and performs no Keychain operation.
- Profile, form, panel, Root Search, and startup loading use SQLite state only and do
  not query Keychain or claim that an item is currently retrievable.
- Existing manual and profile-backed SSH launch identities, immutable pane snapshots,
  shared runtime projection, and Root Search routing remain unchanged.

## Accepted Follow-up Corrections

Implementation review and direct UI iteration produced the following accepted fixes:

- stale or failed SQLite commits now remap every commit-dependent purpose outcome,
  including link-only Administrator reuse;
- duplicate Keychain add failures discard only the new cleanup claim and never delete
  a pre-existing item;
- pending-deletion repair continues through its initial bounded snapshot, preserves
  referenced and failed claims, and avoids same-drain retries;
- committed partial outcomes rebase against the authoritative profile revision and
  retain only drafts that still require user action;
- failed credential operations remain visible and dismissible while successful
  operations produce no status or confirmation UI;
- confirmed credential deletion captures its exact action before dismissing the
  confirmation sheet, then reports UI only if the operation fails;
- the profile row and editor no longer display **Configured** or **Saved** labels;
- the credential heading and authentication hints were removed, credential fields
  were integrated into the main two-column form, and Administrator reuse aligns with
  its disabled input and unavailable pointer;
- a successful save closes the editor after the credential operation finishes while
  failures and partial outcomes keep it open; and
- late-save protection compares actual form and credential values rather than broad
  change notifications, so focus loss does not require a second Save while genuine
  newer edits remain protected.

## Exit-Criteria Evidence Map

| Criterion | Evidence | State |
| --- | --- | --- |
| Credentials are optional fields in the existing form and write only on Save. | `SSHCredentialProfileEditorView`; `SSHProfileEditorState`; editor and panel suites. | Verified |
| Blank edit preserves; entered text replaces without revealing stored values. | Credential form mutations, coordinator result mapping, signed-host and editor coverage. | Verified |
| Each independent purpose uses a local-device-only protected Keychain item. | `SSHCredentialKeychainStore`; Security-backed signed-host lifecycle evidence. | Verified |
| Administrator may reuse Login without duplicating the Keychain item. | Purpose-link contracts, coordinator sharing path, Storage and AppShell coverage. | Verified |
| SQLite contains metadata and purpose links but no secret values. | Migrations 9 and 10, `SSHCredentialStore`, database and privacy suites. | Verified |
| Purpose and profile deletion remove only exact unreferenced items. | Transactional deletion work, pending-deletion repair, coordinator and runtime tests. | Verified |
| Profile duplication performs no credential or Keychain operation. | Profile action handlers and SSH profile regression coverage. | Verified |
| Loading and presentation make no Keychain call or presence claim. | Production composition, panel/editor presentation, hosted privacy evidence. | Verified |
| Secrets stay outside generic, persisted, diagnostic, accessibility, and delivery surfaces. | Privacy source analyzer, sentinels, hosted acceptance, bounded diagnostics. | Verified |
| No insertion action, prompt detection, or terminal delivery is introduced. | Action registry and prohibited-surface scans; `ssh.10` and `ssh.11` remain separate. | Verified |

## Recorded Verification

### Implementation and review verification

- Initial implementation evidence recorded 205 focused SwiftPM tests, 15 editor
  tests, 18 panel tests, 6 runtime tests, 2 hosted production-composition tests, 4
  privacy tests, and 1 signed Keychain lifecycle test passing.
- The five-pass implementation review fixed confirmed credential lifecycle,
  authoritative-revision, retry, cleanup, and production-composition defects. The
  final correction followed the fifth pass, so this record does not claim a sixth
  clean blind-review pass.
- After review corrections, six credential SwiftPM suites passed 90 tests, live
  Component composition passed 8 tests, and the focused Unit editor/panel, hosted
  production-composition, and hosted privacy selectors passed.
- Policy and naming scans, repository checks, signed entitlement inspection, and
  secret-surface privacy checks passed during implementation and review.

### Final follow-up verification

- `just format` completed after the final save-dismissal correction.
- `swiftlint lint --no-cache --only-rule file_length` checked 772 Swift files and
  exited successfully with 18 warning-level findings and 0 serious findings.
- `just build-debug-app` completed with `** BUILD SUCCEEDED **` using the shared
  DerivedData path and the signed `IbudoDebug` target.
- `git diff --check` passed before completion-document preparation.
- No UI-only regression test was added during final interaction iteration, matching
  the user's explicit direction. Existing automated credential evidence and direct
  manual acceptance were used instead.

### User-owned manual UI and Keychain verification

On 2026-07-19, the user completed the interactive Keychain and UI pass on the signed
development app. The pass established working protected credential creation and
replacement, purpose-specific deletion, Administrator reuse presentation, error-only
feedback, the final form layout, disabled Administrator interaction, and one-click
successful save dismissal.

The user directly accepted the final behavior and then requested completion
documentation. This closes the user-owned visual, interaction, and protected-Keychain
gate. Automated accessibility, hosted privacy, and signed-host evidence remain
supporting evidence rather than substitutes for that acceptance.

## Publication State

The completed implementation and accepted follow-up corrections are present on
`feat/ssh-profile-credentials` through:

- `3db913e9` `feat(ssh): add profile credentials`
- `fb70081f` `build(signing): enable signed development apps`
- `3fabef86` `fix(ssh): complete confirmed credential deletion`
- `4cc0e75c` `fix(ssh): remove configured profile row label`
- `c5e330ac` `fix(ssh): streamline credential form feedback`
- `ce26ba29` `fix(ssh): close editor after credential save`

This completion record does not claim that the feature branch has been merged or
pushed.

## Tracker Gate

`docs/specs/2026-06-02-ibudo-task-completion.md` marks only `ssh.08` as `Complete`
and links the design, plan, and this completion record.

## Current Assessment

**COMPLETE.** Form-owned SSH credentials, fixed local-device-only Keychain
protection, typed SQLite purpose links, Save-only lifecycle coordination, exact
deletion and repair, Administrator reuse, diagnostic privacy, signed development
composition, error-only presentation, and successful-save dismissal are implemented.
Focused automated evidence is recorded, the required build and lint gates are green,
and the user-owned interactive Keychain and UI verification is complete.
