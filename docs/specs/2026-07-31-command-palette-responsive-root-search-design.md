# Responsive Command Palette Root Search

**Status:** Approved for implementation
**Date:** 2026-07-31

## Context

Typing `branch` into the command palette visibly delayed the final characters even though the final branch-only result set was small. Runtime traces showed that every non-empty Root Search query took roughly 52–63 ms, while the empty query took about 5 ms. The final `branch` query was one of the fastest queries, so Git branch matching is not the expensive operation.

The command palette currently handles an AppKit text-change callback by synchronously rebuilding Root Search results on the main actor. That rebuild includes file candidate scoring over the current file-index snapshot and blended result ranking. The dedicated file-search panel uses the same index but performs query work asynchronously, which explains why its input remains responsive.

Runtime acceptance of the asynchronous implementation exposed a presentation regression. Once a query had no non-file matches, each input published an empty preliminary result before file scoring completed roughly 50–60 ms later. The list visibly cleared and repainted even though text input remained responsive.

## Goal

Keep command-palette text input responsive while preserving the current Root Search result semantics across actions, files, branches, SSH profiles, snippets, workspaces, tabs, and tmux targets.

## Non-goals

- Special-case or separately debounce Git branch results.
- Reduce the file candidate or visible result limits to hide the synchronous cost.
- Replace the existing file index.
- Change fuzzy matching, section ordering, usage weighting, or action availability policy.
- Add speculative prefix caches.

## Required behavior

1. A text-change callback stores the new query without replacing the last accepted result presentation, and it does not score file-index records synchronously.
2. Each non-empty query creates a new search generation and cancels the previous generation.
3. Search inputs are captured as an immutable snapshot on the main actor.
4. File candidate scoring and final Root Search ranking run away from the main actor.
5. Results publish on the main actor only when all of these still match:
   - palette session generation;
   - search generation;
   - normalized query;
   - captured action-context identity.
6. A result from a cancelled or superseded search never replaces current results.
7. Empty-query population may remain synchronous because the observed path is already fast and bounded.
8. Source invalidations while the palette is open rerun the current query through the same generation rules without clearing accepted results.

## Activation safety

Results from the previous query remain visible while current file-inclusive search is pending. They are presentation-only: they cannot dispatch or open secondary actions until current results publish.

Pointer activation uses a distinct controller path and is ignored while a search is pending. It validates that the rendered row identity still matches the current row at that index before dispatching, and it never creates the queued activation intent reserved for Return.

If Return is pressed while file-inclusive search is pending, the controller records one activation intent for that generation. After current results publish, the intent activates the selected current result. The intent is discarded if the query changes, the palette closes, the session changes, or the search produces no enabled selection.

Secondary-action presentation follows the same rule: stale rows cannot open an action list for a newer query.

## Design

### Main-actor snapshot

The production search composition schedules background evaluation without changing the accepted presentation. The asynchronous operation captures:

- the `RootSearchQuery` and `RootSearchContext`;
- non-file source rows whose availability depends on live application state;
- the canonical file-search root and the current immutable file record snapshot;
- usage scores required by blended ranking;
- a bounded, privacy-safe trigger label.

Capturing the file records uses copy-on-write value semantics. No mutable runtime store or AppKit object crosses the concurrency boundary.

### Background evaluation

A sendable Root Search evaluator:

1. scores the captured file records with the existing `FileSearchQueryService` behavior;
2. converts accepted records into the existing file Root Search rows;
3. combines file and non-file rows;
4. runs the existing `RootSearchEngine` with the captured usage scores and limits;
5. returns sections plus bounded timing metadata.

The evaluator does not read live application state. Cancellation is checked before file scoring, before blended ranking, and before returning.

### Controller lifecycle

The controller owns one pending search task and a monotonically increasing search generation.

- `open`: starts a new palette session and populates the empty query.
- `updateQuery`: cancels the old task, increments the generation, resets selection, clears any older activation intent, retains accepted results, and schedules the file-inclusive query.
- `refreshResultsIfOpen`: reruns the current query as a new generation.
- `close`: cancels the task and invalidates pending publication and activation.
- `deinit`: cancels outstanding work.

The production composition observes the captured workspace tab's file-search root and immutable candidate-record cache. A root or cache replacement while the palette is open calls `refreshResultsIfOpen`, so the normal source-refresh generation rules supersede in-flight work and refresh accepted results without polling.

The existing synchronous search dependency remains available for controller-level tests and non-production composition. Production uses the asynchronous dependency for non-empty queries.

## Diagnostics

`palette.search.initial` measures empty-query population, and `palette.search` measures the cancellable file-inclusive evaluation.

Allowed `palette.search.initial` attributes:

- `query.length`;
- `palette.section_count`;
- `palette.row_count`.

Allowed `palette.search` attributes:

- `query.length`;
- `search.trigger`: `open`, `input`, or `source_refresh`;
- `search.result`: `evaluated`, `cancelled`, or `failed`;
- `search.snapshot_ms`;
- `search.file_ms`;
- `search.rank_ms`;
- `search.file_record_count`;
- `search.result_count`.

The query text, file paths, branch names, action titles, and repository paths are not recorded.

## Verification

Focused automated coverage must prove:

- `updateQuery` returns before a suspended asynchronous search completes;
- a later query cancels and supersedes an earlier query;
- a late earlier result cannot publish over the latest result;
- closing and reopening the palette invalidates an earlier session result;
- accepted rows remain visible while the next generation is pending;
- stale visible rows cannot dispatch or open their action list;
- a pointer callback from an older rendered result cannot dispatch a newer row at the same index;
- Return during a pending search activates only the accepted current generation;
- source refreshes use the same generation protection;
- a file-search root or candidate-cache replacement supersedes pending work and refreshes the open palette;
- empty-query behavior remains synchronous;
- production file scoring receives the current file-index snapshot and preserves existing ranking semantics;
- initial and asynchronous trace spans contain exactly their approved attribute keys and no raw query or result data.

Manual acceptance in `IbudoDebug`:

1. Open the palette in a repository with a populated file index.
2. Type `branch` at normal speed and confirm every character appears immediately.
3. Repeat with a file query and an action query.
4. Continue typing after file-only results appear and confirm the list does not clear between keystrokes.
5. Type a query and press Return immediately; confirm only the current query's selected result activates.
6. Inspect `runtime.trace.ndjson` and confirm cancelled intermediate generations and one published final generation without raw query data.

## Success criteria

- Text entry is no longer coupled to file scoring or blended ranking.
- Accepted results remain visually stable until one current-generation replacement is ready.
- Search results retain the current ordering and availability behavior.
- Stale work cannot publish or dispatch.
- Traces distinguish empty-query population from background file scoring and ranking.
