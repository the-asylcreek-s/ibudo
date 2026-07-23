# Ibudo Changes Pane Native Data And WebKit Interaction Design

Date: 2026-07-21

Applies to: `git-changes.05: Changes Pane`

Status: Architecture direction approved; UI design intentionally deferred

## Decision Summary

The Changes pane will be a complete WebKit application backed by native Swift
state.

Native owns all application data and data operations. WebKit owns how the user
interacts with and views that data.

The boundary is:

```text
native -> WebKit
  versioned pane projections and bounded diff documents

WebKit -> native
  typed user intents
```

Native is the only authority for repository identity, Git state, diff data,
durable pane state, capabilities, freshness, mutations, persistence, errors,
and diagnostics. WebKit is the only owner of the regular Changes-pane
interaction surface and its presentation behavior.

This design does not introduce React, TanStack Query, Svelte Query, a network
server, or a second application-data cache in WebKit.

## Relationship To The Existing Changes Pane Design

This specification changes only the presentation-ownership and data-delivery
direction established by
`docs/specs/2026-07-20-ibudo-git-changes-05-design.md`.

It supersedes these earlier decisions:

- SwiftUI owns the regular Changes-pane toolbar.
- SwiftUI owns the regular Changes-pane status and feedback strip.
- WebKit is primarily an imperatively driven diff renderer.

It retains the existing `.05` feature boundary:

- the pane remains bound to its captured local repository;
- combined, unstaged, and staged source modes remain native data concepts;
- native Git services remain authoritative;
- file stage and unstage remain native mutations;
- diff documents remain source-neutral native contracts;
- WebKit receives repository-relative presentation paths and opaque action IDs;
- hunk mutation, discard, history, stash, branch, PR, remote Git, and watcher
  implementation remain outside `.05`.

When the two specifications conflict about Changes-pane UI ownership or bridge
shape, this later specification controls. The later UI specification will
define presentation without changing the ownership boundary settled here.

## Goals

- Establish one authoritative application-data store on the native side.
- Make WebKit the complete regular interaction surface for the Changes pane.
- Remove the current split between native controls and web-rendered content.
- Keep Git, filesystem, persistence, lifecycle, and safety decisions native.
- Make the bridge express pane data and user intent rather than visual
  instructions.
- Preserve last-safe content during refresh and failure.
- Keep multiple panes and other Git consumers consistent through shared native
  repository state.
- Preserve bounded, cancellable diff delivery for large documents.
- Allow the UI to be redesigned independently of Git correctness.

## Non-Goals

- Define the visual layout, styling, spacing, or component hierarchy.
- Decide file-rail placement, default visibility, or responsive behavior.
- Decide default file expansion, accordion behavior, or diff density.
- Design the toolbar, status presentation, empty states, or error visuals.
- Add new Git commands or change existing parsing and mutation semantics.
- Implement `git-changes.06` file watching or refresh coordination.
- Replace the native repository store with browser state.
- Add WebKit networking, HTTP endpoints, or a local server.
- Persist a browser-side query cache.
- Migrate the existing Svelte application to React.
- Implement this design.

## Ownership Rule

### Native Owns Application Data

Native owns every value that:

- represents Git or repository truth;
- authorizes or affects a Git operation;
- must survive pane or application restoration;
- must be shared with another pane or native consumer;
- participates in freshness, cancellation, or stale-result decisions;
- is required for diagnostics or recovery.

This includes:

- captured repository identity and absolute repository root;
- repository status and cached last-known-good state;
- diff source mode and acquired lane data;
- `DiffDocument`, `DiffFile`, `DiffHunk`, and `DiffLine` values;
- file-rail rows, status, counts, pending state, and action eligibility;
- selected file and other durable pane state;
- document, request, generation, and projection identities;
- loading, refreshing, pending, ready, clean, unavailable, failure, and
  degraded states;
- stable failures and retry eligibility;
- opaque file-action lookup and validation;
- mutation ordering and completion;
- refresh triggers, coalescing, and cancellation;
- session persistence and restoration;
- bounded diagnostics and activity records.

Native may persist WebKit-defined restore values, but persistence does not give
native ownership of their visual meaning.

### WebKit Owns Interaction And Presentation

WebKit owns:

- all regular Changes-pane controls;
- layout and responsive composition;
- how native phases, failures, capabilities, and pending states appear;
- file-rail and diff presentation;
- expansion, collapse, focus, scrolling, and keyboard behavior;
- search and filtering interactions;
- selection rendering and copy affordances;
- transient DOM and renderer state;
- accessibility structure inside the web surface;
- emission of typed user intents.

Transient browser state that has no domain, sharing, safety, or restoration
meaning does not need to round-trip through native. If an interaction must be
restored or affect another consumer, WebKit emits a typed state intent and
native stores the validated value.

WebKit must not:

- execute Git or filesystem operations;
- receive or construct absolute repository paths;
- decide whether a mutation is safe or eligible;
- construct pathspecs, patches, or Git commands;
- treat locally changed presentation state as committed application data;
- infer that a mutation succeeded before native confirms it;
- run independent repository watchers or freshness timers;
- maintain an authoritative Git cache.

## Native Store Model

The native model has two scopes.

### Repository Scope

`GitRepositoryStore` remains keyed by canonical repository identity and owns
shared repository truth. It serves the Git sidebar, Changes panes, and future
Git consumers without requiring each WebView to reacquire the same state.

Repository scope owns:

- last-known-good Git snapshots;
- freshness metadata;
- active refresh identity;
- mutation and refresh coordination;
- repository-wide invalidation.

### Pane Scope

Each Changes pane owns a native projection keyed by pane content ID. It combines
captured identity, durable pane intent, current repository data, active diff
source, pending operations, presentation capabilities, and failure state.

Pane scope owns:

- captured repository identity;
- selected source mode;
- selected file;
- durable file-rail and renderer restore values;
- current request, generation, document, and projection revision;
- last-safe document;
- current pane phase and inline failure;
- opaque action IDs valid for the current document generation.

Closing a pane cancels its in-flight work, removes its action lookup, releases
its renderer subscription, and leaves shared repository state intact.

## Web-Facing Pane Projection

Native publishes a versioned `ChangesPaneProjection`. The exact Swift and
TypeScript declarations belong in the implementation plan, but the contract
must contain these semantic groups:

```text
ChangesPaneProjection
  protocol version
  pane content ID
  opaque repository ID
  repository display label
  projection revision
  request ID
  document ID
  generation
  source mode
  selected repository-relative file
  phase
  stale/current content state
  summary
  file-rail snapshot
  capabilities
  pending operation state
  stable failure
  renderer restore values
```

The projection must not contain the captured absolute repository root, raw Git
output, Git commands, environment values, or unbounded source text.

Native revisions are monotonic within one pane lifetime. WebKit accepts only a
projection that matches the live pane identity and is newer than its current
revision. A restored or recreated WebView begins a new subscription and
receives the latest native projection without relying on browser persistence.

## Diff Document Delivery

Diff documents may be too large for one bridge message. The existing bounded
document lifecycle remains:

```text
beginDocument
appendItems
appendItems
completeDocument
```

The lifecycle becomes part of the pane-projection protocol rather than an
imperative instruction to reproduce a native layout.

Every document delivery carries the pane content ID, request ID, document ID,
generation, projection revision, and sequence. WebKit commits a document only
after the complete sequence arrives and all identities still match the current
projection.

A newer projection or generation cancels the previous delivery. WebKit must
discard late fragments. Native keeps the last-safe completed document active
while a replacement is loading or refreshing.

Initial implementation should continue sending complete immutable document
generations. It should not introduce granular diff deltas unless later runtime
evidence shows they are necessary.

## Subscription Lifecycle

The WebKit application does not fetch from a network endpoint and does not own
revalidation policy.

The lifecycle is:

1. The WebKit shell loads and announces readiness.
2. It subscribes using its native-provided pane content ID and protocol version.
3. Native immediately publishes the latest pane projection.
4. Native streams the referenced diff document when required.
5. Native publishes later revisions after refreshes, mutations, restoration,
   or shared repository changes.
6. WebKit renders each accepted revision and emits interaction intents.
7. Pane close or WebView release terminates the subscription and renderer
   resources.

The subscription is push-driven from native state. WebKit may request a manual
refresh, but it does not decide when repository data has become stale.

## User Intent Contract

WebKit sends typed intents rather than mutating application data locally.

Native-affecting intent families include:

- select source mode;
- select file;
- update durable file-rail or renderer restore state;
- request manual refresh;
- invoke an opaque file action;
- request a native clipboard or system integration operation when required;
- retry a failed native operation.

Every native-affecting intent carries the current pane content ID, projection
revision, document ID, and generation required to reject stale interaction.
File mutations carry only an opaque action ID issued by the current native
projection.

Web-only interactions such as hover, animation, temporary focus movement, and
non-persisted expansion do not require a native intent.

Native acknowledges an accepted intent by publishing resulting state. WebKit
must not fabricate successful domain state. It may show immediate local press,
focus, or disabled feedback while awaiting the native projection.

## Refresh And Revalidation

Native owns all refresh and revalidation decisions.

Refresh triggers include the existing restore, manual refresh, and mutation
completion flows. Future file, index, and HEAD watchers from `git-changes.06`
will update the same native repository store and pane projections rather than
introducing a second WebKit refresh system.

During refresh:

- native retains and republishes the last-safe document as stale or refreshing;
- WebKit keeps that data visible and presents the native phase;
- native coalesces duplicate repository work;
- generation and ownership checks reject stale results;
- successful completion publishes a new current revision;
- failure publishes a stable error while retaining last-safe content when one
  exists.

There is no WebKit polling interval, focus-triggered browser refetch, or
browser-owned time-to-live policy.

## Mutation Flow

File stage and unstage follow this sequence:

1. WebKit emits the current opaque file-action ID.
2. Native validates pane, document, generation, path identity, eligibility,
   and pending state.
3. Native publishes a pending projection.
4. Native serializes and executes the mutation through the existing
   repository operation queue.
5. Native refreshes affected repository and diff state.
6. Native publishes the resulting current projection or a stable failure.

WebKit may change interaction feedback immediately, but it does not optimistically
rewrite file status, counts, action eligibility, or diff content.

## Failure And Recovery

Native failures are application data and appear in pane projections. They use
stable bounded codes plus safe user-facing messages. Raw Git output and absolute
paths do not cross the bridge.

Web rendering failures remain WebKit-originated events. Native records the
failure and may publish a degraded projection or recreate the renderer according
to the existing bounded recovery policy.

If the WebKit application cannot load, crashes repeatedly, or fails protocol
negotiation, native presents a minimal host-level unavailable/retry fallback.
That fallback is not a second regular Changes-pane UI.

After WebView recreation, the new web application subscribes to native state
and receives the latest safe projection and document. Recovery does not depend
on a browser-side cache.

## Security Boundary

The existing bundle-only WebKit security model remains.

- The web application loads only allowlisted bundled assets.
- It cannot navigate externally or fetch runtime resources.
- It receives no absolute repository root.
- It receives repository-relative display paths only.
- File actions remain opaque native-issued IDs.
- Native validates every intent against the current pane and document identity.
- The renderer and file tree have no repository or filesystem access.

## Migration From The Current Implementation

The implementation should preserve the existing native Git and renderer
foundations while changing composition.

Retain:

- `GitRepositoryStore`;
- `GitChangesDiffService` and native parsers;
- `GitRepositoryMutationService` and `GitOperationQueue`;
- captured `ChangesPaneContext` identity;
- `ChangesPaneRuntimeModel` safety, generation, mutation, and last-safe state;
- source-neutral diff contracts;
- bounded document streaming and renderer lifecycle;
- typed renderer intents and opaque file actions;
- native persistence, diagnostics, and recovery.

Change:

- evolve `ChangesPaneRuntimeModel` into the publisher of one web-facing pane
  projection;
- replace the SwiftUI regular toolbar and status shell with a WebView host plus
  host-level failure fallback;
- deliver repository label, source mode, phase, summary, capabilities, pending
  state, and stable failures to WebKit;
- route regular Changes-pane controls through typed WebKit intents;
- treat the Svelte bundle as a Changes application rather than only a renderer;
- remove renderer-specific presentation duplication as part of the later UI
  implementation;
- keep one native application-data cache and ordinary Svelte reactive state.

No React or query-library migration is required.

## Alternatives Rejected

### Keep The Current Split SwiftUI And WebKit Surface

This keeps native controls above a web renderer, but it divides interaction
ownership, forces related state through two presentation systems, and produced
the current duplicated and collapsed composition.

### Add TanStack Query Or Another Browser Cache

This would duplicate freshness, cancellation, stale state, and cache semantics
already required natively. Query caches would also be isolated per WebView while
repository truth must be shared across panes and native consumers.

### Make Native A Stateless Git RPC Layer

This would move freshness and coordination into each WebView, duplicate Git
work across panes, weaken shared state, and make watcher and restoration
behavior harder to keep consistent.

## Verification Requirements

Implementation must prove:

- native remains the only authoritative application-data store;
- the regular Changes pane is fully operable inside WebKit;
- SwiftUI does not retain a parallel regular toolbar or status presentation;
- a fresh WebView subscription receives the latest native projection;
- projections and document fragments reject stale pane, request, document,
  generation, revision, and sequence identities;
- refresh preserves last-safe content and publishes native phase changes;
- file mutation publishes pending state, validates opaque authority, refreshes
  native truth, and then publishes the result;
- two panes observing one repository do not require independent browser caches
  or duplicate authoritative Git state;
- WebView recreation restores from native state without browser cache
  persistence;
- WebKit cannot access Git, the filesystem, absolute repository paths, or
  external network resources;
- renderer failure reaches native diagnostics and bounded recovery;
- existing Git service, mutation, persistence, and renderer tests remain valid;
- new contract, hosted-WebKit, stale-revision, lifecycle, and multi-pane tests
  cover the changed boundary.

## UI Design Handoff

The next UI discussion may decide:

- information hierarchy;
- toolbar composition;
- file-rail behavior;
- diff expansion and navigation behavior;
- summary and status placement;
- loading, empty, stale, pending, failure, and degraded presentation;
- responsive behavior and visual styling.

Those decisions must preserve this architecture: native owns all application
data, and WebKit owns how the user interacts with and views that data.

## Completion Boundary

This architecture direction is satisfied when the Changes pane is one coherent
WebKit application subscribed to versioned native pane projections, all regular
interactions flow back as typed intents, native remains the only application-data
authority, and no second WebKit query cache or parallel SwiftUI interaction
surface remains.
