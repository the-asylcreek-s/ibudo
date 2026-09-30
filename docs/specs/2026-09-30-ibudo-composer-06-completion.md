# Ibudo composer.06 verification

Status: implementation, focused checks, live comment refresh verification, and Changes row layout follow-up complete.

Scope: remote file-preview and remote Changes comments in the shared composer draft. The existing formatted Copy action is unchanged.

## Implementation

- Remote comments retain typed paths and their captured SSH source authority. Local paths, remote endpoints, and source panes remain distinct.
- Source previews use the existing gutter editor. Changes use the existing inline comment renderer and old/new-side anchors.
- The composer summary identifies the remote source and reopens its exact context, including after a preview is closed.
- Source invalidation disables navigation and editing while preserving comments for removal and formatted Send. A new connection cannot adopt an old comment.
- Existing source reconciliation updates loaded Changes annotations, including captured commit and stash views, without refetching or changing the draft.

## Automated verification

- SwiftPM: 30 core, 16 pane-runtime, and 18 command tests passed.
- Component: 19 existing composer runtime tests, 13 Changes comment tests, 54 file-preview comment tests, and 3 remote comment tests passed.
- The remote coordinator regression covers commit/stash invalidation, unchanged-authority no-op, and one acquisition.
- Renderer: 197 tests across 18 files passed, including the configured-idle cancellation regression observed failing before its fix.
- Debug app build passed. SwiftLint file_length passed with 68 warnings and no errors. Diff whitespace validation passed.
- Named spec and quality reviewers passed the implementation after the captured-view invalidation finding was fixed.

These are focused checks, not a claim that every repository test passed.

## Live evidence

IbudoDebug was tested through the `mini` SSH profile using a disposable fixture repository. No fixture commits were created.

Confirmed through the native UI:

- Add a remote source comment for lines 2–4, reopen its marker, and save an edit.
- Show the comment with its `mini` source label in the composer summary.
- Close its preview and reopen the exact remote file from the summary.
- Send body plus remote comment to a harmless terminal receiver. The received text contains the absolute remote path and `:L2-L4`; the matching successful Send clears the draft.
- Close the source SSH pane while another `mini` connection remains open. The saved comment becomes unavailable and remains in the draft.
- Send that retained comment to a valid local terminal receiver. The captured path and comment text remain intact and the successful Send clears the draft.
- Add local and remote comments at the identical absolute path and line range. Each preview shows only its own marker; the summary distinguishes the remote source. A mixed Send retains insertion order and both comments, and clears after success.
- Save remote Changes comments on `old:L6` and `new:L6`. Ordinary refresh preserves both, and the summary reopens the closed Changes pane at the captured anchor.
- Close the diff's SSH source. Inline annotations disappear and both summary entries become unavailable. A new `mini` connection at the same cwd does not adopt them.
- Send both retained diff comments through the new connection to the harmless receiver. Exact output preserves the old/new-side paths and insertion order; the draft clears after success.

Final-build smoke also verified restored Changes loading, comment creation and deletion, followed by successful fresh-pane creation. The earlier restored-pane Save rejection did not recur in this final check; its precise cause was not established.

Live investigation exposed a renderer lifecycle defect: native supersession can cancel after configuration but before the first document begins, while the renderer previously rejected cancellation in that idle state. A deterministic regression failed before the fix and passed afterward. The renderer now accepts only the current identity's increasing-sequence cancellation in that state; stale requests, other idle operations, and duplicate cancellation remain rejected. Temporary probes were removed and bundled assets regenerated. This defect is confirmed independently; the original intermittent decoding failure was not conclusively tied to it. A later resource-unavailable failure occurred while assets were replaced beneath a running Debug process and cleared after restart.

The final restarted-build window has zero renderer failure traces. Commit/stash invalidation and failed-send preservation were verified by focused automated tests, not by claiming an additional live scenario.

## Diagnostics

Evidence is stored under `.build/verification/composer-06/` (ignored local verification artifacts).

The full acceptance capture contains four successful `composer.send` spans: remote source with body, retained source to a local terminal, mixed local/remote source comments, and retained old/new diff comments. Exact receiver comparisons are recorded in `send-receiver-verification.json`. No body or comment sentinel appeared in the scanned traces. Existing generic cwd/index traces can include paths; this is not a claim that all application diagnostics are path-free.

Composer Send continues to produce bounded traces and no generic Activity event, as required by the established privacy policy. Existing Git refresh and renderer failures appear in Activity and are included in the sanitized evidence capture.

`acceptance-{traces.ndjson,activity.json,summary.json}` records the full investigation, including pre-fix failures. `final-smoke-{traces.ndjson,activity.json,summary.json}` covers the final build from 23:35:42 through 23:37:19 UTC on 2026-09-29: two renderer opens, 42 completions, zero renderer failures, and one automatic Git refresh failure while SSH startup was unavailable. No Composer Activity or comment/body sentinel matches were present.

The original workspace tab was preserved. Test fixture repositories remain at `/Users/asyl/Documents/ibudo-composer-06-verification-20260929` locally and on `mini`, with receiver evidence under `.git/`. The dedicated test tab contains no composer draft. No production app was installed and no commits, pushes, or merges were performed.

## References

- Design: `docs/specs/2026-09-29-ibudo-composer-06-design.md`
- Plan: `docs/plans/2026-09-29-ibudo-composer-06.md`

## Refresh follow-up, 2026-09-30

The user recording and live reproduction exposed two refresh problems. A branch timeout in a combined refresh was presented as a Changes failure even after working-tree acquisition succeeded. Its transient banner shifted the diff for approximately 0.6 seconds. Separately, generation-based file and editor identities reset the comment editor on ordinary refresh, and metadata-only reloads temporarily removed displayed comments.

The follow-up preserves logical file identity and comment presentation through unchanged refreshes. Hunk and line identities depend on content, so an old unsaved selection cannot attach to changed code. The editor scope follows the document and source rather than the refresh generation; unchanged displayed content avoids unnecessary Pierre item updates. Partial refresh preserves comment order. Changes now accepts explicit working-tree success independently of another slice's error, while branch failure traces and Activity remain intact.

Verification: 72 SwiftPM service tests, 52 component tests, and 200 renderer tests passed. The final Debug build passed in a separate product directory under the shared DerivedData tree. Svelte checking, changed-file ESLint, diff whitespace checks, and repository file-length lint passed. Named implementation agents and an independent quality reviewer completed their checks.

The old running build reproduced the editor reset: opening a saved comment showed Save/Cancel; automatic refresh returned it to read-only presentation. After the user authorized restarting, the verified Debug build was installed and relaunched. On mini, a new inline draft retained its text and typing focus across automatic refreshes, then saved successfully. A saved comment retained its unsaved edit and Save/Cancel controls across automatic and explicit toolbar refreshes, then saved successfully. The disposable verification comment was removed afterward. The acceptance window was 10:59:45–11:01:47 UTC.

The restored SSH terminal initially opened at home; returning it to the fixture directory recovered the existing Changes pane. That startup interval is recorded separately from acceptance. The branch-timeout isolation is covered by service and component regressions; no branch timeout was forced during the live editor check. The installed executable and renderer manifest matched the verified build, and the separate verification product directory was removed.

The acceptance capture contains 27 successful Git and Changes refreshes, including two manual refreshes, and 54 renderer completions, with no failed traces or new Activity entries. The separate restart capture retains 11 execution-unavailable refresh failures and two automatic-failure Activity entries. The test comment sentinel appeared zero times across 4,659 scanned traces and Activity. Sanitized evidence is in `live-acceptance-*`, `live-restart-*`, and `live-summary.json` under the follow-up evidence directory.

The original path concern was resolved without a serialization change: both machines use the same absolute fixture directory, and read-only checks confirmed distinct local and remote contents.

Follow-up evidence is in `.build/verification/composer-06-followup/`. The recording interval includes `git_branch_timeout` in both traces and the existing `git.refresh.automatic.failed` Activity event. No user comment-body matches appeared in the scanned interval. Earlier test logs remain under `.build/verification/composer-06/` and `.build/stable-diff-identity-*.log`.

## Changes row layout follow-up, 2026-09-30

Checkpoint: branch `feat/remote-comments-refresh-stability`, commit `6d13071` (`feat(composer): add remote file and changes comments`). The completion table contains only the evidence path in its final column.

The Sol 6.1 tracing agent and live geometry capture isolated the remaining movement to incorrect renderer measurements. A single expanded file reserved 544 pixels for 540 pixels of content. Its header moved between y=65 and y=69 while the toolbar, outer viewport, and scroll offset stayed fixed. The custom header including its border is 40 pixels high; the renderer assumed 44. An additional CSS margin between files also sat outside the renderer's spacing calculation, accidentally cancelling the error with exactly two files.

The renderer now uses the actual 40-pixel header height and owns the complete 12-pixel file gap. The external margin is removed. This preserves the visible spacing while making estimated and rendered heights agree.

The native hosted regression uses real animation frames and checks the file header, code, comment editor, editor identity, and text across 20 refresh cycles (60 samples). It fails with the old bundle at 544 versus 540 pixels and passes with the corrected bundle. All 200 renderer tests pass; changed-file lint, formatting, bundle manifest verification, and repository file-length lint pass. An independent named reviewer found no shipping blockers.

Evidence is stored under `.build/verification/changes-row-shift/`. The baseline capture includes 60 successful Git and Changes refresh cycles, zero failed traces, no new Activity entries, and no comment sentinel matches in 3,168 scanned traces and Activity.

Live verification on `mini` confirmed zero refresh movement in 206 single-file samples: header y=65, comment y=173, reserved and rendered height 540 pixels. With both files expanded, another 204 samples kept the header at y=65 and comment at y=333, with both heights at 700 pixels. The saved editor retained its text, editing controls, and focus through automatic and explicit refresh. Intentional insertion and expansion of the second file were captured separately from the stable refresh samples.

The acceptance interval was 13:42:30–13:44:22 UTC. Sanitized `live-fixed-*` evidence contains 24 successful Git and Changes refreshes, 48 renderer completions, zero failed traces, no new Activity entries, and zero comment sentinel matches across 1,377 scanned traces and Activity. The temporary geometry probe was removed. The disposable comment was deleted and the remote fixture index restored to its original two untracked files.

A diagnostic launch hung while opening the restored terminal directory under Documents. Direct executable launch from the authorized shell recovered the app without changing permissions or application code. The debug app was rebuilt with normal signing after hosted testing.

The final clean signed Debug build was relaunched, the existing remote Changes pane loaded both fixture files, and both diffs expanded successfully. Its renderer manifest matches the verified source bundle. The separate diagnostic product directory and duplicate verification bundles were removed.
