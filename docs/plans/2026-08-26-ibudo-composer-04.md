# Ibudo Composer 04 implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add session-only local source comments to workspace-tab composer drafts, with file-preview gutter entry and markers, one composer summary pill, exact `Comments:` serialization, and matching-draft send and clear behavior.

**Architecture:** Extend `ComposerDraft` with validated local source-comment values in `IbudoCore`. `WorkspaceTabStore` remains the only mutation owner. File previews receive tab-scoped projections and typed mutations from `Ibudo`, while AppKit owns source geometry and SwiftUI owns transient editors and summaries. Composer send snapshots and renders the complete draft once, then clears only an unchanged submitted draft after successful terminal paste.

**Tech Stack:** Swift 6, SwiftUI, AppKit, TextKit, Swift Testing, XCTest, existing `WorkspaceTabStore`, `ComposerActionHandlers`, `TerminalRuntimeRegistry`, XcodeGen, and repository `just` recipes.

**Source Spec:** `docs/specs/2026-08-26-ibudo-composer-04-design.md`

---

## Repo reconciliation

- Verified: the approved source specification maps to catalog task `composer.04: File Preview Selection Chips` and is currently untracked. Preserve it without editing.
- Verified: the only other dirty baseline file is the untracked spike record at `docs/spikes/2026-08-26-composer-04-source-comment-spike.md`. Preserve it without editing.
- Verified: the catalog requires local file selection chips, local path and range provenance, draft ownership, send/discard clearing, storage-rule compliance, and remote exclusion.
- Verified: the completion tracker marks `composer.03` and `file-preview.03` complete and `composer.04` not started. It also marks `file-preview.02`, `.04`, `composer.01`, and `.02` complete.
- Verified: `composer.03` appends a snippet to `ComposerDraft.bodyText` only. Source-comment work must preserve that behavior and its terminal/SSH fallbacks.
- Verified: `ComposerDraft` currently owns only `bodyText`; `hasAuthorContent` trims only for emptiness and `renderableBodyText` returns the exact body.
- Verified: `ComposerTabState` belongs to `WorkspaceTabRecord`, and `WorkspaceTabComposerProjection` already projects the complete draft and presentation for one explicit tab.
- Verified: `WorkspaceTabStore.updateComposerDraftBody` clears stale send errors, while `clearComposerDraftBody(matchingSubmittedBody:)` compares only body text. The latter is insufficient once comments can change during delivery.
- Verified: `ComposerActionHandlers` sends `renderableBodyText`, clears through a body-only callback, keeps the composer visible after successful delivery, and preserves the draft on unavailable or failed delivery.
- Verified: `ComposerActionRuntimeHandlers` is the single production adapter to `TerminalRuntimeRegistry.pasteText`. Its send trace records tab and target metadata but no body text.
- Verified: `LocalFileLocation` normalizes absolute paths, rejects remote and malformed paths, treats the normalized absolute path as file identity, and can retain a validated root path for display.
- Verified: `FilePreviewPaneView` already distinguishes source mode from rendered Markdown. Source comments must be available only for complete or truncated local text while source mode is active.
- Verified: `FilePreviewTextHost` owns the read-only `NSTextView`, wrapping, scrolling, TextKit layout, and `FilePreviewLineNumberGutterView`. The current gutter already maps wrapped fragments to one-based logical lines.
- Verified: `PaneContentRenderRequest` carries the explicit workspace-tab ID, pane ID, and `FilePreviewPaneContext`. This is enough to reject stale entry callbacks without adding pane identity to the source-comment item.
- Verified: `FilePreviewRuntimePaneBridge` is the production seam between the file-preview runtime and `IbudoAppShell`; `FilesRuntimeCoordinator` builds that renderer and already owns access to workspace and file-preview runtime state.
- Verified: main and detached workspace windows each have explicit composer projection and draft-update closures. Both paths need the same source-comment and remove-all mutation behavior.
- Verified: `SessionSnapshotProjection` serializes workspace, tab, pane, and layout intent but not `ComposerTabState`. Existing tests already prove body drafts do not enter normal session snapshots.
- Verified: SwiftPM discovers new production and pure-test files recursively under current target folders. New Xcode test files need explicit `project.yml` membership and `just generate`; new production files under existing target folders do not need individual entries.
- Verified: `WorkspaceTabStore.swift` is 907 lines, `ComposerDrawerView.swift` is 738 lines, `FilePreviewTextView.swift` is 672 lines, and `FilePreviewPaneViewTests.swift` is 862 lines. Add cohesive composer-store, gutter, source-comment UI, and test files instead of pushing these files toward the 1,000-line SwiftLint error.
- No contradiction exists between the approved specification, catalog, completion tracker, ADRs, spike findings, storage contract, or current implementation.

## Local command policy

- Do not commit, branch, stage, push, or open a pull request unless the user explicitly requests it.
- Preserve the untracked approved specification and spike record. Do not rewrite, move, stage, or delete them during implementation.
- Add failing focused tests before each implementation slice when practical. A focused Xcode selector that runs zero tests is failed evidence.
- Keep pure model, serialization, reducer, and action behavior in SwiftPM tests. Use Xcode tests only for AppKit geometry, SwiftUI/AppKit focus, production composition, or app-host behavior.
- Run every Swift, SwiftPM, SwiftLint, XcodeGen, Xcode, and Swift/Xcode-wrapping `just` command outside sandboxed execution.
- Use `just focused-test <scheme> <selector>` for Xcode checks. It preserves shared DerivedData, serial workers, and `-enableCodeCoverage NO`.
- Run `just generate` after `project.yml` changes. Do not hand-edit `Ibudo.xcodeproj/project.pbxproj`.
- Format only changed Swift files. Do not run unrelated repository-wide rewrites.
- After any Swift change, run `swiftlint lint --no-cache --only-rule file_length` across the repository. It must exit successfully with no error-level findings. Warning-level findings are accepted.
- Run `git diff --check` before presenting implementation evidence.
- Do not put reusable build state under `/private/tmp`. Remove any disposable `/private/tmp/ibudo-*` directory created for verification.
- The user owns final interaction acceptance for pointer-only comment initiation, focus, wrapping, compact and narrow layout, hover timing, keyboard flow after entry opens, and VoiceOver behavior for existing comments and composer controls. Automated tests and a debug build do not replace that signoff.

## File and ownership map

Preferred new file and suite names may adapt to current naming if responsibility, dependency direction, target membership, and evidence remain equivalent.

- Create: `IbudoCore/Composer/ComposerSourceCommentContracts.swift`
  Owns source-comment ID, inclusive line range, validation, bounded UTF-8 selected-text capture, path/range labels, and immutable source provenance.
- Modify: `IbudoCore/Composer/ComposerContracts.swift`
  Owns `ComposerDraft.sourceComments`, author-content semantics, and exact pure `renderableText` serialization while retaining `renderableBodyText` as a body-only compatibility helper.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns composer mutation result cases and preserves existing projection and compatibility accessors.
- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+Composer.swift`
  Move the existing composer methods here, then own body-preserving edits, add/update/remove/remove-all, whole-draft clear, matching full-draft clear, error reset, and explicit-tab behavior.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Removes only the composer methods moved to the cohesive extension. General tab, pane, focus, and sidebar behavior stays unchanged.
- Modify/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`
  Keeps existing body, presentation, target, and diagnostic coverage.
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerSourceCommentContractSwiftPMTests.swift`
  Proves validation, 64 KiB capture, path/range formatting, ordering, and exact serialization.
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
  Keeps existing composer behavior and updates body-only clear expectations to whole-draft semantics where required.
- Create/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+SourceComments.swift`
  Proves source-comment mutations, duplicates, overlap, tab isolation, body preservation, error clearing, and matching full-draft clearing.
- Modify: `IbudoCommands/Composer/ComposerActionHandlers.swift`
  Owns full-draft send submission, `renderableText` delivery, whole-draft clear, and full-snapshot conditional clear.
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ComposerActionSwiftPMTests.swift`
  Proves comments-only and mixed send availability, exact submission output, success clearing, concurrent-mutation safety, and failure preservation.
- Modify: `Ibudo/ComposerActionRuntimeHandlers.swift`
  Adapts the full draft to store and paste operations and records bounded comment count without content.
- Modify/Test: `IbudoTests/Commands/ComposerActionTests.swift`
  Keeps registered action and production adapter behavior aligned with whole-draft clear and send.
- Create/Test: `IbudoTests/ComposerSourceCommentRuntimeTests.swift`
  Proves typed runtime mutation wiring, exact terminal paste, target focus behavior, refresh, privacy, and current-tab/path rejection. Add it to `IbudoComponentTests`, not the app-host integration target, unless a test truly requires `IbudoDebug.app`.
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Adds comment text, selected source, and path sentinels to the existing normal-restart exclusion test without changing storage production code.
- Create: `IbudoAppShell/FilePreview/FilePreviewSourceCommentGutter.swift`
  Owns the widened gutter, marker and add hit regions, pointer-only range selection, logical-line geometry, marker drawing, marker accessibility, and test hooks. Move the existing gutter implementation here rather than duplicate it.
- Modify: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
  Passes marker projection, source-selection callbacks, and explicit text-view focus requests between SwiftUI and the AppKit host while preserving native source selection, Copy, Find, wrapping, and scrolling.
- Create: `IbudoAppShell/FilePreview/FilePreviewSourceCommentsView.swift`
  Owns the pane-local entry editor, management panel, validation feedback, transient state, Command-Return, Escape ordering, and full-value accessibility labels.
- Modify: `IbudoAppShell/FilePreview/FilePreviewPaneView.swift`
  Gates comments to local text source mode, derives matching comments by normalized path, cancels transient UI on source replacement or pane teardown, and layers the editor or management panel at the AppKit anchor.
- Modify: `Ibudo/FilePreview/FilePreviewRuntimePaneBridge.swift`
  Supplies the current tab-owned draft projection and typed source-comment mutations to the AppShell preview.
- Modify: `Ibudo/Runtime/FilesRuntimeCoordinator.swift`
  Resolves the request's current tab and pane, rejects stale tab/path callbacks, creates stable IDs, applies store mutations, and refreshes projections. It stores no comment state.
- Create: `IbudoAppShell/AppChrome/ComposerSourceCommentsView.swift`
  Owns the aggregate pill, bounded scrolling summary, hover delay, keyboard activation, full accessibility values, and immediate Remove All Comments control.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  Projects active-draft comment count and summary rows into `AppShellComposerModel`.
- Modify: `IbudoAppShell/AppChrome/ComposerDrawerView.swift`
  Places the aggregate control without shrinking the editor below a usable compact height and routes remove-all through a typed mutation.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Carries the remove-all closure to `ComposerDrawerView` without adding a new registered action.
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
  Carries the same typed remove-all closure for main and detached windows.
- Modify: `Ibudo/IbudoApp.swift`
  Supplies the selected tab's remove-all mutation and refresh for the main window.
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
  Supplies the detached tab's exact projection and mutations without falling back to another selected tab.
- Discovery: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Reuse its existing exact-tab composer projection and `refresh()` behavior. Add no comment content to action context and change this file only if current projection invalidation proves insufficient.
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
  Passes projection invalidation into `FilesRuntimeCoordinator` and exposes only the typed file-preview renderer behavior needed by production composition.
- Create/Test: `IbudoTests/FilePreviewSourceCommentTests.swift`
  Owns AppKit gutter geometry, pointer-only selection, marker projection, focus, IME, stale source, editor, management panel, layout, and accessibility tests. Exclude it from wildcard unit membership and add it explicitly to `IbudoComponentTests` instead of growing `FilePreviewPaneViewTests.swift` beyond its cohesive existing scope.
- Create/Test: `IbudoTests/ComposerSourceCommentsViewTests.swift`
  Owns aggregate pill, summary, scrolling, compact/narrow layout, full accessibility values, and remove-all projection tests. Exclude it from wildcard unit membership and add it explicitly to `IbudoComponentTests`.
- Modify/Generated: `project.yml` and `Ibudo.xcodeproj/project.pbxproj`
  Add new Xcode test files to their intended targets, then regenerate. Production sources remain directory-discovered.
- Create after implementation, automated evidence, and user acceptance: `docs/specs/2026-08-26-ibudo-composer-04-completion.md`
  Records exact evidence and held exclusions.
- Modify only after the same acceptance gate: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Marks only `composer.04` complete and links the completion record.

## Contract values

Preferred initializer and private-helper names may adapt. The values and observable rules below do not.

```text
ComposerSourceCommentID
  stable opaque value

ComposerSourceLineRange
  startLine: positive one-based line
  endLine: positive one-based inclusive line
  invariant: startLine <= endLine

ComposerSourceComment
  id
  location: validated LocalFileLocation
  lineRange
  selectedText: creation-time displayed source snapshot
  selectedTextWasTruncated
  commentText: outer whitespace trimmed once

ComposerDraft
  bodyText
  sourceComments: creation order
```

- Store at most 65,536 UTF-8 bytes of selected source per item. Truncate only at a valid scalar boundary and set `selectedTextWasTruncated` when any byte is omitted.
- Reject empty or whitespace-only comment text. Preserve internal line breaks and blank lines.
- Treat `location.path` as item file identity. Use `rootPath` only to derive a contained root-relative display label; otherwise show the normalized absolute path.
- Preserve duplicate, adjacent, and overlapping items as independent array entries with independent IDs.
- Updating changes only `commentText`. It does not replace the ID, provenance, selected snapshot, order, or range.
- `hasAuthorContent` is true for non-whitespace body text or at least one valid source comment.
- `renderableBodyText` remains the unchanged body only. `renderableText` is the send contract.

Exact output examples:

```text
Comments:
- /workspace/Sources/App.swift:L10
  rename this value
```

```text
Refactor this branch.

Comments:
- /workspace/Sources/App.swift:L10-L14
  first line
  second line
```

- Omit empty sections.
- With both body and comments, append exactly `\n\nComments:\n` to the unchanged body.
- With comments only, begin at `Comments:` with no leading blank line.
- Serialize items in creation order. Use `:Lx` for one line and `:Lx-Ly` for a range.
- Encode each original path character once: `\` becomes `\\`, carriage return becomes `\r`, and line feed becomes `\n`. Do not escape replacement backslashes again.
- Prefix every physical comment line, including internal blank lines, with two spaces.
- Never serialize selected text, truncation state, ID, root path, pane ID, tab ID, workspace ID, or file metadata.

## State and safety boundaries

- The selected workspace-tab draft is the only source-comment owner. File previews and composer UI derive values from it and keep only transient editor or popover state.
- Routine body or source-comment edits clear stale send errors. They do not create Activity Events, session writes, or content-bearing traces.
- `composer.clear` clears body and all source comments immediately while preserving drawer presentation and target state.
- Remove All Comments clears source comments immediately while preserving body and presentation.
- A send submission captures `submittedDraft`, `renderedText`, and target once. Delivery uses `renderedText`; successful cleanup compares the whole current draft to `submittedDraft`.
- Failed or unavailable delivery leaves the complete draft unchanged. Successful delivery of a stale snapshot leaves the newer draft unchanged.
- Normal session snapshots, restore payloads, and storage schemas remain unchanged and contain no draft, comment, selected source, or path content.
- Closing a workspace tab discards its in-memory comments with that tab. Normal app quit discards them. Crash recovery remains outside this task.
- Remote file identity, diff identity, GitHub comments, durable annotations, hashes, modification dates, stale warnings, range rebasing, range merging, and file-move migration remain absent.
- File refresh does not mutate stored ranges. Draw markers only for stored lines that exist in the currently displayed source; keep out-of-view and now-nonexistent items in the composer summary.
- A stale file-preview callback must fail before creating an item if the explicit tab is missing, the pane is gone, the pane is no longer a local file preview, or its current normalized path differs from the captured path.
- Source-comment text, selected source, body text, absolute paths, clipboard content, terminal output, and environment values must not enter Activity or traces. Composer send may record comment count, target kind, result, and bounded diagnostic code.

## Task order

```text
Task 1 core values and serialization
  -> Task 2 workspace-tab ownership and mutations
  -> Task 3 send, clear, paste, restore, and privacy
  -> Task 4 AppKit gutter geometry and marker projection
  -> Task 5 source entry, management, and runtime wiring
  -> Task 6 aggregate composer summary
  -> Task 7 full verification, user acceptance, and closeout
```

Each task must compile and leave its completed layer coherent. Do not expose live add controls until the mutation and stale-callback paths exist.

### Task 1: Add pure source-comment values and exact serialization

**Goal:** `IbudoCore` can validate, retain, and serialize local source comments without importing pane runtime, AppShell, storage, commands, or terminal runtime code.

**Files / Ownership:**

- Create: `IbudoCore/Composer/ComposerSourceCommentContracts.swift`
- Modify: `IbudoCore/Composer/ComposerContracts.swift`
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerSourceCommentContractSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ComposerContractSwiftPMTests.swift`

**Contract Delta:**

- Add the ID, inclusive line range, source-comment, validation error, and bounded selected-text behavior from Contract values.
- Require a validated `LocalFileLocation`. Do not accept strings that can bypass local path validation.
- Keep source provenance immutable after construction.
- Add `ComposerDraft.sourceComments`, comments-aware `hasAuthorContent`, and deterministic `renderableText`.
- Preserve `bodyText` exactly. Keep `renderableBodyText` for current body-only callers until Task 3 migrates send.
- Derive root-relative display paths only when the validated root contains the normalized path. Do not inspect Git repositories or the filesystem for labels.

**Required Evidence:**

- Add failing pure tests first for invalid ranges, whitespace comments, remote paths, multibyte truncation at 65,536 bytes, and output formatting.
- Run:

```sh
swift test --filter ComposerSourceCommentContractSwiftPMTests
swift test --filter ComposerContractSwiftPMTests
```

- Expected passing evidence:
  - zero, negative, and descending ranges fail;
  - absolute and root-relative local inputs normalize through `LocalFileLocation`, while remote inputs fail;
  - comment outer whitespace trims once and internal blank lines remain;
  - ASCII and multibyte selected text never exceed 65,536 UTF-8 bytes and remain valid Swift strings;
  - body-only, comments-only, and mixed drafts report the right author-content state;
  - output matches the exact separators, indentation, range labels, ordering, and omission rules;
  - path backslash, carriage return, and line feed encoding occurs once;
  - selected text, ID, root path, and metadata never appear in output;
  - duplicates and overlapping items remain separate and ordered.

**Implementation Guidance:**

- Use one pure constructor or factory for comment validation and selected-text bounding. Store only valid items in a draft.
- Use UTF-8 prefix truncation that backs up to a valid boundary. Do not truncate by Swift character count or UTF-16 count.
- Serialize with small pure helpers. Treat path and comment content as opaque strings, not Markdown, XML, or shell syntax.

**Allowed Freedom:**

- Choose throwing initializers or a pure validation result that matches current core conventions.
- Use a UUID-backed or string-backed opaque ID. Tests may construct deterministic values.

**Do Not Change:**

- Do not add image attachments, generic context items, diff or remote provenance, target-specific formats, shell comments, storage conformance, or terminal paste encoding.
- Do not trim, normalize, or rewrite body text.

**Replan If:**

- `LocalFileLocation` cannot represent every accepted local path without weakening its current validation.
- Exact serialization requires target-specific behavior or terminal-runtime knowledge.

### Task 2: Make workspace-tab drafts the mutation authority

**Goal:** Every source-comment mutation is explicit-tab, validated, isolated, body-preserving where required, and observable through the existing composer projection.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+Composer.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
- Create/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+SourceComments.swift`

**Contract Delta:**

- Move existing composer projection and mutation methods into the cohesive store extension without changing callers yet.
- Add explicit-tab mutations for add, comment-text update by ID, remove by ID, remove all, whole-draft clear, and whole-draft clear when equal to a submitted snapshot.
- Return distinct updated, tab-not-found, comment-not-found, and invalid-comment outcomes. Never fall back to the store's selected tab.
- Add appends one validated item to the named tab in creation order.
- Update trims and validates the new text, then changes only `commentText` for the matching ID.
- Remove one and Remove All preserve body and presentation. Whole-draft clear preserves presentation and target state.
- Body updates and composer-focused snippet appends preserve source comments.
- Routine body/comment mutations clear stale send errors. A no-op conditional clear of a newer draft must not remove its error or content as an incidental side effect.
- Tab switching, workspace switching, drawer hide/show, compact/expand, target changes, and source refresh leave each tab's comments intact.

**Required Evidence:**

- Add failing store tests first.
- Run:

```sh
swift test --filter WorkspaceTabStoreSwiftPMTests
swift test --filter SnippetActionSwiftPMTests
```

- Expected passing evidence:
  - one tab's add, update, delete, remove-all, body edit, and whole clear do not affect another tab;
  - missing tab, missing ID, and invalid update do not mutate any draft;
  - duplicates, adjacent ranges, and overlaps remain independent items;
  - editing preserves ID, order, path, range, and selected snapshot;
  - Remove All preserves body; whole clear removes body and comments but preserves presentation and focus;
  - matching full-draft clear removes the submitted snapshot only;
  - body or comment mutation makes the snapshot comparison fail and preserves the newer draft;
  - snippet append changes body only and keeps comments;
  - closing a tab discards its source comments with the tab record.

**Implementation Guidance:**

- Keep the array in `ComposerDraft`; do not add a dictionary, cache, observable comment store, or file-preview field.
- Compare `ComposerDraft` values directly for conditional cleanup.
- Split the existing composer methods out of `WorkspaceTabStore.swift` before adding mutation logic. This is a cohesive ownership move required by the file-length limit.

**Allowed Freedom:**

- Use one mutation result enum with associated bounded validation reason, or separate add/update results if that reads more clearly and remains explicit.
- Keep compatibility wrappers such as `clearComposerDraftBody` only while existing callers migrate in Task 3. Remove them if no caller remains.

**Do Not Change:**

- Do not alter general tab lifecycle, pane lifecycle, focus reduction, sidebar state, workspace persistence, or target resolution.
- Do not create Activity Events, traces, snapshot writes, confirmations, or undo for comment mutations.

**Replan If:**

- Explicit-tab mutation cannot be preserved through the existing workspace-store lookup.
- Moving composer methods reveals cross-file private access that would require broadening unrelated store APIs.

### Task 3: Send and clear the complete draft safely

**Goal:** Composer actions deliver the exact rendered draft, clear body and comments only after a matching successful send or explicit clear, and retain all content after failure or concurrent mutation.

**Files / Ownership:**

- Modify: `IbudoCommands/Composer/ComposerActionHandlers.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ComposerActionSwiftPMTests.swift`
- Modify: `Ibudo/ComposerActionRuntimeHandlers.swift`
- Modify/Test: `IbudoTests/Commands/ComposerActionTests.swift`
- Create/Test: `IbudoTests/ComposerSourceCommentRuntimeTests.swift`
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Evolve `ComposerSendSubmission` to carry `workspaceTabID`, `submittedDraft`, `renderedText`, and `target`.
- Compute `renderedText` once from the captured draft before delivery. Pass that exact value to `TerminalRuntimeRegistry.pasteText` without appending Return.
- Make comments-only drafts sendable when a terminal-like target exists.
- Replace body-update clear callbacks with whole-draft clear and matching full-draft clear callbacks.
- Keep the composer visible, clear the send error, and restore existing target focus after a matching delivered result.
- On delivery success with a newer current draft, report send success and keep the newer draft. The delivered text remains the captured `renderedText`.
- On unavailable or failed delivery, preserve the complete draft and keep existing bounded inline error behavior.
- Add `comment.count` to the send trace. Do not add content, source paths, body length, selected-source length, or unbounded labels.
- Prove normal session projection excludes source-comment values without changing `IbudoStorage`, session payloads, or restore planners.

**Required Evidence:**

- Add failing action and runtime tests first.
- Run:

```sh
swift test --filter ComposerActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentRuntimeTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
```

- Confirm every Xcode selector executes at least one test.
- Expected passing evidence:
  - comments-only and body-plus-comments availability follows `hasAuthorContent` and target availability;
  - submission carries the whole draft and exact rendered text;
  - terminal paste receives exact `Comments:` payloads and no Return;
  - matching success clears body and comments and restores the existing target focus behavior;
  - body edit, add, update, delete, or remove-all during delivery prevents post-send clearing;
  - unavailable and failed paste preserve body, comments, presentation, and item IDs;
  - explicit `composer.clear` clears body and comments with no confirmation;
  - session JSON contains none of the sentinel body, comment, selected source, absolute path, `sourceComments`, or `composerState` values;
  - traces include bounded result, diagnostic, target kind, and comment count only.

**Implementation Guidance:**

- Keep `TerminalRuntimeRegistry.pasteText` unchanged. Composer owns text construction; terminal runtime owns bracketed paste and control-byte safety.
- Keep the registered action IDs unchanged. Remove All Comments is a typed UI/store mutation, not a new public command action.
- Add the new runtime test file to `IbudoComponentTests` and exclude it from wildcard unit membership if it imports `Ibudo` production composition.

**Allowed Freedom:**

- Preserve a computed `bodyText` compatibility property on submission during migration only if no production delivery path can accidentally use it instead of `renderedText`.
- Add one bounded comment-count trace attribute name consistent with current diagnostics naming.

**Do Not Change:**

- Do not add Copy Output, composer preview, history, target picker changes, image sections, paste options, storage migrations, crash restore, or a new action ID.
- Do not log comment text, body text, selected source, absolute paths, clipboard content, terminal output, or environment values.

**Replan If:**

- Exact `renderedText` cannot reach terminal paste without changing terminal encoding behavior.
- Existing send dispatch can become asynchronous in a way that makes the full-draft snapshot cross a non-Sendable boundary.

### Task 4: Add logical-line gutter selection and marker geometry

**Goal:** The native source host can select one displayed logical line or inclusive range through pointer interaction in a dedicated gutter region and draw current tab/path markers without disturbing native text selection.

**Files / Ownership:**

- Create: `IbudoAppShell/FilePreview/FilePreviewSourceCommentGutter.swift`
- Modify: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
- Create/Test: `IbudoTests/FilePreviewSourceCommentTests.swift`
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Move `FilePreviewLineNumberGutterView` and its geometry helpers into the new cohesive gutter file.
- Widen the gutter for non-overlapping marker, add, and line-number regions. The marker hit target must be wider than its drawn dot or rail.
- Reveal the add affordance for the hovered logical line. Start comment selection only when pointer-down occurs in the add region.
- Click selects one logical line. Forward and reverse drag emit the same normalized inclusive range on release.
- Resolve wrapped fragments to their logical source line. Emit a vertical anchor beneath the final selected logical line for SwiftUI editor placement.
- Draw a dot for single-line coverage and a rail for multiline coverage. Shared visual coverage never merges items in the draft.
- Activating a marker emits the logical line so SwiftUI can list every stored item whose range contains it.
- Recompute geometry and markers after projection, source content, wrap mode, layout, or scroll changes.
- Keep comment initiation pointer-only. Gutter add targets must not accept keyboard range selection or expose accessibility actions that open a new entry editor.
- Preserve native `NSTextView` dragging, source selection, Copy, Find, scrolling, and horizontal behavior outside the dedicated gutter regions.

**Required Evidence:**

- Add failing geometry and input tests first.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewSourceCommentTests
```

- Expected passing evidence:
  - gutter click emits one logical line;
  - forward and reverse drags emit identical inclusive ranges;
  - wrapped fragments map to one logical line and marker anchor;
  - pointer gestures in source text remain native selection and do not emit comment selection;
  - marker and add hit regions do not overlap, while marker hit targets exceed drawn shapes;
  - dot, rail, overlap, duplicate, scroll, wrap, content, and layout updates redraw correctly;
  - stored lines outside the current displayed line count draw no marker and are not clamped;
  - keyboard input and accessibility actions cannot select a comment range or open a new entry editor;
  - source Copy Selection and Find remain usable.

**Implementation Guidance:**

- Keep all pointer-to-line and fragment-to-line mapping at the AppKit/TextKit boundary.
- Reuse the existing line-start index and layout manager. Do not add another renderer or perform file reads from the gutter.
- Pass only the inclusive range, marker line, and anchor geometry into SwiftUI. Do not put draft state in the gutter.

**Allowed Freedom:**

- Choose exact gutter widths and marker drawing dimensions from the spike, then adjust within the user-owned visual acceptance gate.
- Use custom accessibility children or focusable AppKit elements for existing-marker management if they do not expose comment initiation.

**Do Not Change:**

- Do not make source editable, replace `NSTextView`, alter Markdown rendering, add diff geometry, or read beyond the displayed preview.
- Do not create or mutate source comments in the AppKit view.

**Replan If:**

- TextKit cannot produce stable logical-line anchors for wrapped source under the current layout setup.
- Existing-marker keyboard or accessibility targets require intercepting normal source navigation outside the gutter.

### Task 5: Wire pane-local entry and management to the tab draft

**Goal:** A current local source preview can add, edit, cancel, and delete tab-owned source comments through typed mutations, with explicit focus and stale-source protection.

**Files / Ownership:**

- Create: `IbudoAppShell/FilePreview/FilePreviewSourceCommentsView.swift`
- Modify: `IbudoAppShell/FilePreview/FilePreviewPaneView.swift`
- Modify: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
- Modify: `Ibudo/FilePreview/FilePreviewRuntimePaneBridge.swift`
- Modify: `Ibudo/Runtime/FilesRuntimeCoordinator.swift`
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Discovery: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify/Test: `IbudoTests/FilePreviewSourceCommentTests.swift`
- Modify/Test: `IbudoTests/ComposerSourceCommentRuntimeTests.swift`

**Contract Delta:**

- Gate entry and markers to `.ready(.text)` while source mode is active. Complete and truncated local text are eligible; rendered Markdown, image, Quick Look, metadata, binary, directory, missing, failed, and remote content are not.
- Capture selected text only from the displayed `FilePreviewTextContent`. Slice from the start of the first logical line through the content end of the last logical line, preserving separators inside the range and excluding a trailing separator after the final line.
- Show pane-local entry beneath the final selected line with display path, `Lx` or `Lx-Ly`, a bounded source excerpt, multiline input, Add, and Cancel.
- After the entry editor appears from gutter selection, explicitly request and acquire first responder for its text input.
- Visibly label the source excerpt as truncated when the core capture omits bytes.
- Trim and validate on Add. Empty input keeps the editor open with bounded validation feedback. Command-Return adds unless the text view has IME marked text. Escape or Cancel closes without mutation.
- Click-away leaves the editor open and preserves typed text.
- After Add, Cancel, or Escape, explicitly restore first responder to the current source text view. If the preview is no longer current, close without attempting focus.
- Marker activation opens a pane-local management panel listing every comment whose literal stored range contains that logical line. Duplicate same-range items remain separate rows.
- Each management row can edit comment text and delete that exact ID. Command-Return saves valid edits; Escape closes the top editor or management panel first.
- Changing source location or leaving the pane cancels entry and management state before replacement content appears.
- Runtime add callbacks carry the explicit tab ID, pane ID, and captured `LocalFileLocation`. Re-read current pane context before mutation and reject stale or missing targets. Never fall back to the selected tab or replacement file.
- Every pane in the same tab with the same normalized path derives markers from that tab's draft. Other tabs remain independent.
- AppShell owns only transient selection/editor/panel state. `FilesRuntimeCoordinator`, `FilePreviewRuntimeModel`, and pane context store no source-comment collection.

**Required Evidence:**

- Add failing UI and runtime tests first.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewSourceCommentTests
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentRuntimeTests
```

- Expected passing evidence:
  - single and multiline entry captures only displayed source and creates one validated item;
  - truncated preview entry never requests more file content and marks a 64 KiB excerpt when needed;
  - whitespace input stays open and does not mutate the draft;
  - opening entry from gutter selection makes the entry editor the first responder;
  - Add, Cancel, and Escape restore the current source text view as first responder;
  - marked IME text blocks Add and Save;
  - click-away preserves open typed input;
  - marker panel lists duplicates and overlaps, edits only comment text, and deletes by stable ID;
  - edit/delete/add update every matching same-tab pane and the composer projection immediately;
  - tab switch isolates comments;
  - source replacement closes transient UI and a stale callback cannot add to the old or new path;
  - source refresh keeps literal ranges and selected snapshots, hides nonexistent marker coverage, and leaves summary items intact;
  - no routine mutation creates an Activity Event, trace span, or persistence request.

**Implementation Guidance:**

- Create the stable item ID at the production mutation bridge, then pass one validated item to `WorkspaceTabStore`.
- Publish refresh only after an updated result. Preserve input on validation or stale-result failure so the UI can show a bounded error.
- Keep editor and panel overlay ownership in `FilePreviewPaneView`; use the AppKit-emitted anchor rather than recomputing text geometry in SwiftUI.
- Use the same current preview identity check for Add, Update, and Delete when they originate from a pane. Remove All remains tab-draft scoped from the composer.

**Allowed Freedom:**

- Choose a small typed AppShell callback bundle instead of several closure parameters if it carries explicit tab/path identity and no state.
- Use popover-like or overlay presentation from the spike, provided it stays pane-local, anchored, keyboard reachable, and open on click-away.

**Do Not Change:**

- Do not add a comment store, file-preview persistence field, generic attachment layer, action payload containing comment/source content, navigation service, stale-source warning, rebase, merge, hash, or file watcher mutation.
- Do not enable comment entry in rendered Markdown or non-text previews.

**Replan If:**

- Current pane identity cannot be revalidated at mutation time without adding a new broad runtime lookup API.
- Explicit first-responder restoration cannot be verified for both source entry and management editing.

### Task 6: Add one aggregate composer comment summary

**Goal:** The active draft exposes one compact, keyboard-accessible source-comment pill and bounded read-only summary, with immediate remove-all behavior that preserves body text.

**Files / Ownership:**

- Create: `IbudoAppShell/AppChrome/ComposerSourceCommentsView.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Modify: `IbudoAppShell/AppChrome/ComposerDrawerView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Discovery: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Create/Test: `IbudoTests/ComposerSourceCommentsViewTests.swift`
- Modify/Test: `IbudoTests/ComposerSourceCommentRuntimeTests.swift`
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Project summary rows from `ComposerDraft.sourceComments` for the exact active tab. Rows contain derived display path, line/range label, full comment text for accessibility, and visually truncated values for layout.
- Show `1 comment` or `N comments` in one aggregate pill. Do not create one pill per item.
- Open the same summary through click, Return/Space keyboard activation, and optional hover. Hover uses a short delayed dismissal so moving from pill to summary does not close it.
- Give the summary an explicit maximum height and internal scroll view. Long path and comment display truncates visually without altering stored values.
- Keep summary rows read-only and non-navigating in `.04`. Individual edit and delete stay in matching source previews. Do not add a file navigation service.
- Add an immediate Remove All Comments control with no confirmation or undo. It calls the explicit active-tab mutation, preserves body and presentation, and refreshes main or detached window projection.
- Keep the existing Clear Composer control as the whole-draft discard.
- In compact, expanded, and narrow layouts, place the pill with draft context while retaining a usable text-editor height and send/error controls.
- Expose full path, line/range, and comment values to accessibility. Make pill activation and Remove All keyboard reachable.

**Required Evidence:**

- Add failing summary and composition tests first.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentsViewTests
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentRuntimeTests
```

- Expected passing evidence:
  - singular and plural labels use the active tab count;
  - click and keyboard activation show the same rows as hover;
  - hover dismissal tolerates the pill-to-summary gap;
  - summary height is bounded and enough rows scroll;
  - compact, expanded, and narrow layouts retain usable composer editor and controls;
  - long paths/comments truncate visually while accessibility exposes full values;
  - Remove All clears comments only and refreshes source markers immediately;
  - Clear Composer clears body and comments;
  - switching tabs or windows changes the summary to that exact tab;
  - detached-window remove-all cannot mutate the main window's selected tab by fallback.

**Implementation Guidance:**

- Keep pill and summary code outside `ComposerDrawerView.swift`; integrate with a small model and callback.
- Derive summary content from `WorkspaceTabComposerProjection`. Do not cache rows independently.
- Use the same typed store mutation in main and detached windows. Refresh projection after an updated result only.

**Allowed Freedom:**

- Tune summary height, row spacing, truncation lines, and hover delay during user-owned acceptance without changing the information or control set.
- Choose an anchored popover or overlay that stays within the composer drawer and passes narrow-layout evidence.

**Do Not Change:**

- Do not add per-item composer editing, per-item composer deletion, source excerpts in summary, mandatory navigation, preview output, Copy Output, history, new actions, or a composer redesign.
- Do not shrink the text editor to an unusable strip in compact mode.

**Replan If:**

- The current fixed drawer heights cannot fit the accepted compact control without a product-visible layout decision.
- Main and detached windows cannot share exact-tab mutation behavior without adding implicit selected-tab fallback.

### Task 7: Verify the full behavior and close `composer.04`

**Goal:** One implementation state passes pure, component, integration, build, privacy, restore, and file-length checks, then receives user-owned interaction acceptance before completion records change.

**Files / Ownership:**

- Verify every production, test, and generated file changed by Tasks 1 through 6.
- Create only after all automated evidence and user acceptance: `docs/specs/2026-08-26-ibudo-composer-04-completion.md`
- Modify only after the same gate: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- No production behavior is added in this task. It gathers evidence, resolves regressions within scope, and records completion.
- The completion document maps every catalog and design exit criterion to exact automated or user-owned evidence.
- Change only the `composer.04` tracker row from `Not started` to `Complete`. Leave `.05`, `.06`, and every other task unchanged.

**Required Evidence:**

1. Run focused pure suites:

```sh
swift test --filter ComposerSourceCommentContractSwiftPMTests
swift test --filter ComposerContractSwiftPMTests
swift test --filter WorkspaceTabStoreSwiftPMTests
swift test --filter ComposerActionSwiftPMTests
swift test --filter SnippetActionSwiftPMTests
```

2. Run the full pure suite:

```sh
just swiftpm-test
```

3. Run focused Xcode suites, with selectors adjusted only to actual nonzero test suites:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/SessionSnapshotProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentsViewTests
just focused-test IbudoComponentTests IbudoComponentTests/ComposerSourceCommentRuntimeTests
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewSourceCommentTests
```

4. Run the relevant full Xcode layers after focused tests pass:

```sh
just unit-test
just component-test
just integration-test
```

5. Regenerate and build the debug app:

```sh
just generate
just build-debug-app
```

6. Run source, privacy, lint, and whitespace checks:

```sh
swiftlint lint --no-cache --only-rule file_length
git diff --check
rg -n "sourceComments|commentText|selectedText|renderedText|comment.count|composer.send" Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoPaneRuntime IbudoStorage IbudoTests SwiftPMTests project.yml
rg -n "ComposerSourceComment|Comments:" IbudoStorage Ibudo/SessionSnapshotProjection.swift Ibudo/SessionRestorePlan.swift Ibudo/SessionRestorePlanner.swift Ibudo/SessionRestoreRowDecoder.swift
```

- Inspect every hit. Expected source and test symbols are not failures.
- Confirm no storage schema or payload writes source comments.
- Confirm traces and Activity never include body, comment text, selected source, absolute paths, clipboard content, terminal output, or environment values.
- Confirm routine comment mutations never dispatch registered actions or persistence triggers.
- Confirm `TerminalRuntimeRegistry.pasteText` receives `renderedText` and remains the only paste-safety owner.
- Confirm `project.yml` includes each new Xcode test in exactly one intended test target and generated changes contain no unrelated membership churn.

7. Build the current `IbudoDebug.app` and hand the user this exact interactive checklist with a real local source file:

- Create a single-line comment by gutter click and a multiline comment by forward and reverse gutter drag.
- Turn wrapping on and confirm add targets, line labels, dots, and rails stay on the correct logical lines while scrolling.
- Create multiple, duplicate, adjacent, and overlapping comments. Confirm marker management lists each independent item.
- Add, cancel, save, edit, delete one, Remove All, and Clear Composer. Confirm focus returns to source after Add, Cancel, and Escape.
- Click outside an entry editor and confirm typed text remains. Change the preview source and confirm the transient editor closes without adding to either file.
- Use normal source selection, Copy Selection, Find, keyboard scrolling, and pointer scrolling before and after comment work.
- Open the same local file in two panes in one tab and confirm both derive the same markers. Switch to a second workspace tab and confirm isolation.
- Use the aggregate pill by pointer and keyboard. Confirm the bounded summary scrolls, long values remain readable through accessibility, and Remove All preserves body text.
- Check compact, expanded, and narrow composer layouts with enough comments to scroll. Confirm the editor remains usable.
- After opening an entry editor by pointer, complete the remaining flow by keyboard, including Add, marker management, edit, delete, pill summary, and remove-all.
- Confirm VoiceOver exposes no action that starts a comment or selects a gutter range. Exercise its labels and actions for existing-marker management, rows, edit, delete, pill, summary, and Remove All.
- Send a comments-only draft and a body-plus-comments draft. Confirm the terminal receives one exact structured payload with no added Return.
- Confirm matching successful send clears body and comments, failed or unavailable send preserves both, and a mutation during delivery is not cleared by older success.
- Confirm no body, comment, source, or absolute path content appears in Activity or runtime trace inspection.

8. Stop and wait for explicit user acceptance. Treat any reported pointer, focus, wrapping, layout, hover, keyboard, accessibility, targeting, serialization, or lifecycle failure as unresolved even if automated tests pass.

9. After acceptance, create the completion document, update only the `composer.04` tracker row, then rerun:

```sh
swiftlint lint --no-cache --only-rule file_length
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-08-26-ibudo-composer-04-completion.md
```

**Implementation Guidance:**

- Record automated evidence and user acceptance separately. Do not claim subjective UI or VoiceOver acceptance from tests.
- If a full-suite failure predates this task, retain focused evidence, report the baseline failure, and do not edit unrelated tests to force green.
- Keep the completion record factual: commands, nonzero selectors, build result, privacy and restore evidence, user acceptance, held exclusions, and exact tracker change.

**Allowed Freedom:**

- Add deterministic test-only source fixtures for long lines, long paths, multibyte selected text, many comments, and IME routing.
- Repeat focused tests through `just build-for-testing` and `just test-without-building` when no source changed.

**Do Not Change:**

- Do not commit, stage, push, open a pull request, or modify the approved specification or spike.
- Do not mark downstream tasks complete or add any excluded remote, diff, persistence, annotation, rebasing, history, preview, or navigation behavior.
- Do not report `composer.04` complete before the user-owned interaction gate passes.

**Replan If:**

- A required acceptance path cannot be tested in its documented SwiftPM, unit, component, or integration layer without changing host dependencies.
- Repository-wide file-length lint reports an error in a changed Swift file that cannot be resolved by the cohesive ownership splits in this plan.
- User-owned acceptance finds an unresolved mismatch with the approved interaction or lifecycle contract.

## Final verification matrix

Completion requires all checks below in one implementation state:

- [ ] Validated local source-comment ID, range, path, selected snapshot, truncation flag, and trimmed multiline text contracts exist in `IbudoCore`.
- [ ] Selected-text storage never exceeds 65,536 UTF-8 bytes and remains valid UTF-8.
- [ ] `ComposerDraft` is the only durable in-session owner; duplicate and overlapping items remain independent and ordered.
- [ ] Explicit-tab store mutations cover add, update, delete, remove-all, whole clear, and matching full-draft clear with bounded failure results.
- [ ] Body edits and composer-focused snippet insertion preserve source comments.
- [ ] Exact body-only, comments-only, and mixed serialization passes, including path encoding and internal blank lines.
- [ ] Send delivers one captured `renderedText`, adds no Return, clears only matching success, and preserves failure or newer mutations.
- [ ] Gutter comment initiation and range selection are pointer-only, use logical lines, preserve native source selection, and keep marker/add hit regions separate.
- [ ] Dot, rail, duplicate, overlap, wrap, scroll, refresh, same-file multi-pane, and nonexistent-line marker behavior passes.
- [ ] Entry and management UI pass Add, Cancel, Escape, click-away, IME, first-responder, edit, delete, stale-source, and pane teardown behavior.
- [ ] One aggregate pill and bounded summary pass singular/plural, hover, click, keyboard, narrow layout, long value, scrolling, accessibility, and Remove All behavior.
- [ ] Source comments remain isolated by workspace tab and absent from normal session snapshots, restore payloads, schema, Activity, and content-bearing traces.
- [ ] Remote previews, rendered Markdown selection, diff comments, GitHub comments, persistent annotations, hashes, rebasing, merging, history, Copy Output, and broader composer redesign remain absent.
- [ ] Focused and full SwiftPM, unit, component, and integration checks pass with nonzero focused selectors.
- [ ] `just generate`, `just build-debug-app`, repository-wide file-length lint, privacy scans, and `git diff --check` pass.
- [ ] The user accepts pointer-only comment initiation, focus, wrapping, layout, hover, keyboard behavior after entry opens, VoiceOver behavior for existing comments and composer controls, exact-send, failure, and multi-tab behavior.
- [ ] Only after that acceptance, the completion document exists and only the `composer.04` tracker row is marked complete.

## Completion evidence map

| Catalog criterion | Required completion evidence |
| --- | --- |
| Selected local file lines create a composer chip. | AppKit logical-line geometry tests, typed runtime mutation tests, and user-accepted single/range gutter flows in a real local source preview. |
| Chip stores path, range, selected text, and comment text. | Core validation and 64 KiB UTF-8 tests plus store projection tests for immutable provenance and trimmed multiline text. |
| Chips live in the active draft and clear on send/discard. | Per-tab store tests, full-draft command/runtime tests, exact terminal paste evidence, Remove All versus Clear Composer evidence, and user acceptance. |
| Restore follows storage rules. | Session snapshot sentinel test, storage/source scans, normal-restart inspection, and no schema or restore-planner diff. |
| Remote previews remain excluded. | `LocalFileLocation` validation tests, source-mode gating tests, stale/current pane identity checks, and scoped source scans showing no remote provenance or RPC work. |
| Required UI and accessibility behavior works. | Focused AppKit/AppShell tests, debug build, and explicit user acceptance of pointer-only comment initiation, wrapping, focus, compact/narrow layout, keyboard behavior after entry opens, and VoiceOver behavior for existing comments and composer controls. |

Completion does not include remote or diff comments, GitHub review comments, durable annotations, normal-restart or crash restore, source hashing, stale warnings, rebasing, automatic merging, file-move migration, image attachments, rendered preview, Copy Output, history, target selection, or new terminal paste behavior.
