# Ibudo remote Git completion

Date: 2026-09-29. Plan: [Remote Git and repository controls](../plans/2026-09-29-remote-git.md)

## Completed behavior

Existing Git workflows now run locally or on the selected SSH repository's host.
Acceptance covered this Mac, `coder-adapt-backend`, and `coder-connect-hub` using
disposable repositories under each machine's Documents directory.

- A CWD inside a repository selects its enclosing repository. A non-Git parent
  discovers only direct child repository roots, including valid `.git` files,
  sorts them alphabetically, and defaults to the first. A valid explicit choice
  is retained within the same context. Selection never changes the terminal CWD.
- The repository name, slash, and searchable repository picker appear only for
  direct children of a non-Git parent, including a parent with one repository.
  Inside a repository, the identity control shows the branch only. Empty contexts
  hide the repository, branch, network, and commit footer.
- Changes and History remain selected when switching repositories through the
  picker. Captured Changes panes keep their original repository and source owner.
- The panel places tabs and actions above expanding content, with repository,
  branch, network, and commit controls at the bottom. Branches have a separate
  searchable picker. Existing network actions share a primary button and dropdown;
  the staged-commit button sits in the message area. No new commit modes were added.
- Picker rows show a yellow dot for all known uncommitted changes, including
  added/untracked, modified, deleted, and conflicted files. Clean repositories have
  no badge; unknown or failed status shows a question mark. Accessibility preserves
  the detailed status descriptions.
- Individual-file, folder, and bulk stage/unstage work remotely, including literal
  pathspec handling. Pending controls update after authoritative readback without
  waiting for a later watcher event.
- Tracked/untracked diffs, commits, branches, history, stash, Fetch, Pull, Push,
  and Publish use the selected repository's execution binding. Remote GitHub/`gh`
  workflows remain unavailable; existing local GitHub behavior is preserved.

## Architecture and ownership

Repository identity includes its endpoint; legacy records decode as local. Remote
paths never use Mac filesystem canonicalization. Connection receipts belong to
request lifetime. Immutable bundles bind services, mutations, and captured reads
to their source and host; remote execution cannot fall back locally.

The dedicated Git helper capability runs Git directly with argv and stdin. It
preserves approved environment, caller output limits, deadlines, cancellation,
and command-start evidence. Transport frames add no total diff-size ceiling.
Narrow file access supports untracked content and administrative-path checks;
stash patch application uses stdin.

Local FSEvents remain in use. Visible remote demand uses bounded polling through
the existing refresh coalescer. Verified discovery starts a serial branch and
working-tree status pass, selected repository first, using the shared cache.
Unselected siblings refresh on a five-second sweep after the preceding sweep
finishes. History, stash, and diffs remain demand-driven.

Picker selection reuses the latest verified discovery for that tab, validates
the selected root, and publishes its matching execution bundle and cached status.
Source changes, tab closure, reconnect, and superseding requests invalidate stale
work. Ordinary CWD changes still require discovery. A failed Git channel can be
replaced for a later independent request. After reconnect or session restore,
Changes prefers its original source, then can recover through one live shell
with the identical saved SSH launch identity and a verified matching repository.
Ambiguous connections and different profiles remain unavailable; the captured
repository and in-flight operation receipts never follow another source.
Interrupted mutations are never replayed; uncertain outcomes require readback.

## Traces and Activity

Request and operation IDs correlate discovery, selection, command execution,
refresh, reconciliation, and terminal outcomes. Remote Git/action diagnostics
omit remote paths, host aliases, launch/session identities, credentials, commit
messages, payloads, and raw stderr. Failure Activity is deduplicated.

Successful Changes connection recovery emits
`git.changes_pane.connection_recovered` in traces and Activity, with the Changes
pane and replacement source pane IDs. IbudoDebug verification covered session
restore and source closure followed by reconnect at the original directory;
the existing pane recovered automatically in both cases.

The final broad live audit inspected 5,549 Git/GitHub/action spans and found no
protected remote values. Twelve tested mutation/network dispatches each produced
one successful terminal Activity record. Original-source exit produced one
automatic-refresh failure Activity despite repeated retries. Existing local
stage/unstage/commit success behavior remains trace-only. This is a bounded
Git/action audit, not a claim that all historical or terminal-provider logs are
free of contextual information.

## Zed research

Zed informed compact controls, retained selection/cache, and asynchronous sibling
status. Ibudo uses its existing identity, service, refresh, and ownership contracts.
No Zed code was copied. Transport research distinguished framing/buffer capacity
from caller output limits, avoiding an arbitrary remote diff cap.

Recorded warm picker resolution fell from 120–128 ms to 44–48 ms locally; remote
returns took 119–136 ms including validation. These are context-publication spans,
not frame-latency guarantees. Cold status still requires its initial refresh.

## Acceptance and verification

Recorded app acceptance and independent Git readback established:

| Scenario | Mac | adapt-backend | connect-hub |
| --- | --- | --- | --- |
| Enclosing/direct-child discovery, picker, empty state | Passed | Passed | Passed |
| Diffs, commit, branch creation, Publish, Fetch/Pull, Push | Passed | Passed | Passed |
| History and stash workflows | Passed | Passed | Passed |
| File, folder, bulk stage/unstage and pending-control completion | Passed | Passed | Passed |
| Sibling status, repository-control visibility, retained panel tab | Passed | Passed | Passed |

Captured-pane isolation and original-source exit passed on adapt-backend. Both
remotes passed helper discovery, binary reads/stdin, pre-start cancellation, and
connection reuse. Reconnect recovered later reads without mutation replay. The
rebuilt app passed keyboard, compact layout, and long-name checks.

All 18 pending-state operations across the three hosts unlocked controls at the
first native accessibility observation. Request-to-refresh spans were 75–355 ms.

Final publication checks and scoped regressions:

- `swift test --no-parallel --filter 'Git|SSHRemote'`: target suites with 131,
  14, 539, 1, and 40 tests passed. The Core suite initially exposed three stale
  contract expectations; after correction,
  `swift test --no-parallel --filter 'IbudoCoreSwiftPMTests.*(Git|SSHRemote)'`
  passed all 167 tests.
- `go test -vet=off ./...`: all eight helper packages passed. Earlier focused
  helper/race and literal-path regressions also passed.
- `just remote-helper-verify-fresh`: passed.
- Focused component/hosted runs covered ownership, privacy, recovery, polling,
  status loading, controls, and picker behavior. Later follow-ups passed 33
  component plus 6 hosted status tests, 7 hosted repository-control tests,
  20 component tab-retention tests, and 6 focused pending-state tests.
- Debug app build passed. Repository-wide
  `swiftlint lint --no-cache --only-rule file_length` passed with 68 warnings,
  zero errors across 1,321 files. `git diff --check` passed.

Xcode checks used shared DerivedData, serial execution, and disabled coverage.
Specification and quality reviews passed. This document summarizes recorded
live acceptance; it does not represent a separate UI rerun.

## Remaining limits

The full test suite is not claimed green. The broader Git context run had 123
tests, 120 passing and three failures. Running those failures against the original
mutation coordinator reproduced the same 12 assertions. They are
`testAutomaticRefreshFailureDeduplicatesPreservesSafeRowsAndResetsAfterSuccess`,
`testCoordinatedRefreshKeepsSafeRowsDuringManualAutomaticAndFailedRefreshes`, and
`testMaterializedManualFullRefreshUsesOneSliceSetAcrossModelAndAcquisition`.
These are separate from the corrected SwiftPM Core expectations above.

Full Go vet still reports the unchanged unreachable statement at
`RemoteHelpers/ibudo-remote/internal/remotetool/actions.go:106`.
Sibling status is eventually refreshed, not watched independently. Remote GitHub
actions remain outside scope. An old unavailable Changes pane encountered during
acceptance recovered by reopening it from the live context without a code change.

Detailed logs and reports live in the ignored, checkout-local
`.build/verification/remote-git/` directory. They are not portable PR attachments;
the outcomes and limits needed for review are recorded above. Acceptance
follow-up files were removed and original terminal contexts restored; the main
task-owned Documents fixtures were retained for user verification.
