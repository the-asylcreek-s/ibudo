# Composer 05 implementation and verification

Task: `composer.05: Diff Selection Chips`

Plan: [composer.05 implementation plan](../plans/2026-09-05-ibudo-composer-05.md)

## Implemented behavior

Pierre owns comment entry and saved annotations inside local working-tree, staged, commit, and stash diffs. Selecting a line or an inclusive same-side range opens an inline editor beneath its end line. Saved comments stay attached there in the same compact textarea layout, with their full old/new range and Delete visible. Focusing saved text enters editing with Delete, Cancel, and Save; saving blurs the input again, and Cancel restores the saved text. Multiple comments at the same anchor share one annotation group.

Native code validates dedicated create/update/delete intents, owns the ordered workspace-tab composer draft, and projects authoritative comments and mutation acknowledgments back to the renderer. The composer summary updates immediately when a diff comment changes. Summary deletion, Remove All Comments, Clear Composer, and matching successful-send clearing remove the corresponding diff annotations without a file or focus change.

Failed delivery and later draft edits preserve the draft. Comments remain session-only and do not become GitHub comments or persistent review threads.

Example outgoing section:

```text
Comments:
- /repo/Example.swift:old:L12-L15
  Explain the previous behavior.
```

## Decisions

- Use Pierre's existing gutter utility, shared selection anchors, and `renderAnnotation`/`updateItem` APIs. Keep both entry and saved comment interaction in the renderer.
- Keep `ComposerDraft.sourceComments` as the only saved-comment store. Native resolves local paths, validates current renderer/pane/tab ownership, and applies mutations; renderer projections contain no absolute paths.
- Remember diff source, lane, anchor, and a digest of the complete selected text. Reattach only when the current path, side, inclusive range, and text still match. Do not guess new coordinates after source changes.
- Reject mixed-side, mixed-file, missing-side, unloaded, binary, fallback, and noncontiguous loaded ranges. Resolve old-side rename/delete comments to their historical path.
- Retain saved annotations during refresh of the last valid document. Separate display of captured comments from permission to mutate stale content.
- Keep editor text until native acknowledgment. Serialize comment mutations so a later operation cannot overwrite an earlier acknowledgment. Show rejection feedback inline.
- Keep independent unfinished editors per annotation anchor. A gutter action at another location opens there without blocking on a hidden draft. Returning to an existing anchor resumes its original range and text; any number of saved comments can share a line anchor.
- Preserve annotation metadata and focused editor DOM during unrelated updates and virtualization. Update affected Pierre items in place.
- Signal inline editor focus to native shortcut routing. Pass Command-Return to WebKit only when that editor owns focus and the native responder is inside its renderer host; leave Git shortcuts available elsewhere.
- Reuse workspace projection invalidation to fix delayed composer summary updates. Observe comment-store mutations to synchronize composer removal and send/clear with all owning diff panes.
- Keep source-preview comments and their native editor behavior unchanged. Diff summary entries open their captured Changes source and file, revealing only a currently validated range.
- Keep remote Git, GitHub review comments, persistence, rebasing, and storage-schema changes outside this task. Split existing Changes copy/selection helpers cohesively to satisfy the unchanged file-length limit.

The installed Pierre API supplied the annotation and controlled-selection contracts. The native modal used in the first implementation has been removed.

## Verification

Logs are under `.build/composer-05/` and remain local build artifacts.

- Full SwiftPM suite: 2,786 tests across 272 suites passed. After the final read-only anchor resolver correction, all 29 focused composer/diff bridge tests passed.
- Renderer suite: 185 tests across 16 files passed, including regressions for annotation retention, independent drafts, saved-input editing, and refresh ordering.
- Renderer type, format, and lint checks passed with zero Svelte errors/warnings. The generated bundle and freshness check passed: 380 resources and one worker.
- Final native comment runtime suite: 13 tests passed, covering immediate composer publication, create/edit/delete acknowledgments, draft clearing, stale-source rejection, retained annotations during refresh, complete generation replacement, lazy file reloading, actual responder ownership, and composer navigation. Seven focused SwiftPM tests passed after navigation changes.
- Broader native run: 132 tests passed across comment runtime, command routing, source comment entry, composer send lifecycle, and summary management suites.
- IbudoDebug built successfully using the shared DerivedData directory.
- Repository-wide file-length lint passed: 1,224 files, 69 warnings, zero errors. `git diff --check` passed.
- Independent review found no remaining confirmed blockers after fixes for scope reset, externally removed edited comments, mutation serialization, and stable Pierre annotation identity.

### Existing component-test mismatch

The earlier broader component run passed 33 of 34 tests. `ComposerSourceCommentProjectionTests.testRetainedNonselectedPreviewUpdatesCommentsWithoutReplacingEditor` reaches Save successfully, then fails at line 113 looking for `file-preview-source-comment-next`. The committed source editor uses `file-preview-source-comment-select-<index>` controls and contains no Next button. That stale test remains outside this task.

### Live acceptance

Live checks used IbudoDebug with the composer already visible and the Git sidebar open. Command-Return created a saved `new:L44` inline annotation and immediately updated the composer count without changing file or focus. Inline editing, Escape cancellation, old-side creation, two comments at one anchor, and a `new:L88-L93` inclusive range passed. Saved comments rendered on the correct side in split view.

Inline deletion immediately reduced the composer count. Clear Composer removed all saved cards and an open editor for an existing comment, and disabled Send. Test comments were removed.

Collapse/reopen initially removed annotations because that adapter path bypassed the shared comment-aware item builder. The path now uses the same builder as append/update/replace. The final IbudoDebug replay confirmed that a saved annotation survives collapse/reopen and switching to another file and back. Immediate composer updates passed again in the final build.

An unrelated documentation change initially hid saved annotations during refresh because read-only anchor projection reused the capability-gated creation resolver. The resolver now separates anchor validation from creation permission. The final IbudoDebug replay preserved the saved annotation through a repository watcher refresh; editing and saving it afterward also passed.

Live checks used an unstaged local diff. Send/failure/snapshot behavior and IME guards were covered by automated tests; no comment was sent to a live terminal. Staged, commit, and stash sources share the same native Changes entry path. The pre-existing comment was recreated on its corresponding code line after the required app restart; verification comments were removed.

### Editor appearance follow-up

The inline editor now uses one rounded container with a borderless transparent textarea, a container-level focus indicator, and bottom-right Cancel/submit controls. Input and container share their background. The actual IbudoDebug build was visually checked with empty and populated input, enabled/disabled submit states, and cancellation. All 174 renderer tests, renderer checks, bundle freshness, and the IbudoDebug build passed.

Mixed-side comments remain an Ibudo model restriction: both the renderer validator and native resolver require matching endpoint sides. Pierre 1.2.12 exposes separate `side` and `endSide` selection endpoints. Supporting a single comment across removed and added lines requires retaining both coordinate ranges in the composer model; this appearance follow-up does not change that contract.

### Hidden draft reliability follow-up

The screen recording and an IbudoDebug replay reproduced a hidden unfinished editor blocking comment creation in another file. The singleton editor path tried to focus a detached textarea and returned without opening the requested location. This was normal application behavior, not stale local state.

Unfinished drafts now belong to their individual annotation anchors. Opening another location creates an independent editor; reopening an existing anchor retains its original range and text. Each editor is labeled Draft. Native save/delete mutations remain serialized, and acknowledgments close only the submitted editor. Annotation ordering is reconciled at explicit focus transitions so later updates do not detach the focused input.

The input is fixed at 60px high instead of a 100px minimum, with reduced vertical spacing and no resize handle. Long text scrolls inside the input.

Verification: the hidden-draft regression failed before the fix. All 180 renderer tests and full renderer checks passed, along with bundle freshness, the IbudoDebug build, and whitespace checks. Independent review found no remaining blocker after the focus-transition correction. Live IbudoDebug checks passed for leaving draft A, creating/saving B in another file, returning to A with its text intact, opening C in the same file, resuming A, saving C without clearing A, and canceling/deleting each independently. Test comments were removed. IME guards and acknowledgment focus ownership remain covered by automated tests; live IME composition was not exercised.

### Saved input interaction follow-up

Saved and editing comments now share a persistent textarea and compact container. The saved state is read-only and blurred with Delete on the right; focusing the text enters editing, with Delete on the left and Cancel/Save on the right. Save waits for native acknowledgment before returning to the saved state. Cancel restores the saved text. Incidental blur preserves unsaved edits until Save or Cancel.

Cards are keyed by comment identity, so saved edits can coexist with new drafts and other saved edits at the same anchor. Stale cards are removed before reconciling order to avoid moving a focused surviving input.

All 184 renderer tests, full renderer checks, bundle freshness, and the IbudoDebug build passed. Independent review found no remaining confirmed blocker. Live IbudoDebug verification passed for creation into the blurred Delete-only state, focus-to-edit, Cancel restoring the original text, Save returning to blurred state, two saved inputs at one anchor, and deleting only the edited verification comment. The pre-existing comment was restored on its original range after restart, with its original text; verification content was removed.

### Refresh ordering follow-up

A normal Git watcher refresh exposed a second reliability issue: the renderer requested expanded file content before the native refresh acknowledged its document and became ready. Native correctly rejected the early request, but the renderer remained in loading state and the saved annotation disappeared until file navigation.

Lazy requests now wait for the authoritative ready projection. Expanded unloaded files are requested once when ready arrives; retired request identities cannot dispatch deferred work. No native validation was relaxed. The regression failed before the fix. All 185 renderer tests, full renderer checks, nine focused native comment runtime tests, bundle freshness, and the IbudoDebug build passed. Independent review found no blocker.

Live IbudoDebug verification confirmed the original saved comment remained visible after a documentation edit triggered Git watcher refresh and after manual refresh, without navigating to another file. Focus-to-edit and saving still worked afterward. The original text and range were restored, and the composer showed one comment.

### Composer comment navigation follow-up

Diff comment summary items now open their file in Changes. Each comment retains its native Changes context and canonical diff display path with the session draft, allowing closed panes to reopen and existing panes to return to the original repository and source mode. Old-side rename comments retain their historical label while navigating to the diff's destination path. Source-preview routing is unchanged.

After file activation and lazy loading, native validation rebuilds the current range from matching source, path, side, and selected-text digest. The existing renderer restore API reveals and selects that range. Stale anchors still open the file. Newer navigation cancels pending reveals, and repeated pending clicks do not queue competing activations.

Verification: seven focused SwiftPM tests and all 13 native comment runtime tests passed, including source retention for staged/commit/stash comments, closed-pane reopening, renamed-file navigation, owner checks, and queued activation behavior. IbudoDebug built successfully; repository file-length lint passed with no errors, and whitespace checks passed. Independent review found no remaining blocker. Live IbudoDebug checks confirmed clicking the composer item returns from another file, reopens a closed Changes pane, and switches an existing Staged pane back to the comment's Unstaged source with the saved comment and selected range visible. The user's original comment text and range were restored after restart.

## Closeout

The revised composer.05 exit criteria are met. The user accepted the final comment interaction and composer navigation on 2026-09-06 and authorized commit, merge to `main`, and installation through `just copy-app`. The unrelated stale projection test above remains a broader-suite failure.

Closeout source checks and renderer bundle freshness passed. The generated JavaScript retains eight trailing-whitespace lines also present in the previous bundle; generated string contents were left intact.

- Feature commit: `63938a1` (`feat(composer): add inline diff comments and source navigation`).
- Merged into local `main` without conflicts as `764f472` (`feat(composer): merge inline diff comments`). All 185 renderer tests passed on the merged tree.
- `just copy-app` completed successfully on 2026-09-06. The Ibudo build, renderer freshness, remote-helper freshness, and app-bundle checks passed before installation to `/Applications/Ibudo.app`.
- The installed bundle matched the built app in a recursive file comparison. Independent verification of the installed renderer passed with 380 resources and one worker, build `53a6c1ccbcceb3903971c4962235e085db3492cbfe2a3ec75e34f64f811d19cc`.
