# Ibudo SSH 07 Design

Date: 2026-07-16
Task: `ssh.07: SSH Profiles Panel And Profile Editing`

## Brainstorm Result

No further user-facing clarification is needed before planning.

`ssh.07` replaces the SSH right-sidebar placeholder with the app-global place to
find, filter, create, edit, duplicate, delete, import, and launch saved SSH profiles.
The panel projects only locally provable OpenSSH process state. It does not add
credentials, trust UI, prompt detection, secret insertion, nested groups, inherited
settings, or remote capabilities.

The selected design keeps the profile list in the existing sidebar and presents the
structured editor in a sheet. It deepens the existing profile runtime snapshot rather
than creating another store or picker. The existing Root Search profile rows, import
preview, profile launch action, manual picker, and first-class SSH pane lifecycle stay
authoritative.

This specification supersedes ADR 29's remaining successful-connection recency and
connection-state presentation language. Recency becomes a locally factual last
profile-pane launch timestamp. The legacy successful-connection field remains inert
and is not reinterpreted. It also supersedes ADR 29's stale-import presentation
requirement. Source provenance remains informational: `ssh.07` performs no source-
staleness detection, source watching, or reconciliation. A stale-import state requires
a separately scoped synchronization or source-monitoring decision and is deferred.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.05` through `ssh.12`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for the current dependency state.
- `docs/specs/2026-07-11-ibudo-ssh-06-design.md`, its plan, completion evidence, and
  current profile/import implementation.
- `docs/specs/2026-07-16-ibudo-ssh-09-design.md`, its plan, completion evidence, and
  current launch-identity and process-lifecycle implementation.
- ADR 16 for right-sidebar scope and state, ADR 29 for profile ownership, ADR 32 for
  launch identity, and ADR 34 for OpenSSH protocol ownership.
- Current right-sidebar, Snippets panel, Git panel, profile runtime snapshot, profile
  store, Root Search source, action registry, runtime composition, and workspace-pane
  lifecycle seams and tests.
- Relevant patterns in local Zed and Muxy references, Apple search-field guidance,
  and current OpenSSH exit-status documentation.

## Decision

Use one app-global runtime projection shared by the SSH panel and Root Search:

```text
SSHProfileStore
  -> SSHProfileRuntimeSnapshot
     -> SSHProfilesPanelModel
     -> SSHProfileRootSearchSource(valid profiles only)

workspace/profile-backed SSH panes
  -> profile UUID + SSHProcessState counts
  -> SSHProfilesPanelModel

panel/editor intent
  -> typed SSH action
  -> SSHProfileStore transaction or existing SSH launch/import path
  -> snapshot refresh
```

The app shell receives models, presentation state, action dispatch closures, and
refresh callbacks. It does not read or write SQLite directly. The store remains the
only profile writer.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Persistent sidebar list with editor and import sheets | Selected | Satisfies the catalog's visible app-global management surface, keeps search and status continuously discoverable, and gives the structured editor enough space without replacing the established sidebar. |
| Command-palette-first profile manager | Rejected as the primary surface | Root Search is strong for keyboard launch but cannot clearly expose favorites, tags, recency, invalid rows, editing, and multi-pane process state together. It remains a projection over the same snapshot and actions. |
| Settings-first manager with a thin sidebar launcher | Rejected | A settings editor has room, but splitting discovery and management would leave the required SSH sidebar incomplete and create two ownership surfaces. |
| Inline editing inside the narrow sidebar | Rejected | The typed option set, ordered identity files, environment values, tags, provenance, and executable `LocalCommand` disclosure are too dense for the established 240-380 point sidebar width. |

The selected design borrows the separate editor-sheet mechanic visible in Muxy and
the query-plus-hidden-alias matching visible in Zed. It does not copy their connection
testing or connected/failed labels because Ibudo does not own those protocol facts.

## Scope

Included:

- Replace the SSH placeholder with an app-global SQLite-backed profiles panel.
- Preserve valid rows, invalid rows, initial loading, refresh failure, empty, and
  no-results states in one runtime projection.
- Search display name, address, username, imported alias, and flat tags.
- Filter by favorite and one or more flat tags.
- Show favorite state, tags, last-launch-attempt recency, and locally proven process
  state.
- Create, edit, repair eligible invalid profiles, duplicate, delete, import, connect,
  and manual-connect through typed actions.
- Add atomic store mutations with optimistic profile-revision checks, including
  valid-revision recovery, plus opaque invalid-row deletion-token checks.
- Add a distinct last-profile-launch-attempt timestamp without changing profile
  revision.
- Keep the existing Root Search profile launch projection current after mutations.
- Keep profile metadata and executable command text out of diagnostics.
- Add automated evidence plus user-owned final visual and interaction verification.

Excluded:

- Credential creation, credential-purpose links, Keychain state, missing-credential
  presentation, or secret insertion. Those belong to `ssh.08` and `ssh.10`.
- Host-key management, trust badges or dialogs, prompt detection, terminal-output
  classification, askpass, or authentication-state inference.
- Connected, authenticated, remote-ready, or remote-shell-success labels.
- A test-connection action. Connect launches the existing visible OpenSSH terminal.
- Nested groups, inherited settings, smart folders, arbitrary raw directives, export,
  OpenSSH-config synchronization, source-staleness detection, source watching, or
  source reconciliation.
- Jump hosts, proxies, forwarding, agent forwarding, certificates, security keys,
  startup snippets, or remote commands beyond the existing typed option allowlist.
- Automatic retry, reconnect, polling, or connection history.
- The ADR 16 Open as Pane invocation. `ssh.07` delivers the required right-sidebar
  surface and reusable app-global model, preserving ADR 16's accepted future behavior
  that opens global SSH management as a pane without delivering that invocation here.
- Remote helper, Files, Git, Ports, browser, or tool capability behavior.

## Completed-Task Routing

| Completed owner | Required routing |
| --- | --- |
| `ssh.06` | Use `SSHProfileStore`, complete non-secret profile contracts, strict typed-option boundaries, and the existing `ssh.import_openssh_config` chooser and preview. Do not parse or write user OpenSSH config from the panel. |
| `ssh.09` | Use `.profile(...)` launch identity, `ssh.connect_profile`, immutable launch snapshots, and the six-state local process lifecycle. Do not infer protocol state. |
| `app-shell.02` and ADR 16 | Render inside the existing app-global SSH mode in the shared right-sidebar host. Sidebar visibility and active mode stay per workspace tab; SSH query, filter, and selection stay app-global. Keep that app-global model reusable by ADR 16's accepted future Open as Pane behavior, but do not add the invocation in `ssh.07`. |
| `command-system.03` | Register and dispatch every mutation and launch through the action registry. Keep Root Search as the existing direct profile-launch surface. |
| `activity-diagnostics.02` | Reuse bounded trace envelopes and redaction. Profile metadata, identifiers, paths, tags, aliases, option values, and drafts remain absent. |

`ssh.07` unblocks `ssh.08` and `ssh.10`. It must leave a clear panel extension seam
for later credential rows and actions without adding placeholder credential behavior
now.

## App-Global Runtime Projection

Deepen the current valid-only `SSHProfileSearchRuntimeStore` into one profile runtime
owner. Its public snapshot distinguishes:

```text
SSHProfileRuntimeSnapshot
  initialLoading
  loaded(validProfiles, invalidProfiles)
  refreshFailed(lastSafeSnapshot?)
```

Rules:

- A loader error is not converted to an empty profile list.
- Invalid store rows remain visible to the panel instead of being discarded.
- Invalid rows with recoverable UUIDs receive the same current profile-backed pane-state
  counts by UUID as valid rows. Deleted profiles have no panel row.
- Root Search derives only current valid profiles from the same snapshot.
- Initial loading shows a loading state. A later refresh keeps the last safe rows and
  presents a bounded retryable error instead of replacing them with an empty state.
- Generation checks reject stale overlapping refresh results.
- Profile changes notify the panel, Root Search, and any future consumers. A single
  overwriteable observer is not sufficient.
- Initial app startup, successful import, and successful CRUD mutation refresh the
  shared projection. No polling or filesystem watcher is added.
- Query, filters, and selected profile are one in-memory app-global presentation
  state. They are not written to profile rows or session payloads.
- Sidebar visible/collapsed state and active mode continue through each workspace
  tab's existing `RightSidebarTabState`.

## Search, Filtering, And Ordering

The panel and Root Search share one case-insensitive profile matching policy for:

- display name;
- address;
- username;
- imported literal host alias;
- flat tags.

Root Search keeps its established port matching and `Connect to #{displayName}` row
contract. The panel query does not need a separate port-only match because the port is
shown with the endpoint and is not a catalog search criterion.

Panel filtering uses:

- a Favorites-only toggle; and
- a tag picker whose selected tags are OR-matched, then AND-combined with the query
  and Favorites toggle.

With no query or filters, valid profiles are ordered by favorite first, then
`lastLaunchAttemptAt` descending, then display name using localized case-insensitive
order, then UUID as the deterministic tie-breaker. Profiles without recency sort after
dated profiles. Invalid rows appear in a separate invalid-profile section and never
participate in normal result ordering.

Search and filtering operate on the in-memory snapshot. Typing does not query SQLite.

## Truthful Recency

Add a nullable `lastLaunchAttemptAt` profile field and matching additive SQLite
column. Its user-facing label is **Last launch attempt**.

Update it only after `ssh.connect_profile` successfully creates a first-class
profile-backed SSH pane. This proves that Ibudo accepted and created the launch
context; it does not claim that `execve` succeeded, the network connected, trust was
accepted, authentication succeeded, or a remote shell started.

Recency rules:

- A failed or unavailable pane-creation action does not update recency.
- Later OpenSSH launch failure or exit does not erase the accepted launch timestamp.
- Manual picker launches do not update a profile.
- Recency updates do not increment `profileRevision` or change the user-edit
  `updatedAt` timestamp.
- Concurrent updates retain the latest timestamp.
- A recency write failure does not close or fail the already-created SSH pane. It
  records a bounded local failure and leaves the previous recency value visible.
- The legacy `lastSuccessfulConnectionAt` field and column remain untouched for
  compatibility. They are not copied, displayed, sorted, or backfilled into
  `lastLaunchAttemptAt`.
- `lastLaunchAttemptAt` is profile metadata and is excluded from immutable pane launch
  snapshots, session payloads, diagnostics, and Activity Events.

## Local Process-State Projection

Process status is derived from current pane state, never persisted on the profile.
Scan profile-backed SSH pane contexts across all app workspaces and group them by
profile UUID. Manual SSH panes do not contribute.

Each valid profile row and invalid profile row with a recoverable UUID receives counts
for every non-zero `SSHProcessState` currently held by matching pane contexts:

```text
notStarted
launching
running
exited
cancelled
launchFailed
```

Rules:

- Every current profile-backed pane contributes exactly one state.
- Multiple panes are represented as counts; the UI does not collapse them into one
  fabricated connection state.
- A profile with no current pane says **No open panes**.
- Confirmed close removes the pane context, so its profile resolves to **No open panes**
  when no other matching pane remains. The panel retains no cancellation or process
  history.
- Labels use process language such as **Launching**, **Process running**, **Exited**,
  **Cancelled**, and **Launch failed**.
- `running` means only that the local OpenSSH process is alive.
- Terminal output, exit `255`, duration, and profile metadata never change the state
  classification.
- Pane creation, lifecycle transitions, close, restore, and workspace changes
  invalidate the process summary without reloading SQLite.
- Editing a profile does not mutate existing panes. Those panes keep their immutable
  launch snapshot and remain associated with the same profile UUID.
- Invalid profile rows remain non-connectable, non-duplicable, and absent from Root
  Search even while showing exact current pane-state counts by UUID.
- Deleting a profile removes its row, including any process summary, but does not close,
  relabel, or rewrite an existing pane created from that profile.

## Store Mutation Contracts

Add typed, transactional `SSHProfileStore` operations for create, update, duplicate,
delete, recovery save, and launch-recency recording.

### Create

- Generate a fresh UUID and revision `1` inside the store transaction.
- Use one commit timestamp for `createdAt` and `updatedAt`.
- Start with no provenance, credential links, successful-connection timestamp, or
  last-launch-attempt timestamp.
- Persist the complete validated non-secret draft and ordered child values atomically.
- When the draft enables `PermitLocalCommand` with a non-empty `LocalCommand`, require
  executable-command acknowledgement bound to that exact validated command-bearing
  draft before the create reaches storage.
- Duplicate names and destinations remain allowed.

### Update

- Require profile UUID and expected revision.
- Re-read inside the write transaction and refuse a missing or stale revision.
- When the validated draft introduces, enables, or changes an enabled non-empty
  `LocalCommand`, require executable-command acknowledgement bound to that exact draft
  and expected base profile revision before the update reaches storage. An unchanged
  previously confirmed command, disabling it, or removing it remains exempt.
- Preserve UUID, `createdAt`, source provenance, credential links, and both recency
  fields unless the operation explicitly owns one of them.
- Atomically rewrite the editable scalar and ordered child values, increment revision
  exactly once, and set `updatedAt` to the commit timestamp.
- A conflict leaves the row unchanged and asks the editor to reload the latest value.
- Existing SSH panes continue using their captured revision and launch snapshot.

### Duplicate

- Require source profile UUID and expected source revision.
- Re-read one current valid source profile inside the transaction and reject a missing
  row or revision mismatch as stale without creating a copy.
- Create a fresh UUID, revision `1`, and create/update timestamps.
- Copy display, destination, authentication, identity-file, supported-option, tag,
  and favorite fields.
- Copying a profile whose `PermitLocalCommand` is enabled and whose `LocalCommand` is
  non-empty requires executable-command acknowledgement bound to the expected source
  revision and exact enabled command snapshot being copied. The transactional revision
  check prevents a concurrent source change from authorizing different executable
  behavior.
- Clear source provenance and both recency fields because the copy was not imported
  or launched.
- Create no credential links. `ssh.08` owns any later credential-aware duplication
  behavior.
- Do not open a connection automatically.

### Delete

- Require profile UUID plus expected revision for a valid profile, or profile UUID plus
  opaque invalid-row snapshot token for an invalid profile.
- Bind explicit action confirmation to that exact target and version.
- Re-read inside the write transaction and reject a revision or invalid-row-token
  mismatch as stale without deleting anything.
- Delete the profile and its owned SQLite child rows in one transaction.
- Missing or concurrently deleted rows produce a stale-result outcome and refresh.
- Never edit source OpenSSH files.
- Do not close existing panes or delete any Keychain item. Credential deletion policy
  remains owned by `ssh.08`.

### Favorite toggle

- Require profile UUID and expected revision.
- Re-read inside the transaction, change only `isFavorite`, increment revision once,
  and update `updatedAt`.
- Preserve launch recency and every other profile and child value.
- A stale revision leaves the row unchanged and refreshes the shared projection.

### Invalid-profile recovery

The existing invalid result exposes only UUID and bounded reason codes. For a row with
a valid stored revision, add a bounded non-secret recovery-draft read path so the
editor can repair recognized editable fields without handing unchecked database
values directly to SwiftUI.

- Apply hard field and collection read bounds before creating the recovery draft.
- Preserve UUID and represent the valid stored revision in an opaque recovery snapshot
  token for optimistic conflict detection.
- Dispatch eligible recovery through a typed recovery-save action variant carrying
  profile UUID, opaque recovery snapshot token, and a validated recovery draft to the
  recovery-save store operation. The store re-checks the valid revision-bound token
  transactionally.
- Show the same editable fields as an ordinary profile and mark fields whose stored
  values could not be represented safely.
- Offer recovery editing only when the stored revision is valid and all other non-
  editor-owned metadata is safely representable. Treat an invalid stored revision as
  unsafe non-editor-owned metadata: the row may remain visible with bounded guidance
  and current pane-state counts by recoverable UUID, but recovery editing and saving
  are unavailable. Offer Delete or Re-import instead and do not invent replacement
  revisions, timestamps, or metadata.
- Saving requires a fully valid profile and launch snapshot.
- Saving recovery when `PermitLocalCommand` is enabled and `LocalCommand` is non-empty
  always requires fresh executable-command acknowledgement, even when the bounded
  recovered command text appears unchanged.
- Increment the valid stored revision exactly once.
- Preserve `createdAt`, `lastSuccessfulConnectionAt`, and `lastLaunchAttemptAt`, and
  set `updatedAt` to the recovery commit timestamp.
- Preserve valid source provenance and opaque credential links. If any timestamp,
  provenance, credential-link data, or other non-editor-owned metadata cannot be
  represented safely, offer Delete or Re-import rather than clearing it or inventing
  replacement metadata.
- Invalid profiles cannot connect, duplicate, or appear in Root Search until repair
  succeeds. An invalid profile row with a recoverable UUID still shows exact current
  profile-backed pane-state counts by UUID.

All mutation failures leave the previous profile and child rows unchanged.

## Typed Action Boundary

Reuse these existing actions:

- `ssh.import_openssh_config`;
- `ssh.connect_profile`;
- `ssh.open_new_pane_modal` for manual connect.

Add typed profile actions for:

- `ssh.open_create_profile_modal` to open a fresh create-profile editor;
- `ssh.create_profile`;
- `ssh.edit_profile` to resolve the latest profile and open its editor intent;
- `ssh.update_profile`;
- `ssh.recover_profile` to carry profile UUID, valid-revision-bound opaque recovery
  snapshot token, and a validated recovery draft to the recovery-save store operation;
- `ssh.duplicate_profile`;
- `ssh.delete_profile` with confirmation; and
- `ssh.set_profile_favorite`.

Action IDs follow the existing `ssh.<verb>_<object>` namespace. Exact draft payload
encoding, including the private representation of the recovery variant, remains a
planning choice that must follow the action registry's strongest existing
bounded-payload pattern. Each descriptor must validate its applicable identity,
expected revision, valid-revision-bound recovery token, or invalid-row deletion token,
field types, collection bounds, and
when required, target/version-bound confirmation before a store call. Create and
update descriptors reject direct dispatch when a required executable-command
acknowledgement is absent or does not match the exact validated command-bearing draft;
update additionally binds it to the expected base profile revision. The duplicate
descriptor requires source UUID and expected source revision and binds any required
acknowledgement to that revision and the exact enabled command snapshot being copied.
The recovery descriptor also rejects rows without a valid stored revision and enforces
its required fresh acknowledgement. These checks occur at the typed action/dispatcher
boundary before storage so callers cannot bypass them by dispatching actions directly.

The app shell manages transient sheet presentation after the create or edit action
dispatches its intent. Opening Create, saving, duplicating, deleting, favoriting,
importing, profile connecting, and manual connecting never call storage or pane
creation directly; they dispatch the typed actions above.

Successful mutations refresh the one profile runtime snapshot, which updates both
the panel and open Root Search results. Failed mutations keep the editor or
confirmation context visible with bounded recovery copy.

## Panel And Editor Experience

### Sidebar panel

The SSH mode renders:

- a compact toolbar with title, Create, Import, and Manual Connect affordances;
- a search field at the top of the searchable content;
- compact favorite and tag filters;
- valid profile rows; and
- a separate invalid-profile section when needed.

Each valid row shows, within available width:

- favorite state and display name;
- `username@address:port`, omitting only an absent username and showing effective port
  `22` when the stored port is nil;
- bounded flat tags with an overflow count;
- **Last launch attempt** recency when present; and
- exact non-zero local process-state counts or **No open panes**.

Each invalid profile row with a recoverable UUID also shows exact non-zero local
process-state counts or **No open panes**, while keeping Connect and Duplicate
unavailable and remaining absent from Root Search. Deleted profiles have no row.

Connect is the primary row action. Edit, Duplicate, and Delete are secondary row or
context-menu actions. Favorite is directly toggleable. No row says Connected,
Authenticated, Trusted, Online, Ready, or equivalent.

Explicit content states are:

- initial loading;
- refresh failure with Retry and last-safe rows when available;
- no profiles, with Create and Import entry points;
- no search/filter results, with a clear-filters action;
- valid rows;
- invalid profile rows; and
- every process state currently represented by retained panes through the per-row count
  projection.

### Editor sheet

Create and edit use a separate sheet over the current main window. Basic fields appear
first and advanced typed options use disclosure to keep the initial form readable.

Editable fields are:

- display name, address, optional username, and optional port;
- authentication mode and ordered identity-file paths;
- flat tags and favorite state;
- `IdentitiesOnly` and `AddKeysToAgent`;
- ordered `SetEnv` name/value pairs; and
- `PermitLocalCommand` with `LocalCommand`.

The editor does not expose credential links. Valid source provenance is read-only and
informational. It does not produce a fresh or stale classification. Editing an
imported profile does not inspect, watch, edit, or reconcile its source file.

Validation uses the existing profile limits and additionally proves that a profile
launch snapshot can be constructed. Authentication mode remains consistent with
identity references: zero paths means agent/default, one means identity-file, and
multiple means interactive. The editor does not persist arbitrary raw SSH options.

Introducing, enabling, or changing a non-empty `LocalCommand` requires explicit
confirmation that OpenSSH can execute the command locally after connection. Saving an
unchanged previously confirmed command does not repeat the confirmation. Disabling or
removing it needs no high-risk confirmation. Create and update confirmation is valid
only for the exact validated command-bearing draft being saved; update confirmation is
also valid only for the expected base profile revision.

Duplicate requires that acknowledgement whenever it copies an enabled, non-empty
command pair, and the acknowledgement is valid only for the expected source revision
and exact enabled command snapshot copied. Eligible invalid-profile recovery always
requires fresh acknowledgement when its saved result enables a non-empty command,
regardless of whether bounded recovered text appears unchanged.

Save remains disabled or returns inline field errors until the draft is valid. A
store error or revision conflict keeps the user's draft visible. Cancel never mutates
the profile.

## Failure And Recovery

- Initial load failure is distinct from an empty store.
- Refresh failure preserves the last safe snapshot and offers Retry.
- Invalid profiles are visible but non-connectable, non-duplicable, and absent from Root
  Search. Rows with recoverable UUIDs still show exact current pane-state counts.
- Editor validation errors are field-specific and do not dispatch a mutation.
- Mutation failure leaves SQLite unchanged and preserves the draft or confirmation.
- Revision, recovery-save-token, or invalid-row deletion-token conflict reloads only
  after user acknowledgement; it never overwrites the user's draft silently.
- Import continues through the existing chooser and preview. Success refreshes the
  shared snapshot; cancel and failure preserve current rows.
- A stale Root Search or panel connect re-resolves the current profile before launch.
- Profile edits and deletion do not mutate already-created SSH panes.
- OpenSSH process exits remain unclassified beyond the six local states.
- There is no automatic retry or background connection test.

## Diagnostics And Privacy

Allowed diagnostic facts are limited to:

- operation name;
- result or local failure code;
- bounded valid/invalid/result counts;
- whether a refresh used a last-safe snapshot;
- duration; and
- local process-state transition names where already owned by `ssh.09`.

Diagnostics, Activity Events, crash metadata, and completion artifacts exclude:

- profile UUIDs and revisions;
- display names, addresses, usernames, aliases, ports, and tags;
- source paths and provenance;
- identity-file paths;
- environment names and values;
- `LocalCommand` text;
- credential references or secrets;
- last-launch-attempt timestamps; and
- editor drafts, action payload values, or terminal bytes.

Profile mutations do not add a second SSH lifecycle event taxonomy.

## Tests And Verification Evidence

### SwiftPM contract and model tests

- Search matches display name, address, username, imported alias, and tags.
- Favorite and tag filters compose with query semantics.
- Ordering is favorite, last-launch-attempt recency, localized name, then UUID.
- Invalid rows stay separate from valid results and Root Search while rows with
  recoverable UUIDs receive exact current pane-state counts by UUID.
- Multi-pane process aggregation counts every state currently represented by retained
  pane contexts without connected or authenticated aliases. Confirmed close removes
  the pane and leaves no cancellation history in the panel.
- Editor draft validation covers every field, bound, authentication/identity mapping,
  launch-snapshot construction, create/update `LocalCommand` confirmation transitions
  including unchanged, disabled, removed, enabled, and changed commands, revision-bound
  duplicate acknowledgement, and fresh recovery acknowledgement.
- Panel model covers loading, failed-with-cache, empty, no-results, valid, invalid,
  and process-state presentation.
- Panel and editor models treat source provenance as informational and expose no source-
  staleness state.

### SwiftPM storage tests

- Additive migration preserves existing profiles and does not backfill legacy
  successful-connection timestamps.
- Create produces a fresh UUID, revision `1`, atomic child rows, and no provenance,
  credentials, or recency.
- Update checks expected revision, increments once, preserves non-owned fields, and
  rolls back every scalar and child write on failure.
- Concurrent update and favorite-toggle conflicts do not overwrite newer edits.
- Duplicate requires source UUID plus expected source revision, transactionally rejects
  a mismatch as stale, and creates a fresh independent identity with the settled copied
  and cleared fields only after any required revision-and-command-snapshot-bound
  executable-command acknowledgement.
- Delete requires target/version-bound confirmation, accepts the expected revision for
  valid rows or invalid-row snapshot token for invalid rows, rejects mismatch as stale,
  cascades owned child rows, and preserves other profiles.
- Recovery reads are bounded and unavailable when the stored revision is invalid.
  Eligible typed recovery saves carry UUID, a valid-revision-bound opaque snapshot
  token, and validated draft through the action registry to a transactionally
  conflict-checked store operation without exposing unchecked values.
- Recovery editing is unavailable when the stored revision is invalid or any other
  non-editor-owned metadata cannot be represented safely. A successful repair
  increments the valid stored revision once, preserves `createdAt`,
  `lastSuccessfulConnectionAt`, and `lastLaunchAttemptAt`, and sets `updatedAt` to the
  recovery commit timestamp.
- Last-launched recording is monotonic, does not change revision or `updatedAt`, and
  survives database reopen.
- Diagnostic stores contain none of the profile metadata sentinels.

### SwiftPM command tests

- CRUD, eligible typed invalid recovery, favorite, import, connect, and manual-connect
  descriptors are registered with the intended context and payload schemas.
- Invalid IDs, revisions, recovery tokens, drafts, or confirmation are rejected before
  storage; an invalid stored revision cannot dispatch recovery saving.
- Direct `ssh.create_profile` and `ssh.update_profile` dispatch rejects missing or
  mismatched executable-command acknowledgement for every acknowledgement-requiring
  transition. Update also rejects acknowledgement bound to a different expected base
  revision, while unchanged previously confirmed, disabled, or removed commands remain
  exempt.
- Delete confirmation must match the target and expected revision or invalid-row
  snapshot token.
- Duplicate rejects a stale expected source revision and rejects copying a profile with
  enabled `PermitLocalCommand` and non-empty `LocalCommand` unless acknowledgement
  matches that source revision and exact command snapshot; eligible recovery requires
  fresh acknowledgement for the same saved condition even when recovered text appears
  unchanged.
- Existing `ssh.connect_profile` still re-resolves a current valid profile and uses
  `.profile(...)` identity.
- Existing manual connect still routes through `.manual(...)` and native OpenSSH
  config semantics.

### Focused component and runtime evidence

- Selecting SSH mode replaces the placeholder with the real panel while preserving
  per-tab sidebar presentation behavior.
- One app-global query/filter/selection state is shared across sidebar presentations.
- Initial load, refresh failure, Retry, empty, no-results, invalid, and cached-refresh
  behavior are distinct.
- Create, edit, typed recovery, duplicate, delete, favorite, import, connect, and
  manual-connect route through the action dispatcher and refresh the shared snapshot
  where required.
- Open Root Search results refresh after successful profile mutation or import.
- Successful profile pane creation records last-launch-attempt recency; unavailable pane
  creation and manual launch do not.
- Multiple profile panes across workspaces project exact local state counts.
- Invalid profile rows with recoverable UUIDs project the same exact current counts
  while remaining non-connectable, non-duplicable, and absent from Root Search; deleted
  profiles have no row.
- Invalid rows expose recovery editing only when the stored revision is valid and all
  other non-editor-owned metadata is safely representable; otherwise they expose
  Delete or Re-import. Successful recovery increments the valid stored revision,
  preserves owned timestamps as specified, and never invents replacement metadata.
- Confirmed close removes its pane from the projection and leaves **No open panes** when
  no matching pane remains, without retaining cancellation history.
- Editing or deleting a profile leaves existing pane launch snapshots and lifecycle
  unchanged.
- Terminal output and exit `255` never change panel state classification.
- Captured runtime traces and Activity Events contain only allowlisted bounded facts.

No network SSH server, production credential, or host-key fixture is required to
prove panel CRUD and projection behavior. Existing `ssh.09` live OpenSSH evidence
continues to own protocol-interaction acceptance.

## UI Verification Ownership

Automated verification owns data correctness, action routing, refresh propagation,
search/filter behavior, revision conflicts, truthful process projection, recency,
eligible invalid-row recovery, invalid-revision fallback, and privacy.

The user owns final visual and interaction verification of:

- panel density and readability at supported sidebar widths;
- search and filter affordances;
- favorite, tag, recency, and multi-pane state readability;
- create/edit sheet field order and advanced disclosure;
- invalid-profile guidance and recovery copy;
- `LocalCommand` warning clarity;
- delete confirmation;
- loading, empty, no-results, and failure presentation;
- connect, manual-connect, import, and editor flow; and
- perceived responsiveness.

Passing model or component tests does not substitute for that signoff.

## Exit Criteria

`ssh.07` is complete only when evidence proves:

```text
The SSH sidebar lists SQLite-backed valid and invalid profiles and no longer renders the pending placeholder.
Search covers display name, address, username, imported alias, and flat tags from an in-memory snapshot.
Favorite and tag filters are app-global, while sidebar presentation remains per workspace tab.
Favorites, flat tags, truthful last-launch-attempt recency, and exact local process-state counts are visible.
Create, update, duplicate, delete, favorite, import, connect, and manual-connect route through typed actions.
Direct create/update action dispatch cannot bypass exact-draft executable-command acknowledgement, and update acknowledgement is bound to the expected base profile revision; unchanged previously confirmed, disabled, or removed commands remain exempt.
Eligible invalid recovery routes UUID, a valid-revision-bound opaque snapshot token, and validated draft through a typed action to transactionally conflict-checked storage.
Duplicate requires profile UUID plus expected source revision, rejects stale source state transactionally, and binds any executable-command acknowledgement to that revision and exact enabled command snapshot copied.
Invalid recovery is offered only when the stored revision is valid and all other non-editor-owned metadata is safely representable; repair increments that revision once, preserves createdAt and both recency timestamps, sets updatedAt to the recovery commit timestamp, and never invents replacement metadata.
An invalid profile with an invalid stored revision may remain visible with bounded guidance and current pane-state counts by recoverable UUID, but offers only Delete or Re-import rather than recovery editing or saving.
Eligible invalid recovery enforces its specified executable LocalCommand acknowledgement before storage.
Delete confirmation is bound to profile UUID and expected revision or opaque invalid-row snapshot token, and stale mismatch changes nothing.
Profile connect uses the existing first-class SSH pane lifecycle with immutable .profile(...) identity.
Manual connect preserves the existing picker and native OpenSSH config behavior.
Existing panes do not adopt later profile edits and are not closed by profile deletion.
Process and recency language never claims remote connection, trust, authentication, or shell milestones.
Invalid rows with recoverable UUIDs show exact current profile-backed pane-state counts while remaining unavailable to Connect, Duplicate, and Root Search; deleted profiles have no row.
Initial loading, refresh failure, empty, no-results, invalid, and every process state currently represented by retained panes are explicit; confirmed close leaves no cancellation history.
Credential creation, purpose links, Keychain state, and secret insertion remain absent.
Profile metadata and action values are absent from diagnostics and Activity Events.
Source provenance remains informational; ssh.07 performs no source-staleness detection, watching, reconciliation, or stale-import presentation.
Final visual and interaction verification is accepted by the user.
```

## Risks Resolved By This Spec

- Prevents an empty-looking panel from masking a load failure or invalid rows.
- Prevents Root Search and the sidebar from drifting into separate profile stores.
- Replaces unprovable successful-connection recency with one locally factual event.
- Prevents multiple panes from being collapsed into a false connection state.
- Preserves immutable live-pane behavior across profile edit and deletion.
- Keeps the narrow sidebar usable by moving structured editing into a sheet.
- Preserves strict typed OpenSSH configuration and explicit executable-command
  disclosure.
- Keeps credential and protocol ownership outside `ssh.07`.

## Remaining Risks

- The profile runtime must observe pane lifecycle across all workspace stores without
  introducing polling or duplicating pane ownership.
- A bounded recovery draft for a row with a valid stored revision must be useful enough
  to repair editable corruption while never handing unbounded database values to the
  UI.
- The action payload representation must remain bounded without leaking profile data
  through generic trace hooks.
- Dense tags, recency, and multi-pane counts may require visual iteration at the
  minimum sidebar width; final acceptance remains user-owned.

These are implementation and verification risks, not unresolved product decisions.

## References

- [Apple Human Interface Guidelines: Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields)
- [OpenBSD `ssh(1)` exit status](https://man.openbsd.org/ssh#EXIT_STATUS)
- `/Users/asyl/Documents/muxy/Muxy/Views/Settings/RemoteDevicesSettingsView.swift`
- `/Users/asyl/Documents/muxy/Muxy/Views/Settings/RemoteDeviceEditorSheet.swift`
- `/Users/asyl/Documents/zed/crates/recent_projects/src/remote_servers.rs`
- `/Users/asyl/Documents/zed/crates/recent_projects/src/remote_servers/filter.rs`
