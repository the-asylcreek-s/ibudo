# Changes Pane State Synchronization Design

Date: 2026-07-22

## Goal

Make the Changes pane responsive without weakening native Git authority. WebKit
updates interaction state immediately, Swift persists and validates it
asynchronously, and native changes update only the renderer surfaces that depend
on them.

## Problem

The current renderer protocol splits a document into `beginDocument`,
`appendItems`, and `completeDocument`, but that is transport fragmentation rather
than state isolation. A Changes document still contains pane status, summary,
file-rail state, selected-file state, restore state, and file content. Most
same-generation changes call the full render path.

Consequently, selection, filtering, visibility, pending actions, failures, and
one loaded file can replace unrelated renderer state. `beginDocument` temporarily
clears files and replaces the rail, producing visible waiting states and
redundant adapter updates.

## Ownership

### WebKit live interaction state

WebKit updates these values without waiting for Swift:

- selected file and focused accordion;
- file-rail filter and visibility;
- accordion expansion;
- sidebar width, tree expansion, scroll, hover, and focus;
- the immediate `Loading diff…` state after expansion; and
- immediate pending presentation for an invoked file action.

Selected file, filter, and visibility are durable shared values. WebKit sends
typed intents after applying them locally. Swift validates and persists the
latest accepted value. A normal accepted write does not echo a full snapshot
back to WebKit. Native commands and reconciliation may send a narrow correction.

Accordion expansion, sidebar width, tree expansion, scroll, hover, and focus are
WebKit-only presentation state.

### Swift domain state

Swift remains authoritative for:

- captured repository, request, document, and generation identity;
- source mode and refresh lifecycle;
- Git file rows, status, statistics, action identifiers, and action eligibility;
- summary, capabilities, pending operations, and failures;
- file acquisition, loaded diff content, and unavailable fallbacks; and
- cancellation, supersession, recovery, and persistence.

Swift-originated changes use typed narrow updates. WebKit never fabricates Git
content or mutation authority.

## Delivery Model

### Bootstrap and generation replacement

The existing acknowledged full-document delivery remains for:

- initial pane bootstrap;
- a successfully acquired new refresh generation;
- source-mode replacement;
- retry after unavailable initial content; and
- WebKit content-process recovery.

A refresh keeps the previous generation visible while Swift revalidates it. A
phase or stale-state change does not itself clear or redeliver the document.

### Same-generation state update

A same-generation Changes-pane update carries only:

- the current pane projection;
- document options when capabilities or stale state changed; and
- a file-rail snapshot only when rail data or a native correction changed it.

Applying this update must not mutate the renderer file collection, accordion
collapse state, Pierre adapter content, or Trees rows when those fields are
absent. Updating the rail must atomically replace the bridge file-action
allowlist.

### File replacement

Bootstrap gives Pierre one collapsed metadata-only item for every presented
file. The item has its stable file identifier, path, status, and statistics,
but no hunks or lines. Load state remains adapter-owned rather than becoming
diff content.

One loaded file is delivered through a file-replacement transaction:

```text
begin file replacement
  -> acknowledged file fragments
  -> complete file replacement
```

Fragments retain the existing ordered, cancellable delivery behavior and do not
introduce a content-size limit. WebKit stages fragments separately and updates
the existing Pierre item atomically on completion. The item keeps its identity
and virtualized position, removes its loading annotation, receives parsed hunks,
and opens without an implicit focus request. Other files, pane status, Files
rows, and accordion state remain unchanged.

Pierre's custom header requests unloaded content on first expansion and ignores
duplicate requests while loading. The same item shows one file-level
`Loading diff…` annotation until the targeted replacement or file-local failure
arrives. It must not expose the document-level `Waiting for diff content` state
during this transaction.

## State Reconciliation

WebKit-originated durable intents carry a monotonically increasing interaction
revision for their state family. Swift ignores an older selection, filter, or
visibility intent that arrives after a newer one. Normal acceptance updates the
durable Swift mirror without sending an acknowledgement-driven UI refresh.

Swift sends a narrow correction when native navigation, restore, validation, or
repository reconciliation chooses a different value. A correction updates only
the corresponding WebKit state.

## Recovery

The native runtime handle applies every accepted pane-state update and completed
file replacement to its cached document before delivery. Content-process
recovery therefore reconstructs the latest Swift state with one full document,
even though ordinary interaction used narrow messages.

An incomplete file-replacement transaction is discarded by WebKit. Recovery
replays the complete native cached file or its prior unloaded state; partial
fragments never become visible.

## Contract Simplification

The bootstrap projection must not duplicate live state across unrelated fields.
The file rail remains document metadata, selection restoration remains restore
hints, and the Changes projection owns pane status. Same-generation messages are
split by intended renderer surface rather than by transport phase.

The source-neutral diff renderer retains full-document delivery. Narrow
Changes-pane operations are additive and do not give generic diff callers Git or
pane-state authority.

## Error Handling

- Stale request, document, generation, sequence, and interaction revisions are
  rejected before mutation.
- A rejected optimistic intent may be corrected from Swift without replacing
  unrelated state.
- File-replacement fragments must match the declared file identity and preserve
  unique hunk and line identifiers.
- File acquisition failure updates only that Pierre item with a readable
  file-level annotation.
- Renderer delivery failure keeps the existing degraded and recovery behavior.
- File-action identifiers remain accepted only while present in the current
  Swift-provided rail.

## Verification

Automated coverage must prove:

- row selection immediately changes the focused accordion and persists to Swift
  without a document render or Trees rows update;
- rapid selection, filter, and visibility intents cannot persist out of order;
- native selection correction changes the selected row and focused accordion
  without replacing files or rail rows;
- filtering and visibility update immediately without document delivery;
- pane phase, failure, summary, capability, and pending-operation updates do not
  replace file content;
- a rail-only update does not update Pierre;
- file expansion shows one `Loading diff…` state;
- metadata-only, loading, rendered, and failure states retain one Pierre item
  identity and no standalone fallback card;
- file replacement supports multiple acknowledged fragments and changes only
  the target file;
- no document-level waiting state appears during selection or file replacement;
- file-action allowlists change atomically with rail updates;
- stale updates and incomplete replacement transactions cannot mutate current
  state;
- recovery replays the latest patched pane state and loaded files; and
- generic full-document renderer delivery remains unchanged.

Real IbudoDebug verification must confirm the same behavior with more than 20
changed files and must use the canonical `just build-debug-app` output.

## Exclusions

- Visual or CSS redesign.
- Moving Git parsing or mutation authority into WebKit.
- Persisting loaded diff content across generations or launches.
- Applying this protocol to browser or terminal panes.
- Replacing full-document bootstrap or recovery delivery.

## Acceptance

The work is complete when WebKit interactions are immediate, Swift remains the
durable and domain authority, same-generation updates affect only dependent
surfaces, full document delivery is limited to bootstrap, generation replacement,
and recovery, focused automated checks pass, and the canonical IbudoDebug app
passes manual interaction verification.
