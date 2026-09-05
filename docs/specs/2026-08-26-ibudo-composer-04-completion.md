# Ibudo `composer.04` completion

Date: 2026-08-28

Task: `composer.04` File Preview Selection Chips

Design: `docs/specs/2026-08-26-ibudo-composer-04-design.md`

Plan: `docs/plans/2026-08-26-ibudo-composer-04.md`

## Scope completed

`composer.04` is complete.

- Added validated local source comments with stable IDs, inclusive logical line
  ranges, normalized local paths, trimmed multiline comment text, and selected
  source snapshots capped at 65,536 valid UTF-8 bytes.
- Made `ComposerDraft.sourceComments` the only source-comment owner. Comments
  remain ordered and isolated by workspace tab, including duplicates,
  adjacency, and overlapping ranges.
- Added exact body-only, comments-only, and mixed serialization. Send captures
  one rendered draft, adds no Return, clears only a matching successful draft,
  and preserves failed or superseded drafts.
- Added pointer-only gutter initiation, logical-line range selection, dots and
  rails, wrap and scroll reprojection, native source selection preservation,
  and pane-local Add, Cancel, Edit, Save, and Delete flows.
- Added one aggregate composer pill with a bounded summary, keyboard and
  accessibility controls, and Remove All Comments. Remove All clears comments
  and stale `sendError` while preserving body text and the rest of the
  presentation state. Clear Composer still removes the whole draft.
- Kept source comments session-only. Normal session snapshots, restore data,
  storage schemas, Activity records, and content-bearing traces do not contain
  comment text, selected source, draft body, or absolute paths.

## Boundary held

- Local source previews only. No remote, diff, GitHub review, or rendered
  Markdown comment source was added.
- No durable annotations, crash or normal-restart draft recovery, source
  hashes, rebasing, file-move migration, comment history, image attachments,
  Copy Output, target-picker changes, or new terminal paste behavior was added.
- Comment mutations use typed tab and pane operations. They do not dispatch a
  registered action or trigger persistence.
- `TerminalRuntimeRegistry.pasteText` remains the terminal paste-safety owner.

## Evidence map

- Core contracts and serialization:
  `IbudoCore/Composer/ComposerSourceCommentContracts.swift` and
  `IbudoCore/Composer/ComposerContracts.swift`.
- Tab-owned mutations:
  `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+Composer.swift`.
- Send and runtime routing: `Ibudo/ComposerActionRuntimeHandlers.swift`,
  `Ibudo/Runtime/FilesRuntimeCoordinator.swift`, and
  `Ibudo/FilePreview/FilePreviewRuntimePaneBridge.swift`.
- Source interaction: `IbudoAppShell/FilePreview/FilePreviewSourceCommentGutter.swift`,
  `IbudoAppShell/FilePreview/FilePreviewSourceCommentsView.swift`, and
  `IbudoAppShell/FilePreview/FilePreviewPaneView.swift`.
- Aggregate composer UI:
  `IbudoAppShell/AppChrome/ComposerSourceCommentsView.swift`.
- Pure coverage: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerSourceCommentContractSwiftPMTests.swift`,
  `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+SourceComments.swift`,
  and the existing composer, action, and snippet suites.
- Xcode coverage: `IbudoTests/SessionSnapshotProjectionTests.swift`,
  `IbudoTests/ComposerSourceCommentsViewTests.swift`,
  `IbudoTests/ComposerSourceCommentRuntimeTests.swift`, and
  `IbudoTests/FilePreviewSourceCommentTests.swift`.

## Recorded automated verification

Focused SwiftPM selectors passed with nonzero counts:

- `ComposerSourceCommentContractSwiftPMTests`: 11 tests.
- `ComposerContractSwiftPMTests`: 10 tests.
- `WorkspaceTabStoreSwiftPMTests`: 101 tests.
- `ComposerActionSwiftPMTests`: 10 tests.
- `SnippetActionSwiftPMTests`: 14 tests.

The first full `just swiftpm-test` attempt encountered a transient issue. An
immediate rerun passed 2,765 tests with no failures.

Focused Xcode selectors passed with nonzero counts:

- `SessionSnapshotProjectionTests`: 19 tests.
- `ComposerSourceCommentsViewTests`: 12 tests.
- `ComposerSourceCommentRuntimeTests`: 19 tests.
- `FilePreviewSourceCommentTests`: 43 tests.

The full `just unit-test` run passed 470 tests. The full component and
integration layers did not finish green because of established failures outside
this task:

- The component run first failed
  `RuntimeLaunchBootstrapGitHubTests.testMutationAvailabilityWaitsForCapturedAuthorityRestoration`
  with stale GitHub authority and unexpected read-count assertions. After the
  runner restarted, it hung for more than 33 minutes in
  `testProductionModalTerminationCancelsQuitWhenPersistenceRemainsUnavailable`
  and was interrupted with exit 130.
- The integration run hung in the unchanged
  `SSHCredentialPrivacyAcceptanceTests.testCredentialPrivacyPolicyCoversProductionCredentialSourcesAndForbiddenSinks`
  while enumerating a directory and was interrupted with exit 130.

No Composer 04 focused selector failed. The unrelated full-layer blockers were
not changed to force a green result.

Additional verification passed:

- `just generate` regenerated the project without unrelated membership churn.
- `just build-debug-app` completed with `** BUILD SUCCEEDED **`.
- `swiftlint lint --no-cache --only-rule file_length` exited successfully with
  warning-level findings only and no errors.
- Privacy and storage scans found no source-comment storage schema or restore
  payload.
- `composer.send` creates no Activity event. Its runtime trace contains only
  bounded metadata such as IDs, kind, label class, comment count, result, and
  diagnostic code. It contains no draft or source content.
- Source inspection confirmed send passes the captured `renderedText` to
  `TerminalRuntimeRegistry.pasteText`.
- `git diff --check` passed.

## Computer Use replay

A fresh `IbudoDebug.app` replay through Computer Use verified pointer entry,
Add, Edit, Save, and Delete. Delete removed the marker, closed the management
panel, and restored source focus. Typed entry text survived a wrap toggle.

The replay exposed one Delete lifecycle defect before closeout: successful
Delete left the management panel open. The handler now closes the panel only
after successful deletion and keeps failures open. The hosted regression was
red before the fix, then passed in the final 43-test
`FilePreviewSourceCommentTests` run and in the fresh app replay.

## User acceptance

Automated tests and Computer Use evidence remain distinct from user-owned
acceptance. After receiving the remaining interaction checklist and its scope,
the user instructed the implementation to create this completion document,
mark the tracker complete, create a branch, and commit the changes. That
closeout instruction records acceptance of the user-owned gate on 2026-08-28.

## Tracker scope

Only `composer.04` is marked complete by this record. `composer.05`,
`composer.06`, and all other tracker rows retain their existing status.
