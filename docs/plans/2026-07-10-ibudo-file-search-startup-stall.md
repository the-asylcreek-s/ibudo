# File Search Startup Stall Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Prevent restored file-search indexes from beachballing the app during startup.

**Architecture:** Coalesce concurrent reconciliation requests and reuse the successfully published snapshot for later requests targeting the same selected root. Reduce the remaining single snapshot cost by hydrating validated persisted fields and reusing one timestamp formatter per read. Record bounded runtime traces for reconciliation disposition and stored-row query/materialization timing.

**Tech Stack:** Swift 6, Swift concurrency, GRDB, XCTest, Swift Testing, Xcode, SwiftPM.

**Source Spec:** `/private/tmp/ibudo-file-search-startup-stall-handoff.md`

---

## File and ownership map

- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift` — owns selected-root reconciliation and in-flight work.
- Test: `IbudoTests/FileSearchRuntimeTests.swift` — proves concurrent identical reconciliation performs one snapshot load.
- Modify: `IbudoStorage/FileSearch/FileSearchIndexStore.swift` — owns stored record decoding.
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexStoreSwiftPMTests.swift` — proves large snapshot materialization remains bounded.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift` — connects storage measurements to the existing runtime trace recorder.
- Preserve: `IbudoAppShell/FilePreview/FilePreviewMarkdownRenderedView.swift` — unrelated active experiment.

## Task 1: Coalesce identical reconciliation

**Goal:** Concurrent and later startup calls for the same root identity reuse one successful load while target changes continue independently.

**Contract Delta:** Simultaneous identical targets are coalesced, and later identical requests reuse the successfully published snapshot until target lifecycle changes or a successful reset invalidates it. Different roots, failed loads, cancellation, stale-result rejection, rebuilding, and searching retain current behavior.

**Required Evidence:** Add component tests that start several concurrent calls and repeat calls after the first completes, expecting one load. Run them first and confirm the current implementation fails, then run `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests` after the fix.

**Replan If:** A storage mutation path outside this runtime requires reloading an unchanged target without first invalidating the published target.

## Task 2: Bound stored snapshot materialization

**Goal:** A single large stored snapshot no longer spends seconds constructing formatters and recalculating persisted path metadata for every record.

**Contract Delta:** Timestamp parsing reuses one formatter within a storage operation, and validated stored record fields hydrate the domain record directly. Stored schema, timestamp encoding, corruption rejection, sort order, limits, and search behavior remain unchanged.

**Required Evidence:** Add a storage regression that seeds and reads a representative large root and asserts a generous upper bound that fails with per-row formatter construction. Run it first and confirm failure, then run `swift test --filter FileSearchIndexStoreSwiftPMTests` after the fix.

**Replan If:** Formatter reuse does not reduce the measured single-load cost below two seconds or introduces concurrency safety issues.

## Task 3: Original launch verification

**Goal:** Verify the original restored database scenario is responsive without reset or cleanup.

**Required Evidence:** Run `just build-debug-app`, launch the shared DerivedData `IbudoDebug.app`, sample during startup, and record CPU settle time, window responsiveness, reconciliation count, query/materialization time, and sampled stacks. Run `rg -n '\[DEBUG-' Ibudo IbudoStorage` and remove all temporary instrumentation.

**Do Not Change:** No database reset, Markdown/preview edits, unrelated storage redesign, commit, staging, or PR work.

**Replan If:** More than one identical snapshot enters GRDB, the main actor still waits longer than two seconds, or CPU remains elevated after the single snapshot completes.

## Task 4: Persist bounded startup traces

**Goal:** Future startup regressions show reconciliation fan-out and stored snapshot cost in the existing runtime trace file without temporary instrumentation.

**Contract Delta:** Each selected-root reconciliation records one completed span with a `loaded`, `coalesced`, `reused`, `failed`, or `stale_discarded` disposition. Actual stored-record reads record row count, SQL duration, and materialization duration. Root metadata uses the existing diagnostics-safe representation. No per-record traces, raw file contents, or additional storage dependencies are introduced.

**Required Evidence:** Add component coverage proving loaded, coalesced, and reused dispositions are bounded to one span per request. Add storage coverage proving one measurement is emitted with the fetched row count and nonnegative timings. Run the focused tests red before implementation and green afterward, then verify emitted production trace records from a clean launch.

**Replan If:** The existing `RuntimeTraceRecorder` cannot represent durations and counts without adding a reverse dependency from `IbudoStorage` to `IbudoDiagnostics`.

## Final verification

- `swift test --filter FileSearchIndexStoreSwiftPMTests`
- `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests`
- `just build-debug-app`
- Original launch measurement and 5-second `sample`
- Inspect `runtime.trace.ndjson` for reconciliation dispositions and stored-read timing fields
- `git diff --check`
- Confirm only scoped files plus the preserved Markdown experiment are dirty.
