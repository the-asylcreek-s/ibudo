# Ibudo composer.06 design

Date: 2026-09-29

Task: `composer.06: Remote File And Changes Comments`

Status: Implemented and verified on 2026-09-30. Evidence: `docs/specs/2026-09-30-ibudo-composer-06-completion.md`.

## Scope and decision

Extend the existing file-preview and Changes comment workflows to remote sources.
Keep one ordered, session-only comment collection in each workspace-tab composer
draft and serialize remote comments through the existing formatter.

The user explicitly extends the original remote-file-only task to remote Git
Changes comments. Remote Git now has an existing service owner, so its former
dependency deferral no longer applies. The user removed clipboard work from scope
after investigation confirmed the button and action already exist.

No material clarification remains. This design follows the repository's current
comment interactions and output contract. Per the user's direction, investigation
is limited to this repository; external comparison and explorer work were stopped.

Included:

- Remote text-preview comments, including Markdown source mode and displayed
  lines in a truncated preview.
- Remote Changes comments wherever the existing renderer supports local comments:
  working-tree, staged, commit, and stash diffs, including existing lane identity.
- Typed remote provenance, source availability, comment projection, summary
  navigation, and stale mutation rejection.
- Regression coverage and live verification of local and remote workflows.

Excluded:

- GitHub/PR comments, review threads, remote file writes, or Git mutations caused
  by adding a comment.
- New remote transport, repository discovery, polling, or helper installation.
- Changes to local comment interaction, rendered Markdown commenting, binary or
  native document commenting, or source editing.
- Rebase or relocation of saved ranges, automatic transfer to another SSH source,
  persistence, crash recovery, history, attachments, and composer redesign.
- Clipboard UI/actions, new clipboard formats, terminal paste encoding, or
  target-specific output.

## Repository evidence and completed routing

| Existing owner | Required reuse |
| --- | --- |
| `composer.01` through `.03`, complete | One draft per tab, target resolution, paste delivery, body insertion, successful-send lifecycle. |
| `composer.04`, complete | Source gutter selection, native popover, markers, aggregate summary, draft mutations and formatting. |
| `composer.05`, complete | Inline Changes editing, native validation and acknowledgments, source/range matching, captured-source navigation. |
| `ssh.12`, `terminal-context.06`, `ssh.04`, `file-preview.06`, complete | Authenticated capability ownership, tool provenance, captured remote Files reads and preview routing. |
| Remote Git, completed 2026-09-29 | Endpoint-aware repository identity, captured execution bundles, existing Changes acquisition and source invalidation. |
| ADRs 10 and 17 | Single structured output; Copy matches Send; copying does not add history. |
| Storage/restore contract | Drafts and comments remain session-only. |

Direct catalog dependencies become `composer.04`, `composer.05`,
`terminal-context.06`, and `file-preview.06`, plus the completed remote Git work
documented outside the numbered catalog. `terminal-context.07` is not required.

Current source establishes the following facts:

- `IbudoCore/Composer/ComposerSourceCommentContracts.swift` stores
  `LocalFileLocation`, immutable range and selected-text capture, optional diff
  provenance, and editable comment text.
- `IbudoCore/Composer/ComposerDiffSelection.swift` and
  `ComposerDiffCommentProjection.swift` still construct local locations from a
  repository root. Remote comments must not use that conversion.
- `IbudoAppShell/FilePreview/FilePreviewPaneView.swift` and
  `FilePreviewSourceCommentsView.swift`, plus
  `Ibudo/Runtime/FilesRuntimeCoordinator.swift`, gate source comments by local
  location and validate mutations against the owning tab and preview.
- `Ibudo/Runtime/ChangesPaneRuntimeModel+Comments.swift` owns native diff
  validation, ordered draft mutations, acknowledgments, and annotation projection.
- `IbudoCore/FilePreview/FilePreviewLocation.swift` already separates local and
  remote locations. Remote identity includes source pane, launch identity, root,
  and path. Live authority additionally requires the captured context generation.
- `IbudoAppShell/AppChrome/ComposerDrawerView.swift` already displays the copy
  button. `IbudoCommands/Composer/ComposerActionHandlers.swift` copies
  `draft.renderableText` without requiring a terminal target or mutating the draft.
  `Ibudo/ComposerActionRuntimeHandlers.swift` writes it to the general pasteboard
  as plain text. This is source evidence, not a new live clipboard verification.

Supporting documents:

- [Composer.04 design](2026-08-26-ibudo-composer-04-design.md).
- [Composer.05 completion](2026-09-05-ibudo-composer-05-completion.md) and
  [plan](../plans/2026-09-05-ibudo-composer-05.md).
- [Remote preview completion](2026-09-13-ibudo-file-preview-06-completion.md),
  including the later format-parity and responder-focus corrections.
- [Remote Git completion](2026-09-29-ibudo-remote-git-completion.md) and
  [plan](../plans/2026-09-29-remote-git.md).
- [ADR 32](../architecture-decisions/32-ssh-pane-launch-identity-and-remote-capability-channels.md)
  and [ADR 33](../architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md).
- [Composer architecture](../architecture-decisions/10-composer-and-paste-targeting-architecture.md)
  and [drawer architecture](../architecture-decisions/17-composer-and-bottom-drawer-architecture.md).

## Comment ownership and provenance

`ComposerDraft.sourceComments` remains the only saved-comment collection.
`WorkspaceTabStore` remains its mutation owner. Preserve insertion order, stable
IDs, independent overlapping comments, and the existing 64 KiB UTF-8 selected-text
capture limit. Selected excerpts remain internal and are not serialized.

Generalize comment location to a typed local-or-remote value using the existing
location contracts. Do not encode remoteness in an otherwise local path string.
Keep diff provenance specific to diff comments rather than creating separate
remote draft or annotation stores.

A remote comment captures the source that supplied the displayed content:

- Source SSH pane and immutable launch identity.
- Capability session and connection generation.
- Captured root, cwd source, and tool identity/registration generation when present.
- Remote absolute file path and logical line range.
- For Changes, endpoint-aware repository identity, captured Changes source,
  old/new side, lane, selected-text digest, and canonical diff navigation path.

Use the existing Files and Git capture owners to supply and validate this
provenance. A captured value identifies its source; it does not itself authorize
future reads. No credentials, control sockets, helper handles, or transport objects
belong in the draft. Presentation labels are not identity keys.

Keep draft content out of generic action payloads and diagnostics. Existing bounded
operation results and comment counts may be recorded; paths, source excerpts,
comment text, formatted output, and remote identity metadata may not.

Remote paths must never pass through `LocalFileLocation`, local canonicalization,
local file reads, local openers, or cached download paths. Join a validated Git
repository-relative path to its remote root lexically. Old-side rename/deletion
comments retain the historical path; navigation retains the diff's canonical path.

Two hosts or source panes with the same path and line numbers must not share
markers, annotations, mutations, or navigation targets. A local path with the same
spelling must also remain distinct. Closing only a preview or Changes pane does
not discard its comments or change their source owner.

## Remote file-preview behavior

Reuse the current source-preview interaction:

1. Click or drag the gutter add region to select one logical line or an inclusive
   range in displayed text.
2. Open the existing native comment popover. Add/Save, Cancel, Escape, click-away,
   IME handling, and first-responder behavior retain the local rules.
3. Save into the owning tab's draft and immediately update matching markers and
   the composer comment count.
4. Edit or delete through the current marker popover or delete from the summary.

Comment creation requires a currently authorized, loaded source-mode text
preview. Loading, unavailable, error, binary, image, and native document states
cannot create comments. A truncated preview exposes only loaded lines and does
not fetch additional data to build a comment.

Capture source authority when opening the editor and revalidate it at mutation
time. Replacing the file, tab, pane, or remote generation rejects an old callback.
Remote source invalidation dismisses transient source-entry UI without committing
its text. Moving keyboard focus into the popover or composer must not invalidate
the selected remote source.

Markers match tab, typed location, and captured source generation. Preserve local
source-comment behavior for later content refresh: ranges remain literal and
markers draw only on lines that still exist. No new hashing or rebasing is needed.

## Remote Changes behavior

Reuse the existing renderer's gutter selection and inline editors. Saved text
remains read-only until focused; editing exposes the existing Delete, Cancel, and
Save controls. Preserve independent editors, same-anchor groups, keyboard and IME
rules, mutation acknowledgments, and inline rejection feedback.

The renderer continues to send opaque file/range and mutation identities. Native
code resolves remote provenance from the captured Changes owner. Do not send SSH
identity, absolute remote paths, credentials, or read authority into the web view.

Before create, update, or inline delete, validate current renderer identity,
owning tab/pane, loaded document, captured repository endpoint/source, and remote
authority. Preserve the existing range rules: one file and side, contiguous loaded
lines, valid offsets, and no missing side, binary, unloaded, or fallback selection.

Projection requires the same remote owner, repository, source, lane, side, path,
range, and selected-text digest. Unchanged comments may reappear after ordinary
refresh or lazy reload with new renderer line IDs. Do not attach a saved comment
to changed content merely because its line numbers still exist.

Keep safe annotations during ordinary refresh, with mutations disabled until the
current document is ready. A remote authority change is a different condition:
retained text must not be presented as a live editable annotation on the new source.

## Availability, summary, and navigation

Availability is derived from the captured source owner, not stored as durable
draft content. Connection generation, launch identity, capability/helper session,
root/cwd-source or selected tool-generation changes invalidate the old remote
comment source. Source SSH pane closure also makes it unavailable. Unchanged
heartbeats, native responder changes, and ordinary Git refresh do not.

Use each completed service's semantic authority checks. Replacing a per-request
Git transport under still-valid authority must not be mistaken for adopting a new
source. Do not add polling, heartbeat timers, or a second connection state machine.

The aggregate composer pill includes local and remote comments in creation order.
Remote rows show the existing source display label alongside the path/range so
users can distinguish hosts. An unavailable row visibly says its source is
unavailable; it retains its text and can always be deleted from the owning draft.

Summary navigation must use the exact captured remote Files or Changes route in
the owning tab, reusing or reopening an appropriate pane. Changes navigation keeps
repository, source mode, lane, and canonical file path, revealing a range only
after current validation. It must not route through local `file.open`, the current
repo picker, or another same-host SSH pane. Unavailable navigation is disabled.

Reconnecting or recovering a preview does not silently rebind old comments to its
new generation. A user can create a fresh comment against the recovered source.
The old saved comment remains a captured draft item until removed, sent, or cleared.

Unavailable source access does not make captured text unusable. Copy and Send
retain all saved comments, including unavailable ones, without fetching or
revalidating remote content. Send still requires its existing valid terminal-like
delivery target. This preserves draft content while keeping source access honest.

## Existing output and draft lifecycle

`ComposerDraft.renderableText` remains the single deterministic formatter for Copy
and Send. Keep existing local output byte-for-byte compatible. Remote entries use
their captured absolute remote path with the same range/side syntax:

```text
Please review these lines.

Comments:
- /home/coder/project/src/app.ts:L7-L9
  Explain this branch.
- /home/coder/project/src/app.ts:old:L12-L14
  Keep the earlier validation.
```

Preserve body text, comment order, existing indentation and path escaping, and the
absence of an appended final newline. Omit empty sections. Selected source text,
availability labels, host labels, connection identities, and helper metadata are
not added to output. The output format describes captured paths; it does not
encode routing authority. Host distinctions remain in the UI and typed draft.

The existing Copy action consumes this formatter automatically. No clipboard
button, action, failure handling, or Copy Selection changes belong to this task.

Successful Send retains the existing matching-submitted-draft clear rule. Failed
delivery or a later draft edit preserves the draft. Clear removes body and all
comments. Remove All Comments preserves body text. Hide/show and tab switching
preserve in-memory drafts; normal restart does not restore them.

## Verification and ownership

The implementation owner must verify the following, retaining evidence in the
completion document. This specification does not claim tests or UI checks ran.

| Layer | Required evidence |
| --- | --- |
| SwiftPM core and draft | Typed local/remote identity isolation, historical diff paths, range/digest matching, bounded captures, mutation preservation, exact mixed output and no provenance leakage. |
| SwiftPM commands | Send uses the shared formatted text for mixed and remote-only comments; unavailable delivery preserves the draft and successful delivery clears only its matching submitted snapshot. |
| Runtime/component | Remote preview entry and stale callback rejection; Changes create/edit/delete acknowledgments; refresh and generation invalidation; summary navigation/reopen; main and detached tab ownership. |
| Renderer, if changed | Existing inline editing and acknowledgment regressions, plus any changed projection or availability behavior; current bundled assets match source. |
| Live IbudoDebug | Remote source and Changes comments, editing/cancel/delete, summary synchronization and navigation, source availability, and formatted Send behavior. |

Live acceptance must include a remote file range and old/new diff ranges, a mixed
local/remote draft and source invalidation while comments remain saved. Verify the
draft survives failed Send, then clears only after successful matching Send or
explicit Clear. Exercise repository/tab switching and confirm another same-path
source cannot receive the comments.

The implementation owner owns UI verification, including focus, scrolling,
keyboard access and accessibility labels. Use a harmless
terminal input receiver when checking Send. Report any scenario not exercised
live; automated coverage alone is not evidence of interaction quality. The user's
reported interaction quality remains an acceptance signal.

Keep pure tests in SwiftPM; use component/Xcode coverage only for runtime or
AppKit ownership and hosted tests only when necessary. Follow the repository's
shared DerivedData, serial Xcode execution, and disabled-coverage rules. Any Swift
change requires successful repository-wide `file_length` lint with no errors.
Check renderer assets and project generation only when affected by implementation.

Existing broader-suite failures recorded in composer.05 and remote Git completion
are not task scope. Recheck their status if encountered and distinguish them from
new failures. Do not expand unrelated tests to satisfy this task.

## Risks and review outcome

The main risk is accidentally treating a remote absolute path as local or binding
saved comments to a new source generation. Typed locations and existing capture
validation address those concrete risks. Focus changes into comment UI must retain
the responder/source distinction already fixed by file-preview.06.

Self-review checked the expanded catalog boundary, completed dependency routing,
clipboard exclusion, immutable provenance, unavailable-source behavior,
output parity, navigation, and verification ownership. No unresolved task-level
decision remains. The user subsequently authorized implementation, including live
testing through the `mini` SSH profile and capture of relevant traces/Activity.
No commit is authorized.
