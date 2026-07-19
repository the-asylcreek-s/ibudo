# Ibudo SSH 08 Design

Date: 2026-07-18

## Brainstorm Result

`ssh.08` adds three optional credential inputs to the existing add/edit SSH profile
form:

- Login password
- Private-key passphrase
- Administrator password

Saving the form creates or updates the corresponding local-device-only macOS Keychain
items. Existing secrets are never loaded back into the form. On edit, a blank saved
field preserves its Keychain value; entering a new value replaces it when the profile
is saved.

There is no separate credential library, credential picker, or user-facing
create/edit/link/unlink workflow. Credential deletion is available from the existing
profile row's menu. Deleting a profile also deletes its associated Keychain items.

Profile duplication remains unchanged: it copies only the non-secret profile data
copied today. It never copies credential references, reads a Keychain item, or creates
a Keychain item.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `ssh.08` purpose,
  dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed-task routing.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` for Keychain,
  SQLite, backup, and UI ownership boundaries.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-design.md` for runtime-trace
  redaction and bounded diagnostics.
- ADR 34 for system OpenSSH protocol and terminal-interaction ownership.
- ADR 35 for Keychain-backed credential ownership and fixed protection.
- ADR 36 for later explicit, profile-scoped secret insertion.
- `docs/specs/2026-07-11-ibudo-ssh-06-design.md` for the existing non-secret profile
  and credential-reference seams.
- `docs/specs/2026-07-16-ibudo-ssh-07-design.md` for the current Profiles panel,
  editor, typed actions, invalid-row recovery, and duplication behavior.
- `docs/specs/2026-07-16-ibudo-ssh-09-design.md` for `.profile(...)` launch identity
  and OpenSSH lifecycle ownership.
- Current profile model, SQLite schema, store mutations, panel row menu, editor form,
  app composition, and tests.
- Apple Security documentation for generic-password items, the data-protection
  Keychain, local-device accessibility, synchronization, and user-presence access
  control.

## Decision

Keep credential management inside the current profile form and profile row menu.

Each populated credential field normally owns one Keychain item identified by an
immutable credential UUID. The Administrator password may instead select **Use login
password**, which makes both purposes reference the Login Keychain item.

Keychain owns secret bytes and release authorization. SQLite owns bounded non-secret
credential metadata and profile-purpose references. Secret-bearing form saves use a
dedicated in-process coordinator rather than generic action payloads.

This decision supersedes any earlier catalog, ADR, plan, or development-schema wording
that offered an unlocked policy or per-credential protection selection. There is exactly
one shipping protection construction and it cannot be selected or changed.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Direct fields with Keychain changes on Save | Selected | Matches the existing form, makes Cancel trustworthy, and avoids a second credential-management surface. |
| Direct fields that write while typing or on blur | Rejected | Makes Cancel misleading and can persist partially edited secrets. |
| Separate edit sheets or credential library | Rejected | Adds a workflow the user does not want and makes ordinary profile editing indirect. |
| `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with `.userPresence` for every credential | Selected | Removes policy choice while keeping Keychain as the release boundary. |
| User-selectable protection | Rejected | Adds unsafe policy variation and UI state that the product does not need. |

## Scope

Included:

- Add the three optional inputs to the existing add/edit profile form.
- Show **Configured** from SQLite metadata without calling Keychain.
- Preserve a saved value when its edit field remains blank.
- Create or replace a value only when the user enters a new value and saves.
- Protect every credential with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
  embedded in `SecAccessControl` with `.userPresence`.
- Allow Administrator password to reuse the Login credential.
- Add conditional credential-deletion actions to the existing profile row menu.
- Delete associated credentials when the profile is deleted.
- Keep profile duplication credential-free.
- Add the exact-item retrieval seam later consumed by `ssh.10` and `ssh.11`.
- Verify storage, form, deletion, privacy, and real signed-host Keychain behavior.

Excluded:

- A credential library, picker, browser, or management pane.
- User-facing credential UUIDs, reference counts, link/unlink actions, or orphan UI.
- Cross-profile credential sharing.
- Secret insertion into terminal panes.
- Prompt detection, terminal-output parsing, askpass, automatic delivery, or automatic
  submission.
- Changes to `.manual(...)` SSH panes or plain `ssh` commands in local terminals.
- Private-key content storage, agent management, certificates, or security keys.
- Credential sync, export, cloud/team sharing, or heuristic reassociation.
- Revealing or copying an existing stored secret.

## Completed-Task Routing

| Completed task | `ssh.08` use |
| --- | --- |
| `architecture-contracts.03` | Keep secrets in Keychain, metadata in SQLite, and writes behind typed stores/services rather than SwiftUI. |
| `storage-restore.01` | Add a numbered migration and typed metadata/reference store through the existing GRDB boundary. |
| `activity-diagnostics.02` | Record allowlisted outcomes only; never record identifiers, Keychain queries, profile metadata, or secrets. |
| `ssh.05` | Apply ADRs 35 and 36 as the credential and later insertion boundaries. |
| `ssh.06` | Evolve the existing credential UUID seam without changing profile/import ownership. |
| `ssh.07` | Extend the existing panel row menu, profile form, action routing, runtime publication, and UI verification seams. |
| `ssh.09` | Preserve `.profile(...)` launch identity, immutable pane launch snapshots, isolated argv, and local-process-only state. |

`ssh.08` unblocks `ssh.10` and `ssh.11`. It does not implement insertion-action
availability, focus or generation revalidation, or terminal delivery.

## Credential Contracts

Credential purposes are a closed enum:

```text
login_password
private_key_passphrase
administrator_password
```

The non-secret credential record contains:

```text
SSHCredentialReference
  id: SSHCredentialID
  createdAt: Date
  updatedAt: Date
```

The profile reference contains:

```text
SSHProfileCredentialLink
  purpose: SSHCredentialPurpose
  credentialID: SSHCredentialID
```

Rules:

- A profile has zero or one reference for each purpose.
- Login and Private-key passphrase use separate items when both are populated.
- Administrator uses a separate item unless **Use login password** is selected.
- **Use login password** gives Login and Administrator the same credential UUID.
- Cross-profile sharing is not created or exposed by this task.
- Username remains non-secret profile metadata and never forms credential identity.
- A profile revision increments whenever its credential references change.
- Unknown purposes, duplicate purpose rows, malformed UUIDs, or absent metadata are
  invalid profile data.

A new secret is a non-empty UTF-8 value of at most 4,096 bytes. Whitespace is
significant and is not trimmed. NUL, carriage return, and line feed are rejected so a
later no-submission insertion path cannot carry a terminal submission character
inside the secret.

Secret validation returns only a bounded field error. It never records the value,
length, or rejected character.

## Keychain Item Contract

Each credential is a `kSecClassGenericPassword` item with:

- one versioned Ibudo SSH credential service namespace;
- the credential UUID as `kSecAttrAccount`;
- `kSecUseDataProtectionKeychain` enabled;
- synchronization explicitly disabled;
- `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl`
  with `.userPresence`;
- the current target's default private access group,
  `$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)`, authorized by a separate
  target-specific entitlement file;
- secret bytes in `kSecValueData`;
- no host, username, profile name, purpose, or identity-file path in item identity;
- no label, comment, description, or profile/purpose presentation metadata, including
  `kSecAttrLabel`, `kSecAttrComment`, or `kSecAttrDescription`.

Create uses add-only semantics. A duplicate identity is a bounded invariant failure;
create never silently becomes update.

Every credential has the same protection:
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with
`.userPresence`. No policy selection or mutation exists.
The form explains **System authentication required when used** without promising
password-only authentication because macOS may use Touch ID or the Mac login password.

Keychain item attributes authorize release. A separate LocalAuthentication check does
not authorize retrieval. SQLite metadata and purpose links project only
**Configured**; they do not claim that the item is present or conforming. Loading a
profile, form, panel, Root Search row, or startup state performs no Keychain query.
Exact Keychain truth is discovered only when retrieve/use, replace/restore, or delete
executes and reports its bounded operation-time outcome.

### Fixed-Policy Invariants

- Shipping code, schemas, and tests contain no protection-policy enum, persisted or
  transient policy field, policy-change intent, declared-policy metadata, unlocked
  credential path, `updatePolicy` API, or policy-reconciliation table, job, or work item.
- Keychain creation and missing-item restoration construct
  `SecAccessControl` by embedding `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` with
  `.userPresence`; no caller supplies policy. Same-ID replacement mutates only the
  value and preserves the existing access control.
- SQLite metadata makes no protection-conformance claim and no inspection or existence
  API is exposed.
- The exact database identifiers `declared_protection_policy` and
  `ssh_credential_pending_policy_reconciliations` may appear only in migration 10's
  conditional removal implementation in
  `IbudoStorage/SSH/SSHCredentialMigration.swift` and narrowly scoped migration-10
  database fixtures/assertions in
  `SwiftPMTests/IbudoStorageSwiftPMTests/SSHCredentialMigrationSwiftPMTests.swift`.
  No other production or test file may name them, and no active documentation contract
  may retain their enum, field, API, job, selectable-policy, or unlocked-path concepts.

### Stable Naming Boundary

Permanent files, types, suites, recipes, environment variables, and namespaces use SSH
credential or Keychain behavior names. `SSH08` and `ssh08` are reserved for catalog and
document identifiers; they are never introduced as code, test, fixture, harness, recipe,
environment-variable, or Keychain-namespace names.

## SQLite Ownership

The next migration adds bounded credential metadata and changes profile credential
references from positional UUIDs to purpose-keyed references.

```text
ssh_credentials
  id primary key
  created_at
  updated_at

ssh_profile_credential_links
  profile_id foreign key -> ssh_profiles(id) on delete cascade
  purpose
  credential_id foreign key -> ssh_credentials(id) on delete restrict
  primary key (profile_id, purpose)

ssh_credential_pending_deletions
  credential_id primary key
  created_at
```

Migration 9 has the clean final schema above for fresh databases. Because an earlier
development migration 9 may already have created `declared_protection_policy` and
`ssh_credential_pending_policy_reconciliations`, migration 10 conditionally and
idempotently removes that obsolete column and table without resetting profile or
credential data. Those obsolete names appear only in this conditional compatibility
cleanup and its migration verification; the final schema and runtime have no declared
policy or policy-reconciliation state.

The store enforces the closed purpose allowlist, UUID validity, one reference per
purpose, and valid metadata ownership. Positional ordering is removed because purpose
is the stable key.

Normal completed-task behavior leaves the old untyped reference table empty. If
unexpected rows exist, migration preserves them as invalid legacy data and never
guesses purpose from profile fields.

SQLite never contains secret bytes, secret hashes, secret lengths, password hints,
Keychain query dictionaries, or authentication contexts.
SQLite also contains no credential label or other credential presentation metadata.
The presence of validated credential metadata and a purpose link projects the
non-claiming **Configured** form, panel, and Root Search state without a Keychain call.

The pending-deletion table is internal exact-item cleanup state. Before creating a new
credential, Storage records its generated UUID there; the Keychain add happens only
after that commit, and the row is removed atomically with successful credential
metadata and profile-link persistence. It also records cleanup after reference removal
or profile deletion. Before retrying deletion, the store rechecks references: a
referenced item is preserved and its pending row is removed.

The pending-deletion table contains only credential UUID and timestamp, has no
user-facing list, and never stores profile metadata or secret information.

## Form Experience

The credential fields are available in the existing add/edit SSH profile form. They
do not open a separate credential surface.

### Add profile

Each purpose shows an optional secure input and the non-interactive explanation
**System authentication required when used**.

Administrator also shows **Use login password**:

- When off, Administrator accepts its own optional value.
- When on, Administrator input is disabled and it references Login.
- The option is available only when Login has a newly entered or saved credential.

Saving with all three inputs blank creates a normal credential-free profile.

### Edit profile

The form loads non-secret state only.

- A purpose with SQLite credential metadata shows **Configured** beside a blank secure
  field without checking the Keychain item.
- Leaving that field blank preserves the item.
- Entering a new value stages replacement of the exact item on Save.
- Missing, unavailable, cancelled, and denied truth appears only after an operation
  attempts to retrieve/use, replace/restore, or delete the exact credential.

Turning **Use login password** on replaces the Administrator reference with the Login
reference when Save succeeds. Its previous separate Administrator item is deleted
after it becomes unreferenced.

Turning **Use login password** off requires a newly entered Administrator value before
Save. It never silently removes Administrator access.

### Save and Cancel

Credential inputs are form drafts. Typing, focus changes, validation, or field blur do
not call Keychain.

**Save** validates the complete profile and credential draft, revalidates the expected
profile revision, and then asks the credential coordinator to apply the intended
Keychain and SQLite changes.

**Cancel** clears transient secret input and changes nothing in Keychain or SQLite.

The generic `SSHProfileEditableDraft` and `ActionRequest` remain secret-free. The form
passes ephemeral secret values through a dedicated injected coordinator closure that
has no Codable, restoration, diagnostics, or pasteboard representation.

The form minimizes plaintext lifetime but does not claim deterministic Swift memory
zeroization. It provides no reveal, copy, drag, share, print, preview, or accessibility
value for a secret. Ibudo never writes credential values to the pasteboard.

## Profile Row Menu

The existing profile row `...` menu conditionally adds:

- **Delete login password**
- **Delete key passphrase**
- **Delete administrator password**

An action is visible only when that profile currently references the purpose. Each
action requires confirmation and revalidates profile revision and purpose before
mutation.

Deleting one purpose removes only that purpose reference. The Keychain item is deleted
only when no remaining purpose references it. Therefore:

- deleting Login while Administrator shares it preserves the item for Administrator;
- deleting Administrator while it shares Login preserves the item for Login;
- deleting a separately stored purpose deletes its item after the reference is
  removed.

The menu never retrieves a secret.

## Profile Deletion

The existing profile-deletion confirmation states that associated saved credentials
will also be deleted from this Mac.

Deletion collects the profile's unique credential UUIDs, removes the profile and its
purpose references, and deletes each now-unreferenced Keychain item exactly once.
Login and Administrator sharing therefore cannot trigger duplicate deletion.

If unexpected cross-profile references exist, reference counting preserves the shared
item. This task does not create or expose such sharing.

Any exact-item cleanup that cannot finish remains bounded internal cleanup work. It
does not create a credential library or claim successful Keychain deletion.

## Profile Duplication

Duplication preserves the current `ssh.07` behavior exactly.

- It copies only the non-secret profile fields copied today.
- It creates a fresh profile UUID and revision `1` through the existing store path.
- It creates no credential metadata or purpose references.
- It performs no Keychain operation.
- The duplicate has no saved credential state, so all three fields are empty.

This remains true even when Login and Administrator share one item on the source
profile.

## Coordination And Failures

The form uses one credential coordinator over injected SQLite and Keychain stores.
SwiftUI never calls `SecItem` or GRDB directly. Blocking Security work runs off the
main actor.

Before Keychain mutation, Save revalidates the profile and current purpose references.
A stale profile changes nothing.

New Keychain items are created before their SQLite references commit. If the SQLite
commit fails, the coordinator deletes the exact newly created items. Failed cleanup is
retained as bounded internal repair work and never heuristically reassociated.

Before a brand-new Keychain add, the coordinator first persists its exact pending-
deletion row. Successful metadata and purpose-link persistence removes that row in the
same transaction. A crash after the add but before the reference commit therefore
leaves an exact cleanup claim rather than an undiscoverable item.

Replacing an existing secret targets the same credential UUID so its purpose
references remain stable. If replacement succeeds but an unrelated non-secret profile
save subsequently fails, the UI reports that the credential changed while the other
profile edits did not; it never claims atomic rollback of a secret it no longer has.

Successful replacement or missing-item restoration advances `updated_at`. The
existing value is never retrieved merely to change protection because protection
cannot change. Replacement discovers a missing item at operation time and restores
the same UUID with the fixed construction; no preflight inspection or existence query
runs first.

Reference removal and profile deletion record exact pending cleanup before deleting
Keychain items. Cleanup can be retried by exact UUID after restart without storing or
retrieving a secret. No secret create or replacement is automatically retried.

User-visible outcomes remain bounded and field-specific:

```text
saved
preserved
cancelled
authentication_denied
keychain_locked
item_missing
stale_profile
profile_save_failed
keychain_cleanup_failed
failed
```

Cancellation is not corruption. Denial is not a missing item. Lock is not an
authentication failure. Raw `OSStatus`, Security error text, account, service, access
group, and query dictionaries do not cross the Keychain adapter boundary.

## Retrieval Seam For Downstream Tasks

The Keychain adapter exposes exact retrieval by credential UUID for later tasks.
Form loading, status projection, duplication, row-menu availability, and startup never
call Keychain. Retrieval completion and cancellation are user-owned interactive
signed-host evidence for this task.

`ssh.10` will own explicit Login and Key-passphrase insertion, including focused live
`.profile(...)` pane availability, Keychain retrieval, post-retrieval profile/pane/
generation revalidation, and direct no-newline terminal delivery.

`ssh.11` will reuse that boundary for Administrator insertion. `ssh.08` registers no
secret-insertion action.

## Diagnostics And Privacy

Secrets are absent from:

- SQLite, WAL, and shared-memory files;
- action requests and command-palette state;
- process argv and environment values;
- pasteboard writes, composer state, snippets, and terminal input;
- restoration, `UserDefaults`, caches, previews, and temporary files;
- logs, runtime traces, Activity Events, OSLog messages, and diagnostic exports;
- accessibility labels, values, identifiers, help text, and UI snapshots;
- crash annotations, crash metadata, backups, and exports.

Credential UUIDs, profile links, hosts, usernames, identity paths, Keychain query
attributes, secret lengths, and protection-policy attributes are also excluded from
credential diagnostics.

Allowed diagnostics are operation family, bounded outcome, duration, and bounded
counts without stable identifiers. The coordinator constructs allowlisted fields
instead of relying only on generic redaction.

SQLite backups may contain the non-secret metadata and purpose references that SQLite
owns. Keychain values are never copied into those backups.

## Tests And Verification Evidence

### Core and storage tests

- Contract and schema inspection proves no policy enum/field/change intent,
  declared-policy metadata, unlocked path, `updatePolicy` API, or policy-reconciliation
  table/job/work item remains. The two obsolete database identifiers occur only in
  the migration-10 implementation and migration-10 database fixtures/assertions named
  by the Fixed-Policy Invariants allowlist.
- Closed purpose values and exactly one reference per profile purpose.
- Login and Administrator may share one credential UUID.
- Secret validation preserves whitespace, enforces the UTF-8 bound, and rejects NUL,
  carriage return, and line feed without exposing details.
- Migration creates metadata and purpose-keyed references and is idempotent.
- Unexpected untyped legacy rows remain invalid without guessed purpose.
- Brand-new creation retains exact pending cleanup until metadata and links commit.
- Exact query/add-dictionary assertions prove
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` is embedded in `SecAccessControl`
  with `.userPresence`, with no duplicate accessibility attribute and no label,
  comment, description, or profile/purpose presentation attribute.
- No inspection or existence API is present; query tests cover only retrieve/use,
  replace/restore, and delete operations.
- Profile edits and reference edits use expected revision and commit transactionally.
- Reference removal deletes metadata only after no purpose references the credential.
- Profile deletion deduplicates credential UUIDs.
- Duplication contains no credential references and calls no credential store API.

### Coordinator tests with strict Keychain fakes

- Add profile with zero, one, two, or three populated fields.
- Blank saved fields are preserved without a Keychain update.
- Entered saved fields replace only their exact items.
- The exact fixed `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in
  `SecAccessControl` with `.userPresence` construction on create and missing-item
  restoration; replacement changes only the value and preserves the existing access
  control.
- Successful replacement/restoration advances `updated_at`; failure does not.
- Administrator reuse creates one item and two purpose references.
- Turning reuse on removes the unreferenced Administrator item.
- Turning reuse off requires a new Administrator value.
- Create cleanup after SQLite failure uses only exact generated UUIDs.
- Deleting one shared purpose preserves the still-referenced item.
- Profile deletion deletes each unreferenced item exactly once.
- Cancellation, denial, lock, missing, stale, partial save, and cleanup failure map to
  bounded outcomes.
- No secret enters an action payload, diagnostic closure, or pending cleanup record.
- Duplication performs zero Keychain operations.

### Component and runtime evidence

- The existing form shows all three optional inputs and the fixed-protection
  explanation.
- Edit shows Configured from SQLite without loading or exposing values or calling
  Keychain.
- Cancel performs zero persistence or Keychain mutations.
- Save routes ephemeral secrets through the dedicated coordinator.
- Administrator reuse disables its independent value input.
- Conditional profile-row deletion actions appear only for saved purposes.
- Profile-delete confirmation explains credential deletion.
- Operation-time missing, locked, denied, cancelled, stale, partial-save, and cleanup
  failures are distinct.
- Root Search and open SSH pane state remain unchanged.
- The panel and form never import Security or GRDB.

### Privacy acceptance

Use unique secret sentinels across add, edit, cancel, replacement, reuse, deletion,
failure, and duplication flows. Inspect SQLite/WAL/SHM, action requests, trace and log
sinks, restoration, `UserDefaults`, caches, temporary files, pasteboard change state,
accessibility output, UI snapshots, and crash-metadata fixtures.

The secret sentinel may appear only in transient form/coordinator memory, the strict
fake, or the isolated signed-host Keychain item value during its intended lifetime.

### Signed-host Keychain acceptance

An opt-in signed `IbudoDebug.app` lane uses an isolated versioned test namespace and
cleans every item on success and failure. It automatically proves the expected signed
private access group, fixed protected generic-password add, bounded duplicate add when
safely observable, exact cleanup and a bounded second-delete missing result when
safely observable, namespace isolation, no production query, and no prompt
interaction. Exact add-dictionary unit tests separately prove the data-protection,
non-sync, fixed access-control, and no-presentation-attribute construction. The signed
lane does not inspect metadata or item existence.

`Ibudo/IbudoDebug.entitlements` is wired only to `IbudoDebug`, and
`Ibudo/Ibudo.entitlements` is wired only to the production `Ibudo` target. Each grants
that target's own default private access group using
`$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)`. Debug signed-host acceptance
proves only the debug target. Production packaging/signing evidence must separately
prove the production target authorizes its entitlement; ad-hoc builds do not prove
Keychain access.

Interactive retrieval completion and cancellation plus protected replacement and
deletion prompt timing/cancellation require user-owned signed-host evidence. The
automated lane does not interact with prompts; if an operation requires one, it stops
and records that requirement rather than claiming the operation completed.

### Repository evidence

- Naming scans prove permanent code/test files, types, suites, recipes, environment
  variables, fixtures, harnesses, and namespaces use SSH credential/Keychain behavior
  names and do not introduce `SSH08` or `ssh08` identifiers. Existing historical
  `SSH07` names are outside this scan.
- Contradiction scans prove production and tests contain no unlocked or
  selectable/changeable protection machinery, policy enum/field/API/job, or
  policy-reconciliation machinery. The only allowed matches for the exact obsolete
  database identifiers are the conditional migration-10 implementation in
  `IbudoStorage/SSH/SSHCredentialMigration.swift` and its narrowly scoped migration-10
  database fixtures/assertions in
  `SwiftPMTests/IbudoStorageSwiftPMTests/SSHCredentialMigrationSwiftPMTests.swift`.
- Focused SwiftPM and hosted component selectors pass with code coverage disabled.
- The debug app builds through the shared DerivedData path.
- Project generation succeeds if target membership or Security-framework linkage
  changes.
- Generated target settings and effective signed entitlements show each target using
  only its own entitlement file and default private access group. Production
  packaging/signing evidence is distinct from debug signed-host acceptance; ad-hoc
  build success is not accepted as Keychain authorization evidence.
- Diff-scoped privacy scans find no secret-bearing action, diagnostics, persistence,
  file, environment, or pasteboard path.
- `swiftlint lint --no-cache --only-rule file_length` exits successfully across the
  repository with no error-level findings.
- `git diff --check` passes.

No production credential, production namespace mutation, network SSH server,
known-host fixture, or terminal secret delivery is required by `ssh.08`.

## UI Verification Ownership

The user owns final visual and interaction verification of:

- field placement and labels in the existing add/edit form;
- Configured and operation-time failure presentation;
- blank-preserves behavior and replacement clarity;
- the non-interactive **System authentication required when used** explanation;
- Administrator reuse behavior;
- conditional row-menu deletion actions and confirmations;
- profile-delete credential warning;
- retrieval completion/cancellation and protected replacement/deletion prompt timing
  and cancellation;
- keyboard, focus, VoiceOver, reduced-motion, light/dark appearance, and sheet sizing.

Automated tests, accessibility inspection, screenshots, and signed-host evidence
support this gate but do not replace user acceptance.

## Exit Criteria

```text
Login password, private-key passphrase, and administrator-password are optional fields in the existing add/edit SSH profile form.
Form credential drafts touch Keychain only when Save is invoked; Cancel changes nothing.
Edit never loads a stored secret; blank preserves it and entered text replaces it.
Each independent populated purpose owns one local-device-only generic-password Keychain item keyed by credential UUID.
Administrator may explicitly reuse Login, producing one Keychain item with two purpose references.
Every credential embeds kSecAttrAccessibleWhenUnlockedThisDeviceOnly in SecAccessControl with .userPresence.
Keychain items contain no label, comment, description, or profile/purpose presentation metadata; SQLite contains no credential label.
Shipping code, schema, and tests contain no policy enum/field/change intent, declared-policy metadata, unlocked path, updatePolicy API, or policy-reconciliation machinery; the obsolete database identifiers occur only in the allowlisted conditional migration-10 source and narrowly scoped migration verification fixtures/assertions.
Permanent implementation and harness names describe SSH credential or Keychain behavior; SSH08/ssh08 remains a catalog/document identifier only.
SQLite contains purpose-bearing credential references and bounded metadata but never secret values.
The profile row menu conditionally deletes individual saved purposes without deleting a still-referenced shared item.
Profile deletion deletes each associated unreferenced Keychain item exactly once.
Profile duplication copies only the same non-secret fields copied before ssh.08 and performs no credential or Keychain operation.
Form, panel, Root Search, and startup state project Configured from SQLite and make zero Keychain calls.
Exact Keychain truth appears only when retrieve/use, replace/restore, or delete executes.
Interrupted brand-new creation remains exact, non-secret, and restart-repairable.
Secrets are absent from action payloads, restoration, files, argv, environment, pasteboard writes, accessibility output, diagnostics, crash metadata, backups, and exports.
Real signed-host Keychain evidence supplements strict fakes and leaves no test items.
No credential library, insertion action, prompt detection, askpass, automatic delivery, or terminal-output classification is added.
Final visual and interaction verification is user-owned.
```

## Remaining Risks

- Exact locked, cancelled, and denied `OSStatus` behavior varies with macOS state and
  must be established by signed-host evidence.
- A crash between SQLite and Keychain operations can require exact internal cleanup.
  Pending deletion state must remain non-secret and must not become a user-facing
  library.
- Swift cannot guarantee deterministic zeroization of transient secret values; the
  implementation minimizes lifetime without claiming more.
- Secure-field accessibility and snapshot behavior require live UI evidence.

## References

- [Apple: TN3137 — On Mac keychains](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
- [Apple: Adding a password to the keychain](https://developer.apple.com/documentation/security/adding-a-password-to-the-keychain)
- [Apple: Generic-password Keychain items](https://developer.apple.com/documentation/security/ksecclassgenericpassword)
- [Apple: Restricting Keychain item accessibility](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility)
- [Apple: This-device-only unlocked accessibility](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly)
- [Apple: Data-protection Keychain selection](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain)
- [Apple: User-presence access control](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/userpresence)
- ADR 34: OpenSSH Owns Interactive SSH Protocol Behavior
- ADR 35: Keychain-Backed SSH Profile Credentials
- ADR 36: User-Initiated SSH Profile Secret Insertion
