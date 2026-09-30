# Git flow improvements

## Goal

Keep Git interactions stable during unrelated terminal updates, retain user work through asynchronous operations, and make failures and recovery useful. Audit covers local and SSH Git status, branch operations, staging, commit, stash, network operations, and refresh routing.

## Evidence

The September 30 20:26 recording shows local branch deletion failing after confirmation. Runtime traces correlate each refusal with an unrelated SSH/tmux snapshot advancing the global terminal-provider generation. Git retargets the unchanged local repository, dismisses the picker, and invalidates its authorized operation. Clearing local state cannot correct this normal background update path.

The code audit also found commit completion clearing newer edits, mutation presentation discarding sanitized Git error details, mutation refresh acceptance being ignored, and a silent 20-stash limit with no continuation.

## Implementation and ownership

1. Provider authority: `refresh_presentation_fix` owns pane-scoped semantic generations in the provider store/resolver and SwiftPM regressions. Transport revisions and freshness still update; actual source/cwd/capability changes still invalidate authority.
2. Mutation continuity: `git_mutation_flow` owns draft preservation, actionable failure presentation, and applied-operation reconciliation feedback, with runtime-model regressions. Never replay a successful mutation to recover its refresh.
3. Stash access: `refresh_presentation_fix` removes the arbitrary default entry limit while retaining process output/time bounds and explicit configured bounds. Review identified a second 20-entry cap in captured-diff lookup; the orchestrator removes it and extends the real-repository regression through that lookup.
4. Orchestrator owns live IbudoDebug verification, evidence, review, and a clear recent-history label. No production Ibudo interaction, task catalog edits, commits, or PRs in this task.

## Reference findings

Zed (local commit dd510f99) subscribes its branch picker to its repository's branch-list events and preserves selection during refresh (`crates/git_ui/src/branch_picker.rs`). It deletes in place. This supports stable ownership rather than relaxing branch authorization.

[T3 Code](https://github.com/pingdotgg/t3code/blob/35be904f2fc40aa6d7a42778b6895e8274f3097f/apps/server/src/git/GitManager.ts#L2826) distinguishes operation phases and invalidates repository status after completion or failure. [Muxy](https://github.com/muxy-app/extensions/blob/b32a72f110e2e5f0d554ef8cd9fe8dab60710733/extensions/git/src/panel/app.js#L273) retains scoped data during refresh and rejects late responses. These reinforce existing Ibudo queues and receipts rather than justify another queue.

## Boundaries

Keep repository/ref/object identity checks, explicit destructive confirmations, and uncertain remote mutation outcomes. Keep manual network fetch policy. History remains a bounded recent-commit preview; full history pagination is a separate feature rather than an unbounded log on every refresh. Existing branch-switch failures are visible in the sidebar, so immediate picker dismissal is not a demonstrated lost-error bug. Remote reconnect changes in PR 12 are separate work and must not be duplicated.

## Verification

- Regressions must fail before fixes, then pass at provider, service, or runtime-model seams.
- Verify deletion confirmation across background refresh, retained picker after delete/cancel, sequential operations, and refusal after real owner changes.
- Verify staged mutations, draft edits during pending commit, actionable error text, and refresh failure without mutation replay.
- Inspect trace/Activity evidence for operation identity and completion/reconciliation outcomes.
- Build IbudoDebug, run appropriate serial tests with shared DerivedData and coverage disabled, and run repository-wide SwiftLint file_length with no errors.

If runtime behavior contradicts the model tests, keep the issue open and gather the missing interaction evidence before claiming completion.

## Review corrections

- A started Git command can fail and still return a completion requiring readback. Publish its failure after readback so successful status acquisition cannot erase the explanation.
- Treat superseded presentation refreshes separately from actual refresh failures; hiding the Git panel must not produce false failure Activity.
- Preserve actionable mutation errors through automatic refresh; explicit new actions or manual refresh can acknowledge them. Uncertain outcomes retain their existing reconciliation rules.

## Automated evidence

- Provider authority: 244 SwiftPM tests pass; new authority regressions failed before the fix.
- Refresh/parser/stash: 53 SwiftPM tests pass; real 21-stash regression failed before removal of the default cap.
- Captured stash lookup: 9 SwiftPM tests pass; extended oldest-stash lookup failed before removal of the second cap.
- Mutation continuity: 8 component tests pass (5 new, 3 neighboring). New draft, error-detail, and missing-readback assertions failed before fixes. Review added real started-command failure/readback and superseded-presentation coverage.
- Repository-wide file-length lint: 68 warnings, zero errors across 1,327 files.
- Full Git runtime suite: 127 tests, three existing refresh tests fail with 12 assertions. Exact HEAD source reproduces the same failures; tracked source bytes were restored and diff SHA-256 matched. The tests wait for acquisition start as if publication had completed. This separate test synchronization issue remains unresolved; no passing full-suite claim is made.

Logs are under ignored `.build/verification/git-flow/`, with provider and original stash logs in `.build/provider-authority-{red,green}.log` and `.build/stash-refresh-{red,green}.log`. Review found no remaining shipping blockers after the corrections above.

## Live verification in IbudoDebug

A disposable sparse checkout under `.build/verification/git-flow/repo` and a dedicated `mini` tmux session reproduced the original interruption before the fix: the local branch picker closed on unrelated remote polling, with repeated `same_root` retarget traces. After the fix, context generation stayed at 5 throughout branch deletion, stage/unstage, and a failing commit hook. Deletion confirmation survived polling and success retained the picker. Stage/unstage updated the rows; hook failure displayed its sanitized explanation and retained the draft through a subsequent automatic refresh. Activity recorded branch deletion success and commit failure. No commits were created in the fixture.

Live cancellation exposed a stale confirmation question left inside the picker. The native dispatcher already owns the dialog and returns the confirmation result when cancelled; the picker now retains its state without echoing that question. Its regression failed first; 18 picker and confirmation-authority tests pass after the fix.

The new `git.mutation.refresh_failed` trace and Activity event separately describe an applied operation whose readback failed, including remote operations without storing raw remote paths. Component tests cover rejected and superseded readbacks; the live fixture covers ordinary successful readback and started-command failure.

Baseline/fixed trace excerpts, Activity rows, and accessibility captures are in `.build/verification/git-flow/`. Production Ibudo was not operated during this work.

Final signed IbudoDebug build succeeded. Live cancellation on that build retained the picker and branch with no stale question (`cancel-fixed.ax.txt`). Final file-length lint and diff check passed. The disposable hook and working-tree test file were removed after verification.

## Follow-up: preserve Changes loads across routine polling

The broader Git pass did not change Changes-pane file acquisition cancellation. A separate follow-up now addresses `acceptSharedRefresh` calling `startRefresh` on every accepted watcher poll, cancelling active file acquisition and renderer delivery and rotating their request ownership.

A 226,106-byte remote fixture on mini reproduced twelve full refresh starts in roughly a minute. The component regression holds file acquisition and renderer delivery across watcher polls and failed before the fix because polling immediately started another acquisition.

Routine polling must coalesce while foreground work finishes, then revalidate actual content in the background. Equal Git status or numstat is not proof of unchanged content. Unchanged hydrated content should avoid full renderer delivery; changed content should replace the displayed document only when ready. Mode changes, mutation, close/hide, and obsolete SSH receipts retain invalidation.

Review requires late row actions to remain bound to the correct file when the list changes, and new file expansion during background renderer delivery to survive or be replayed without leaving completed tasks in the active-task map. Verification for this follow-up is recorded separately below.


### Polling follow-up verification

- 46 Changes-pane component tests passed, including five new regressions covering held acquisition/delivery, same-status content edits, expansion during replacement, stale action rejection, mode invalidation, read/render failure, and unchanged-content repair after failed file delivery. The held-acquisition regression failed before the fix.
- Independent quality review found no remaining blocking issue. Signed Debug build succeeded; repository-wide file-length lint completed with zero serious violations; `git diff --check` passed.
- IbudoDebug remote fixture on `mini`: a poll was accepted at 20:47:52.077 UTC while initial file delivery was pending. Delivery succeeded at 20:47:52.749; background revalidation began at 20:47:52.750. The poll did not cancel delivery.
- Twelve unchanged revalidations completed with the same request identity and no cancellation in the captured window. Screenshots before and after polling retained the same visible lines, starting around line 497.
- At 20:48:42.961 UTC the fixture marker changed from `original-content-marker` to `modified-content-marker`, preserving byte length, Git status, and `+2401/-0` numstat. The next poll reported changed content at 20:48:49.776. The screenshot showed the new marker at the same scroll position; the following poll reported unchanged.
- New acquisition/delivery diagnostics correlate using an opaque file identity. Routine polls remain trace-only rather than adding Activity noise. Actual content is still read during revalidation because status and line counts cannot prove content is unchanged.

Evidence: `.build/verification/polling-{red,suite,file-length}.log`, `.build/verification/diff-polling/build-debug.log`, `fixed.ndjson`, and the `fixed-scrolled-*`/`fixed-content-edited*` screenshots. Production Ibudo was not operated. No commits or PR were created.
