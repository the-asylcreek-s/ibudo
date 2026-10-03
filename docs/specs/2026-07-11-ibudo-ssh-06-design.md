# Ibudo SSH 06 Design

Date: 2026-07-11
Task: `ssh.06: SSH Profile Store And OpenSSH Config Import`

## Brainstorm Result

No further user-facing clarification is needed before planning.

`ssh.06` adds the non-secret SQLite profile model and a strict, explicit OpenSSH
config import flow. The import reads user-owned config without executing commands,
shows a preview, and inserts every selected candidate as a new profile in one
transaction. Repeated imports intentionally create additional profiles. This task
does not add the profiles panel/editor, credentials, connection/trust behavior,
profile-backed SSH launch, or remote capability transport.

The task catalog and ADR 29 are amended with this spec. Re-import is no longer
idempotent: provenance is informational, and neither source identity nor destination
fields deduplicate or reconcile profiles.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.05`, `ssh.06`,
  `ssh.07`, `ssh.08`, `ssh.09`, and `ssh.12`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `storage-restore.01`, `activity-diagnostics.02`, `ssh.01`, `ssh.02`, and
  `ssh.05` prerequisites.
- `docs/architecture-decisions/29-ssh-profile-storage-and-import.md`,
  `30-ssh-credentials-and-assisted-authentication.md`,
  `31-ssh-host-trust-and-administrator-assistance.md`, and
  `32-ssh-pane-launch-identity-and-remote-capability-channels.md`.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` and
  `23-testing-strategy.md`.
- Completed storage, runtime-trace, and first-class SSH pane specs and plans.
- Current GRDB migration/store patterns, runtime-trace redaction, SSH contracts,
  action handlers, picker, argv construction, terminal runtime, and their tests.
- Relevant local reference implementations under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- OpenSSH `ssh_config` documentation for ordering, patterns, `Match`, `Include`,
  typed directive values, token expansion, and local-command behavior.

## Decision

Implement `ssh.06` as two bounded owners:

```text
SSHProfileStore
  -> canonical non-secret structured profiles in SQLite

OpenSSHConfigImporter
  -> bounded source discovery
  -> strict source-preserving parse
  -> accepted / warned / rejected preview
  -> explicit confirmation
  -> one transactional insert of fresh profiles
```

The importer does not ask OpenSSH for flattened effective configuration. It
retains block and source boundaries so it can reject unsupported semantics and
explain each preview result. The profile store does not treat host, alias, user,
port, display name, or provenance as identity. Only the app-generated UUID is
profile identity.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Strict source-preserving parser plus typed store | Selected | Preserves block provenance, rejects unsupported semantics, and satisfies preview and transactional requirements. |
| `ssh -G` effective-config import | Rejected | Flattens conditional and order-sensitive behavior and loses the source block evidence required for safe classification. |
| Permissive line parser with unsupported fields dropped | Rejected | Partial import would misrepresent behavior and violate whole-block rejection. |
| Provenance-based re-import reconciliation | Rejected | Adds edit baselines, conflict policy, and hidden update behavior that the product does not need. Repeated imports remain explicit duplicate creation. |

## Scope

Included:

- Add the complete non-secret `SSHProfile` model with immutable UUID identity.
- Add GRDB migration, records, typed store APIs, and transactional batch insertion.
- Add a strict parser for the initial ADR 29 directive allowlist.
- Discover root config and readable `Include` files using bounded deterministic
  traversal without executing config-provided commands.
- Classify complete `Host` blocks as accepted, warned, or rejected.
- Add a preview contract and the minimum import action/sheet required to inspect
  results and confirm the import.
- Select ordinary accepted candidates by default.
- Require explicit selection of warned executable-local-command candidates.
- Insert each selected candidate as a new profile with a fresh UUID.
- Record informational source provenance without uniqueness or reconciliation.
- Keep source files unchanged and emit privacy-safe bounded diagnostics.
- Test the contracts at the cheapest reliable layers.

Excluded:

- The searchable profiles panel, profile editor, create/edit/duplicate/delete
  workflows, and general profile management UI. Those belong to `ssh.07`.
- Keychain storage, credential creation, retrieval, rotation, deletion, or secret
  delivery. Those belong to `ssh.08` and `ssh.10`.
- Host-key trust, connection lifecycle, reconnect, and assisted authentication.
  Those belong to `ssh.09`, `ssh.10`, and `ssh.11`.
- Profile-backed pane launch identity, isolated background channels, helper
  transport, remote cwd, remote Files, and remote tool bridges. Those belong to
  `ssh.12` and later remote tasks.
- OpenSSH config export, continuous synchronization, reconciliation, rename
  inference, deduplication, or deletion propagation.
- Global defaults, `Match` evaluation, wildcard expansion into profiles, nested
  groups, inherited settings, jump hosts, proxies, forwarding, agent forwarding,
  certificates, security keys, startup commands, or arbitrary raw options.
- Known-host management, SFTP, remote Git, remote Files, and connection history
  beyond the stored last-success timestamp field.

## Completed-Task Routing

`ssh.06` must route through completed owners rather than creating parallel
infrastructure:

| Completed task | Required routing |
| --- | --- |
| `ssh.05` | Use ADR 29 for profile/import ownership and ADRs 30-31 for secret, trust, and assistance exclusions. |
| `storage-restore.01` | Register an ordered migration in the existing `IbudoStorage` GRDB runner and use an injected typed store. |
| `activity-diagnostics.02` | Use the existing runtime-trace recorder, redactor, retention, and bounded error conventions. |
| `ssh.01` / `ssh.02` | Keep profile data compatible with first-class SSH intent while leaving profile-backed launch to its downstream owner. |

`ssh.06` unblocks `ssh.07`, `ssh.09`, and `ssh.12`. It must not implement their
behavior to make this task appear complete.

## Profile Model

The canonical model is:

```text
SSHProfile
  id: UUID
  profileRevision: UInt64
  displayName: String
  address: String
  username: String?
  port: UInt16?
  authenticationMode: SSHAuthenticationMode
  identityFileReferences: [SSHIdentityFileReference]
  supportedOptions: SSHProfileOptions
  credentialLinks: [SSHProfileCredentialLink]
  tags: [String]
  isFavorite: Bool
  sourceProvenance: SSHProfileSourceProvenance?
  createdAt: Date
  updatedAt: Date
  lastSuccessfulConnectionAt: Date?

SSHCredentialID
  rawValue: UUID

SSHProfileCredentialLink
  credentialID: SSHCredentialID
```

Rules:

- `id` is generated when the selected preview candidate is committed.
- `profileRevision` starts at `1`. Later profile editing must increment it once in
  the same transaction as every successful user-authored profile edit; recency
  updates do not change it, and `ssh.06` exposes no update API.
- Names and destination fields may repeat without warning or conflict.
- Repeated imports may create profiles with identical provenance.
- `lastSuccessfulConnectionAt` starts nil; later connection work owns updates.
- `SSHProfileCredentialLink` contains only a typed `SSHCredentialID`; credential
  metadata remains owned by ADR 30 and secret values remain in Keychain.
- Identity-file references contain paths only, never key contents.
- Imported profiles use the literal `Host` selector as the default display name
  unless a future editor changes it.
- Import mapping is deterministic:
  - `address` is `HostName` when present, otherwise the literal `Host` selector.
  - `User` and `Port` map to `username` and `port`; absent values remain nil.
  - No `IdentityFile` maps to agent/default authentication, one maps to
    identity-file authentication, and multiple map to interactive authentication
    because ADR 30 permits assisted identity-file mode for one exact key only.
  - Every ordered `IdentityFile` remains an identity-file reference. Import never
    infers password authentication or a credential reference.
  - Remaining allowlisted directives map to their typed `supportedOptions` fields.
  - `credentialLinks` and `tags` start empty, `isFavorite` starts false,
    `createdAt` and `updatedAt` use the same commit timestamp, and
    `lastSuccessfulConnectionAt` starts nil.
  - `sourceProvenance` records the declaring `Host` block's canonical source
    identity, literal selector, and source line range; bounded ordered contributing
    source spans; OpenSSH-config source kind; and importer version.
- The store never writes a newly invalid profile. Persisted rows that no longer
  decode or validate are returned by `listProfiles()` as typed invalid results with
  profile identity plus bounded field-level reason codes; valid rows remain
  readable in the same result set. Raw malformed values stay inside the storage
  boundary. Recovery editing remains `ssh.07` scope.

## Storage Schema And Ownership

Use normalized profile columns for identity, revision, display, destination,
timestamps, favorite state, and authentication mode. Use ordered child rows for
identity-file references, tags, credential links, and typed supported options. Store
bounded provenance fields with the profile record.

Do not persist the profile as an opaque OpenSSH block or an arbitrary option map.
The schema must make the allowlist and secret boundary structural.

`SSHProfileStore` owns:

```text
profile(id:)
listProfiles() -> [SSHProfileReadResult]
insert(profile:)
insertImportedCandidates(_:)

SSHProfileReadResult
  valid(SSHProfile)
  invalid(id: UUID, reasons: [SSHProfileInvalidReason])
```

`insertImportedCandidates`:

- Accepts validated immutable preview candidates.
- Generates a fresh UUID for every selected candidate.
- Inserts the complete batch in one GRDB transaction.
- Preserves candidate order from the preview.
- Rolls back every inserted row if any insert fails.
- Does not query for matching destinations or provenance.

Profile editing and deletion store APIs are deferred until `ssh.07`. The schema may
support those operations, but `ssh.06` exposes only what import and verification
require.

## Supported OpenSSH Values

The initial directive allowlist remains:

- `HostName`
- `User`
- `Port`
- `IdentityFile`
- `IdentitiesOnly`
- `AddKeysToAgent`
- `SetEnv`
- `PermitLocalCommand`
- `LocalCommand`

Parsing is case-insensitive for directive names and preserves value order where
OpenSSH behavior is additive.

Typed rules:

- `HostName` and `User` accept literal non-empty values. Token and environment
  expansion is rejected rather than reimplemented.
- `Port` accepts a decimal integer in `1...65535`.
- `IdentityFile` is additive and preserves ordered literal path references.
  `none`, percent tokens, environment expansion, and unsupported path forms reject
  the block. Tilde paths remain path references and are not read or copied.
- `IdentitiesOnly` accepts typed `yes` or `no`.
- `AddKeysToAgent` accepts typed `yes`, `no`, `ask`, or `confirm`. Lifetimes and
  compound variants are deferred and reject the block.
- `SetEnv` preserves ordered literal `NAME=VALUE` entries. Names must satisfy the
  SSH environment-name validator; token or environment expansion rejects the block.
- `PermitLocalCommand` accepts typed `yes` or `no`.
- `LocalCommand` retains its literal command only when paired with
  `PermitLocalCommand yes`; the candidate is warned and unselected by default.
- A lone `LocalCommand`, `PermitLocalCommand no` with `LocalCommand`, duplicate
  single-value directives, or conflicting values rejects the block.
- Comments, quoting, and escaping are parsed according to the supported config
  grammar. Values that cannot be represented without semantic guessing reject the
  complete block.

The importer must not reuse the existing raw `SSHOption` key/value shape as the
persisted profile option model. A later launch owner may translate validated profile
options into an immutable non-secret launch snapshot.

## Source Discovery And Include Policy

The default root source is `~/.ssh/config`. A missing root is an empty import
preview, not an error.

Discovery:

- Runs outside the main actor.
- Accepts only regular files for the selected root and every resolved include;
  directories, FIFOs, sockets, and device nodes produce explicit source errors.
- Reads each validated regular file incrementally with cancellation checks and a
  hard byte limit before parsing. Cancellation closes the source promptly and
  publishes no partial candidate.
- Resolves relative includes against the directory of the including file.
- Expands supported tilde and glob paths deterministically in lexical order.
- Rejects environment and runtime-token expansion.
- Uses standardized absolute paths plus filesystem resource identity for active
  include-stack cycle detection.
- Evaluates every include occurrence in lexical order and in the caller's current
  `Host` context, even when the same physical file appeared earlier. File bytes may
  be cached by physical identity, but parse/evaluation state is per occurrence.
- Allows sources outside `~/.ssh` when an explicit supported `Include` resolves to
  them; provenance still records their bounded source identity.
- Stops at 16 active include levels, 256 include occurrences, 256 distinct source
  files, 8 MiB per file, or 32 MiB of evaluated source bytes. Cached bytes still
  count for every evaluated occurrence.
  Exceeding a bound produces an explicit source error and rejects dependent blocks.
- Reports missing, unreadable, oversized, cyclic, and unsupported conditional
  includes without mutating the source tree.

An `Include` within a supported literal `Host` block is usable only when its parsed
content can remain within that block's unconditional context. An `Include` within
`Match`, or content that depends on unsupported conditional/global inheritance,
rejects the affected candidate. Global defaults are never flattened into profiles.

The `Host` block that establishes the supported literal selector remains the
candidate's canonical source identity and primary preview location. Directives may
be supplied by that declaring file and by usable includes. Provenance retains their
bounded source spans in evaluation order, including repeated occurrences of the
same physical file, without treating an included span as a second candidate or
changing the canonical declaring-block identity.

## Host Block Classification

One complete `Host` block is the candidate unit. It is eligible only when its
selector contains exactly one positive literal token.

Preview outcomes:

```text
accepted
  complete typed profile candidate
  selected by default

warned
  complete typed profile candidate containing enabled LocalCommand behavior
  unselected by default
  selectable only after explicit executable-risk acknowledgement

rejected
  no importable profile candidate
  includes bounded source location and stable reason code
```

A wildcard, negated, conditional, or multiple-host selector rejects the block.
Any unsupported, duplicate, conflicting, or invalid directive rejects the entire
block. The importer never strips a field, partially imports a block, or converts a
rejected block into a weaker profile.

Unreadable or missing includes may coexist with independent accepted candidates in
the same preview. Any candidate that depends on unresolved input is rejected.

## Preview And Confirmation

Add the stable payload-free action ID:

```text
ssh.import_openssh_config
```

`ssh.import_openssh_config` is app-global and available while the main app shell can
present a sheet. It opens a file chooser rooted at `~/.ssh/config`, permits selecting
a root config file, and then presents the parse result. It routes through the
existing action registry and app-shell presentation ownership, accepts no payload,
and does not require a focused pane or the future profiles panel.

The preview shows:

- Accepted, warned, and rejected counts.
- Candidate display name and bounded non-secret destination summary.
- Supported option summary.
- Warning or rejection reason.
- The declaring `Host` block's source file display path and line range as the
  primary location, plus bounded ordered contributing source locations when the
  candidate spans usable includes.
- A confirmation control for the selected candidate count.

Accepted candidates have individual selection controls that default on. Warned
candidates have individual opt-in controls and explicit text that
`LocalCommand` executes a local shell command after connection. Rejected candidates
cannot be selected.

Confirmation commits exactly the selected accepted candidates plus warned candidates
whose executable-risk acknowledgement and opt-in are both active. Deselecting every
accepted candidate and leaving every warned candidate unselected is a valid
zero-selection confirmation and performs no write.

The parsed preview is an immutable snapshot. Confirmation persists that snapshot;
it does not silently reread or reinterpret changed source files. A later import sees
the later source state and creates new profiles. Cancel leaves the store unchanged.

## Privacy And Diagnostics

Profiles contain sensitive infrastructure metadata even though they contain no
secrets.

Runtime traces and Activity Events must exclude:

- Profile UUIDs and credential UUIDs.
- Display names, aliases, addresses, usernames, and tags.
- Identity-file paths, source paths, and source line content.
- Local commands, environment values, and raw directives.
- Profile or preview payloads.

Allowed import-specific diagnostic metadata and Activity Event payload fields are:

```text
operation
result
accepted_count
warned_count
rejected_count
selected_count
source_file_count
duration_bucket
bounded_error_code
```

Standard runtime-trace and Activity Event envelope fields remain allowed, as do the
existing action-routing fields required for `action.dispatch`. The import-specific
allowlist does not replace those shared contracts.

Counts must use existing bounded trace-value policy. Parser/store errors expose stable
codes and generic summaries, not source fragments. Tests must use sentinel metadata
to prove it is absent from traces and Activity Events.

## Failure And Recovery

- Missing root config yields an empty preview.
- Root read failure yields a preview-level source failure and no candidates.
- Missing, unreadable, cyclic, or bounded-out includes reject only dependent
  candidates when independence can be proven.
- Parser failure never falls back to permissive import.
- A rejected block does not prevent independent accepted blocks from appearing in
  preview.
- Confirmation with no selected candidates performs no write.
- Database failure rolls back the entire selected batch.
- Source files remain byte-for-byte unchanged on success, cancellation, and failure.
- Existing profiles remain unchanged by every import attempt.

## State And Integration Boundaries

```text
user-owned config files
  -> read-only source snapshot
  -> OpenSSHConfigImporter
  -> immutable SSHImportPreview
  -> user confirmation
  -> SSHProfileStore transaction
  -> SQLite profiles
```

- Filesystem traversal and parsing are service-owned and off-main-thread.
- Preview selection is transient app-shell state and is never session-restored.
- `SSHProfileStore` is the only SQLite writer for profiles.
- The UI never writes GRDB records directly.
- Keychain is not called by this task.
- Import does not create an SSH pane or connection.
- Later tasks read profiles through the store and produce immutable launch snapshots
  for the existing `ssh.new_pane` and terminal runtime path.

## Tests And Verification Evidence

### SwiftPM unit tests

- Profile defaults, UUID identity, initial revision, duplicate destinations,
  credential-link identity, Codable/value contracts, and invalid-value rejection.
- Directive case handling, quoting, escaping, inline comments, and source spans.
- Literal Host selector acceptance; wildcard, negation, multiple selector, and
  `Match` rejection.
- Every supported typed directive and every rejected value class.
- Ordered multiple `IdentityFile` and `SetEnv` values.
- Whole-block rejection for unsupported, duplicate, conflicting, or invalid input.
- `LocalCommand` warning, default deselection, and explicit selection contract.
- Include relative resolution, lexical glob order, nesting, active-stack cycle
  detection, repeated physical-file occurrences in distinct lexical/`Host`
  contexts, byte-cache equivalence, missing/unreadable/non-regular files, bounded
  cancellation-aware reads, and every resource bound.
- Declaring-block canonical provenance and ordered contributing spans across
  supported Host-scoped includes.
- Global and conditional settings are not flattened.

### SwiftPM storage integration tests

- Migration creates the profile and child tables through the default runner.
- Complete non-secret structured profiles survive database reopen.
- Valid and typed invalid read results coexist without exposing malformed raw values.
- Every repeated import creates fresh UUIDs, including identical provenance and
  destinations.
- Candidate order and ordered child values survive persistence.
- One selected-batch insert failure rolls back all profile and child rows.
- Cancellation and zero-selection confirmation leave sentinel rows unchanged.
- Source-byte hashes remain identical before and after success and failure.
- Secret-shaped and metadata sentinel values never appear in stored diagnostic rows.

### Focused component evidence

- `ssh.import_openssh_config` routes through the action registry.
- Import work does not block the main actor while reading/parsing fixtures.
- Preview exposes accepted, warned, and rejected results, with accepted candidates
  selected by default and individually deselectable.
- Confirmation persists exactly the selected accepted candidates and explicitly
  opted-in warned candidates.
- Cancel and database failure preserve the existing profile projection.
- Captured runtime traces and Activity Events contain only standard envelope and
  action-routing fields plus the allowlisted import-specific metadata/payload.

No network SSH server, real credential, host-key prompt, remote helper, or live
connection is required to prove `ssh.06`.

Repository-native verification should use focused SwiftPM suites first. Xcode
component coverage is required only for the action-to-preview/store integration that
cannot be proven below the app host.

## UI Verification Ownership

The user owns final UI verification of the import chooser, preview readability,
warning disclosure, selection behavior, cancellation, and confirmation feedback.

Automated verification owns parser correctness, resource bounds, store/migration
behavior, transactionality, source immutability, action routing, and diagnostic
privacy. UI signoff is not inferred from passing model or component tests.

## Exit Criteria

`ssh.06` is complete only when evidence proves:

```text
Profiles use immutable UUIDs and persist complete non-secret structured fields.
Import previews accepted, warned, and rejected complete Host blocks.
Ordinary accepted blocks are selected by default.
Accepted blocks can be deselected individually, including down to zero selection.
Enabled LocalCommand blocks require explicit warned-candidate opt-in.
One unsupported or conflicting directive rejects the complete Host block.
Every selected candidate creates a fresh profile, including repeated imports.
Provenance remains informational and does not deduplicate or reconcile profiles.
Source SSH config and included files remain byte-for-byte unchanged.
The selected batch commits transactionally or leaves the profile store unchanged.
Profile metadata, credential references, source content, and executable command text are absent from diagnostics.
```

## Risks Resolved By This Spec

- OpenSSH order and conditional semantics are not flattened into false equivalence.
- Executable `LocalCommand` behavior is never imported implicitly.
- Duplicate profiles are deliberate and require no hidden reconciliation state.
- Include traversal is deterministic and resource-bounded.
- Preview and commit use the same immutable candidate snapshot.
- The profile schema cannot hide arbitrary unsupported options or secrets.
- Diagnostics prove outcomes without exposing infrastructure metadata.

## Remaining Risks

- The implementation must validate supported quoting and escaping against fixture
  files without drifting into a complete OpenSSH interpreter.
- Filesystem identity differs across volumes; cycle prevention must fall back to
  standardized paths when stable resource identifiers are unavailable.
- The selected bounds may reject unusually large but valid user configurations;
  failure must remain explicit and non-mutating.
- Later `ssh.07` editing and `ssh.12` launch work must preserve this task's duplicate
  identity and isolated typed-option boundaries.

These are implementation and verification risks, not unresolved product decisions.

## Supersession: typed options and import boundary (2026-09-29)

The original allowlist and isolated-profile assumptions above are historical.
The typed editor and static importer now include `ProxyCommand`, `ConnectTimeout`,
`StrictHostKeyChecking`, one `UserKnownHostsFile`, and `LogLevel`. Import still
previews literal blocks without executing configuration commands. Saved profile
connections now let OpenSSH evaluate normal configuration and apply explicit typed
fields as overrides. See [ADR 29](../architecture-decisions/29-ssh-profile-storage-and-import.md#supersession-normal-openssh-configuration-on-connect-2026-09-29).
