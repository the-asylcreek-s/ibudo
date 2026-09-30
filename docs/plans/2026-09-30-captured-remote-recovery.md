# Captured remote resource recovery

Opened Changes and remote-file panes own their saved SSH endpoint and absolute repository/file paths. The live shell directory is only the source for terminal discovery and the terminal’s Files tree. A file preview’s Files tree keeps the preview’s saved root. It must not be required to recover an already opened resource.

## Confirmed cause

Changes recovery rediscovered repositories at the replacement shell CWD and refused multiple matching replacement connections. Remote-file recovery replaced its saved root with the new CWD, rejecting files outside that directory. Both paths also inherited CWD/projection invalidation at the registry and transport layers. Restarting or clearing state cannot correct this normal connection lifecycle.

## Implementation

- Git discovery remains scoped to the current terminal context. Verified repository bindings carry the saved repository root and are valid for that connection/session independently of CWD. Channel renewal revalidates that root.
- Recovery tries matching SSH endpoints in stable pane order, preferring the original source. It verifies the saved repository root instead of searching the shell directory. Reads may use a current connection to the same endpoint/root; operation-bound mutations and their readbacks remain pinned.
- Captured remote-file reads carry their saved root separately from the current terminal target. Registry and transport validate process, profile, connection generation, helper session, and preview ownership before and after reads. Selected Files reads keep their CWD/projection checks.
- File recovery preserves the saved root/path and selects a matching current connection without treating multiple connections as an error.
- Closed Changes panes cannot accept pending recovery. Retained bundles remain available for reopening composer comments.
- Existing connection-recovered Activity/trace events and file-recovery/read traces cover the new path; no raw remote paths are added to traces.

## Verification

The new Git recovery regressions failed before implementation for unrelated CWD and multiple connections. Focused component coverage passes 98 tests. SwiftPM coverage passes 28 remote files/Git transport tests, 4 Git command-runner tests, and 10 core remote-file contract tests. Coverage includes saved-root reads across projection changes, stale session/process/profile/focus rejection, selected-tree invalidation, channel renewal, multiple connections, shared status, closed-pane recovery, and mutation pinning.

Evidence is under ignored `.build/verification/captured-remote-recovery/`. Runtime verification used IbudoDebug only.

## Runtime verification

Verified in IbudoDebug with the `mini` SSH profile and the disposable `.build/verification/diff-polling-20260930/repo` fixture:

- Reconnected at home with the saved Changes repository elsewhere; Changes recovered and refreshed two files successfully.
- Opened `recovery.txt`, moved its source shell to `/`, and refreshed the preview successfully.
- Closed the original source pane and opened two `mini` connections at home. Preview Retry recovered the saved file; Changes recovered through a replacement connection and refreshed the same repository.
- Restarted the rebuilt Debug app with both replacement connections at home. Changes recovered automatically after SSH became ready. Preview Retry, Refresh preview, and Refresh files succeeded at the original saved root. The drawer showed the fixture’s `justfile` and `recovery.txt`.

`live.ndjson` captures successful Changes recovery at 21:49:51.625 and 21:50:16.029 UTC, matched preview recovery at 21:49:47.224 and 21:50:34.365 UTC, and successful remote reads/listings. Read-only inspection of the Debug Activity database confirms matching successful recovery events; `activity.json` saves those rows. Activity’s UI displayed “Diagnostics store pending” in this Debug session, so its visual presentation was not verified.

The signed Debug build succeeds. Repository file-length lint reports 68 warnings and zero errors; `git diff --check` passes. Independent review found no blocking issues. Runtime screenshots and accessibility snapshots are saved beside the test logs.
