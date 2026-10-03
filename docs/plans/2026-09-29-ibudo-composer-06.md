# Remote composer comments implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Support remote file and Changes comments in the existing composer draft.

**Architecture:** Extend typed comment provenance and reuse existing Files/Git capture owners. Native code owns validation and draft mutation; existing source and diff editors keep their current interactions. Shared formatting remains unchanged for local comments.

**Tech stack:** Swift, SwiftUI/AppKit, SwiftPM/XCTest, existing web diff renderer.

**Source spec:** [Composer.06](../specs/2026-09-29-ibudo-composer-06-design.md)

## Ownership and constraints

- Implementation worker owns comment contracts, source/Changes integration,
  navigation/projection, and focused tests. Modify existing owners first; add only
  cohesive files where necessary for ownership or file-length limits.
- Orchestrator owns coordination, plan/completion documents, build scheduling,
  live IbudoDebug verification, and evidence capture.
- Explorer inspects observability and verification seams read-only.
- Spec reviewer checks requirements before the quality reviewer checks correctness.
- No commits, pushes, merges, or production installation. Clipboard work is excluded.
- Preserve all existing user work and remote files. Use only disposable test fixtures
  on the approved `mini` source. No credential or SSH policy changes.

## Task 1: Typed remote comments and integration

Modify `IbudoCore/Composer`, related composer projections in `IbudoPaneRuntime`,
`IbudoAppShell/FilePreview`, `IbudoAppShell/AppChrome/ComposerSourceCommentsView.swift`,
`Ibudo/Runtime/FilesRuntimeCoordinator.swift`,
`Ibudo/Runtime/ChangesPaneRuntimeModel+Comments.swift`, and
`Ibudo/WorkspaceTabComposerActions.swift` as required.

Generalize local location ownership without converting remote paths into local
locations. Capture the existing remote source's launch/session/generation/root/tool
identity. Preserve stable comment IDs, ordering, bounded excerpts, source/diff range
semantics, and formatter output. Validate creation and source edits against the
current captured owner, including stale renderer and stale preview callbacks.

Reuse native file popovers and renderer inline editors. Project comments only to
matching tab/source generations. Keep unavailable saved comments in the draft,
label them unavailable, disable source navigation/editing, and retain deletion and
serialization. Navigation reopens/reuses the exact remote source and Changes mode;
never substitute another source pane or local path route. Normal refresh and focus
changes must not invalidate otherwise current authority.

Tests belong in existing focused SwiftPM composer suites and new cohesive remote
comment suites. AppKit/runtime tests belong in the existing component/hosted split.
Prove same-path host isolation, generations, old/new paths and digest projection,
summary navigation, draft lifecycle, and mixed formatting. Run focused SwiftPM
tests with `swift test --no-parallel --disable-code-coverage --filter <suite>`.

Replan only if existing capture owners cannot expose required authority without
changing their semantics. Do not introduce new transport or connection machinery.

## Task 2: Observability and review

Inspect the existing composer send, Files, Git, and action trace/Activity policy.
Capture bounded operation results and relevant failure events using those owners.
Add instrumentation only for a demonstrated missing action/lifecycle boundary;
do not create Activity noise for draft typing or log paths, comments, source text,
formatted output, credentials, destinations, or remote identity metadata.

Verify content omission and applicable event counts with focused tests. Spec review
must cover task 1 and observability before quality review. Resolve blocking findings
and rerun affected checks before live acceptance.

## Task 3: Build and live acceptance

Run `just generate` after source membership changes. Build with
`just build-debug-app`; all Xcode workflows use the justfile's shared DerivedData.
Use `just focused-test <scheme> <selector>` for focused Xcode verification with
serial execution and `-enableCodeCoverage NO`. Do not run competing Xcode builds.
Run `swiftlint lint --no-cache --only-rule file_length` across the repository and
`git diff --check`. Run renderer tests/freshness checks if renderer assets change.

In IbudoDebug, use the user-approved `mini` SSH profile. Exercise source range
creation, edit/cancel/delete, remote old/new diff comments, summary navigation and
reopening, tab/repository isolation, unavailable-source behavior, and formatted
Send into a harmless input receiver. Verify failed sends preserve the draft and
matching successful send/clear removes comments and annotations. Keep unrelated
user panes/drafts intact; inspect before any app restart because drafts are ephemeral.

Save bounded trace/Activity evidence under `.build/verification/composer-06/`.
Record timestamps, outcome counts, privacy checks, and unexercised cases in the
completion document. Do not claim runtime behavior solely from code or tests.
Preserve known broader-suite failures as separately reported limits, not new scope.

## Completion criteria

All required behavior has automated or live evidence; spec and quality review have
no unresolved blocking findings; required lint/build checks pass; relevant traces
and Activity evidence are captured with no protected payloads. Update completion
evidence only to match observed results. Leave changes uncommitted.

## Outcome

Completed on 2026-09-30. Implementation, focused tests, live mini SSH verification, and trace/Activity evidence are recorded in `docs/specs/2026-09-30-ibudo-composer-06-completion.md`. No commit was made.
