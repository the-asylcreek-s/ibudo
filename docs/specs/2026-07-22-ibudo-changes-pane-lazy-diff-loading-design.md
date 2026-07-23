# Changes Pane Lazy Diff Loading Design

Date: 2026-07-22

## Goal

Make Changes-pane diff work proportional to what the user chooses to inspect.
Opening a pane loads changed-file metadata, while expanding a file accordion
loads that file's diff on demand. Readable text is never replaced by a fallback
because of its byte count, file count, line count, or maximum line length.

## Decisions

### Metadata-first refresh

A Changes-pane refresh acquires repository status for the captured repository
and active source mode. It builds the complete file rail, file-level action
eligibility, summary metadata, and collapsed file headers without acquiring or
parsing whole-repository patch content.

The existing presentation threshold remains:

- 20 files or fewer present every collapsed file accordion.
- 21 files or more present the selected collapsed file accordion and open the
  Files panel by default.

This threshold controls presentation only. It does not classify content or
trigger diff acquisition.

### Expansion-triggered acquisition

Expanding an unloaded accordion emits a typed request containing its
repository-relative path. Native code accepts the request only when the pane,
captured repository, source mode, request, document, generation, and path still
match the current Swift-owned snapshot.

An accepted request runs a path-scoped Git diff for the active source mode.
Untracked files use the same validated repository-relative path boundary. The
result replaces the unloaded file metadata with structured hunks without
recreating the pane or WebView.

While the request is running, the accordion remains expanded and exposes a
loading state. Duplicate expansion requests for the same current file are
coalesced. Collapsing a loading accordion does not invalidate the result; a
completed result remains available if the file is expanded again.

### Generation-scoped retention

Successfully acquired file content remains in the current pane generation so
collapse and re-expansion are immediate. Manual refresh, source-mode changes,
successful file mutations, retry, pane close, and generation replacement
cancel obsolete file requests and discard retained diff content.

Selection does not acquire diff content. It only changes which collapsed file
is presented in focused-file mode. Expansion is the sole demand signal.

### No content-size rejection

Remove render-policy limits based on:

- retained source bytes;
- file count;
- line count;
- maximum single-line bytes;
- total delivered-document bytes; and
- bounded text prefixes caused only by those limits.

Tracked and untracked readable text remains eligible for structured parsing
regardless of size. A single line larger than the normal bridge batch target is
delivered intact rather than converted into a metadata or raw-patch fallback.

The bridge retains ordered, acknowledged batches and an item-count yield point
to keep delivery cancellable and give the main actor opportunities to run.
Batch sizing is a scheduling mechanism, not a content acceptance policy. An
individual semantic item that exceeds the target is sent alone.

Binary files, malformed patches, unavailable content, Git failures, and
cancelled or superseded requests retain explicit fallbacks because those are
content or lifecycle states rather than size classifications.

## Architecture

Swift remains authoritative for captured repository identity, source mode,
status truth, file rows, selected path, Git acquisition, action eligibility,
generation ownership, and lifecycle. WebKit remains authoritative only for
accordion presentation and emits validated demand intents.

The native data flow is:

```text
status refresh
  -> metadata document and file rail
  -> collapsed accordion presentation
  -> expand intent for one current path
  -> path-scoped Git acquisition and parsing
  -> generation-checked document replacement
  -> acknowledged WebKit delivery
```

The source-neutral renderer continues to accept complete documents from other
callers. Lazy acquisition is a Changes-pane workflow and does not give the web
renderer repository paths, Git commands, or mutation authority beyond the
validated typed path intent.

## State And Lifecycle

Each current file is in one of these content states:

- `unloaded`: metadata exists and expansion may request content;
- `loading`: one current acquisition is in flight;
- `loaded`: structured content or a non-size fallback is retained; or
- `stale`: retained content remains visible during refresh but cannot become
  current without generation reconciliation.

Only current-generation results may mutate the document. Superseded or
cancelled results are ignored. Loading state is cleared on success, failure,
cancellation, generation replacement, and release.

File actions remain available from metadata. A successful stage or unstage
starts the existing refresh path, invalidates loaded content, and requires a
later expansion to acquire the new diff truth.

## Error Handling

- A path absent from the current Swift-owned rail is rejected without Git
  execution.
- A duplicate current request joins the existing loading state rather than
  starting another process.
- Git timeout, command failure, malformed output, binary content, or missing
  untracked content produces a file-local readable fallback.
- Failure to load one file does not degrade other file rows or discard their
  loaded content.
- Refresh, mode change, mutation, pane close, and release cancel obsolete file
  acquisitions and prevent late delivery.
- Renderer failure preserves the existing native degraded/retry behavior.

## Verification

Automated coverage must prove:

- initial Changes-pane refresh executes status acquisition without a
  whole-repository diff command;
- both the 20-file and 21-file presentations begin with unloaded collapsed
  accordions;
- selecting a file does not acquire its diff;
- first expansion emits one validated demand intent and one path-scoped Git
  request;
- duplicate expansion while loading does not start another Git request;
- collapse and re-expansion reuse current-generation loaded content;
- refresh, source-mode change, mutation, and close cancel or invalidate loaded
  content and in-flight requests;
- stale, mismatched, malformed, and unknown-path intents cannot execute Git or
  mutate current content;
- one file's failure remains local;
- tracked and untracked fixtures beyond the former byte, file, line, and
  maximum-line limits remain readable rather than size-bounded;
- an individual line larger than the bridge batch target is delivered intact;
- acknowledged batches remain ordered, cancellable, and main-actor yielding;
- renderer schema, generated bundle, and app-bundled assets remain in parity.

Real debug-app verification must confirm:

- opening a Changes pane displays file headers without preloading diff content;
- expanding a file shows a loading transition and then its diff;
- reopening a loaded file is immediate;
- switching files does no diff work until expansion;
- a long-line fixture renders its complete line; and
- the interaction remains acceptable with a repository containing more than
  20 changed files.

## Exclusions

- CSS or visual redesign.
- Pagination, Load more controls, or user-configurable size preferences.
- Repository-wide eager patch acquisition retained as a hidden warm-up.
- Persisting loaded diff content across pane generations or app launches.
- New hunk mutation authority, discard behavior, watchers, or downstream Git
  workflows.

## Acceptance

The work is complete when Changes-pane refresh is metadata-first, accordion
expansion is the only trigger for path-scoped diff acquisition, loaded content
is retained only for the current generation, readable text is not rejected or
truncated by content-size budgets, transport remains ordered and cancellable,
focused automated checks pass, and the real debug app is ready for user-owned
interaction acceptance.
