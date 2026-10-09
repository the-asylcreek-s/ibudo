# Activity history and diagnostics completion evidence

Updated: 2026-10-09

Implemented in the existing Activity right sidebar. Implementation and verification were performed in the main checkout. The original report-first UI was rejected by the user; the October 9 overhaul replaces that presentation with readable event history. Runtime inspection below is engineering verification, not a claim of user design acceptance.

## Delivered behavior

- Activity opens to app-wide SQLite history across all outcomes. Rows show the stored human summary, outcome, category and time. Details start collapsed and expose available message, recovery guidance, diagnostic code, duration, exact time and action/event type.
- History begins with the latest 100 records. Load older activity expands the ordered prefix by 100. GRDB observation updates visible history and stops when history is hidden. Read failures retain prior rows with retry feedback.
- Summary/message fields are bounded and sanitized again for display, including old records. Legitimate diagnostic codes remain visible. Raw context identities, metadata dictionaries, remote payloads and terminal output are not rendered.
- Diagnostics is secondary within the same sidebar. Its sections start collapsed. Existing passive context reads, safe report copying, database/service summaries and lifecycle evidence remain available.
- Native workspace-tab windows share the app-wide store. There are no scope selectors, captured targets, separate windows, migrations or retention-policy changes.
- Activity reads/navigation/paging emit safe traces. Successful updates do not append activity rows. Read failures are deduplicated and correlated; explicit diagnostic copies retain their correlated activity events.
- Stable row accessibility identifiers distinguish duplicate summaries. The existing sidebar visibility gate and passive focus bookkeeping remain intact.

## Automated verification

Current logs are under `.build/verification/activity-overhaul/`.

| Check | Result | Log |
| --- | --- | --- |
| Storage history, diagnostics reads, presentation/redaction | 9 SwiftPM tests passed | `history-tests.log` |
| Panel/controller behavior | 9 tests passed | `panel-tests.log` |
| Owner/composition, failure deduplication and correlation | 6 tests passed | `owner-tests.log` |
| `just build-debug-app`, including final accessibility changes | Build succeeded | `debug-build.log` |
| Repository `swiftlint lint --no-cache --only-rule file_length` | Exit 0, 67 warnings, 0 serious violations, 1,385 files | `file-length.log` |
| `git diff --check` | Passed | Final workspace check |

Storage tests cover all outcomes, deterministic ordering, bounded and expanded prefixes under insertion, updates, active observation cancellation, and unavailable storage. Controller tests cover defaults, bounds, stale responses, prior rows after failure, retry, and retained diagnostic copy behavior. Projection tests retain useful prose and legitimate codes while removing recognized secret patterns.

Xcode used the shared `ibudo-dev` DerivedData, disabled coverage and serial execution. New source membership was regenerated through repository recipes. Independent plan, spec and quality reviews approved the correction. Spec and quality reviewers also approved the final accessibility changes.

## IbudoDebug runtime inspection

Only `com.ibudo.app.debug` was operated. The final Debug bundle was relaunched from shared DerivedData.

- Existing history began with 384 records spanning successes, failures, blocked operations and started events. Real rows were readable in the approximately 400-point sidebar.
- Expanded SSH failure details showed retry guidance, `remote_services_degraded`, duration and exact time.
- Loading older history expanded the observed prefix from 100 to 200 without resetting scroll position. A duplicate Git failure expanded reliably after adding stable accessibility identifiers, preserving `git_execution_unavailable` and retry guidance.
- An attempt to clear an already empty composer produced a new `Blocked` row immediately, without pressing Refresh. Its details showed `composer_empty_draft`. No terminal input was sent; the composer was returned to its original hidden state.
- Switching to Diagnostics showed collapsed sections. Copy displayed success. Copy and paste within one UI tool transaction confirmed the actual report and all sections reached a local Files search field, with no `/Users/` path. The temporary search query was cleared. Separate tool calls restore the user's previous clipboard, so the single transaction was necessary to inspect the copied value.
- Creating a copy event while Diagnostics was visible produced no history-update trace during that interval. Reopening Activity showed the new records. Files/Activity switching returned to history by default.
- Native Tab 2 displayed the same newest events created in Tab 1. Tab 1 was restored with its original terminal selected and Activity open at the top.
- Current trace evidence contains 4 history opens, 7 reads, 2 older-history requests, 1 live update, 3 diagnostics navigations, 1 return to history, 3 diagnostics opens/reads and 3 copies. All succeeded. History reads reached 200 records.
- Trace attributes contain only outcome, count and duration fields. All three copy activity records correlate to their spans. No `activity.history.*` activity rows were produced. The four new persisted records are three explicit copies and the blocked empty-composer operation.

Safe evidence summary: `.build/verification/activity-overhaul/ui-observability.json`.

## Retained diagnostics evidence

The original infrastructure checks remain under `.build/verification/activity-diagnostics-03/`. They establish safe action/provider/cwd/focus projections, writer health, remote lifecycle retention, actual generation ownership, and restore clearing. The registry fixture covers prepare, ready, exit, replacement and destroy; the real restore planner fixture verifies cleared live identities and registrations. The original report-first UI checks do not establish acceptance of the current activity presentation.

No live SSH reconnect or restore scenario was initiated during this overhaul. Recovery outcomes, empty/error history and cancellation are covered by automated fixtures; the existing Debug database had no `recovered` status row. Live storage failure was not induced by damaging Debug data. The full repository test suite was not run; focused relevant suites passed.

## Final PR readiness pass

The user accepted the Activity presentation and Foundation's full named relative timestamps. The final timestamp change uses the native `Date.RelativeFormatStyle` with no additional dependency or custom date rules; expanded details retain the exact date and time. The rebuilt Debug app displayed “4 hours ago” and “2 days ago”.

Independent correctness, reuse and efficiency reviews found no blocking issues across the complete tracked and new-file implementation. Fresh verification passed 37 relevant SwiftPM tests, 9 panel/controller tests, 13 sidebar descriptor tests and 6 runtime-owner tests, 65 tests total. Logs are under `.build/verification/activity-pr/`. The final file-length check passed with 67 warnings and no errors, and the whitespace check passed. No live SSH reconnect/restore or near-retention-limit performance test was added in this pass.
