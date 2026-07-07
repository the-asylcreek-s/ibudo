# Ibudo Composer 02 Design

Date: 2026-07-06

Task: `composer.02: Basic Composer UI And Send Targets`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining ambiguity is technical and is resolved from existing docs:

- `composer.02` should implement a real bottom-drawer composer and action-backed
  send path, using the tab-owned draft and target model from `composer.01`.
- `composer.02` should satisfy the catalog's non-terminal target criterion with a
  clear unavailable state. A target picker is deferred.
- Composer send should use a dedicated composer action path over the existing
  terminal runtime paste delivery, not the snippet action model and not a new
  general paste-target service.
- The minimal command/action set is toggle, expand, compact, send, and clear.
  `composer.toggle` is workspace-tab scoped so one keybind can show or hide the
  drawer and Root Search can expose it. The rest are composer scoped. Copy
  output, preview, choose target, and history are deferred.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `composer.02` purpose,
  dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `composer.01`,
  terminal, SSH, command-routing, snippets, and terminal-context work.
- `docs/specs/2026-07-06-ibudo-composer-01-design.md` and completion evidence for
  tab-owned draft, presentation, target availability, and session snapshot
  boundaries.
- `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md`
  and `17-composer-and-bottom-drawer-architecture.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for
  terminal-like focus and composer targeting.
- Completed specs for `terminal.02`, `terminal.04`, `ssh.02`, `command-system.02`,
  `snippets.02`, and `storage-restore.03`.
- Current code in `IbudoCore/Composer`, `IbudoPaneRuntime/WorkspaceTabs`,
  `IbudoCommands`, `IbudoAppShell`, `IbudoTerminalRuntime`, `Ibudo`, and related
  SwiftPM/Xcode tests.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`
  for multiline input, target labels, disabled send states, focus restoration,
  and send failure behavior.

## Decision

Implement `composer.02` as a first real composer drawer over the existing
workspace-tab composer model.

The composer is a focusable, plain-text bottom drawer scoped to the selected
workspace tab. It displays the selected tab's draft, drawer visibility,
compact/expanded presentation, and current terminal-like target availability.
Editing mutates only the selected workspace tab's session-only draft. Hiding the
composer preserves the draft.

Sending snapshots the current body text and the current `ComposerTarget`, then
pastes the exact body text to the target terminal runtime. A successful send
clears the active draft and keeps the drawer open. A failed or unavailable send
preserves the draft and surfaces the reason inline. No send path adds Return,
builds a prompt, sends key events, or changes the system pasteboard after
delivery completes.

The target remains the last valid terminal or SSH terminal pane in the current
workspace tab. Focusing browser, file preview, Changes, snippets, settings, or
sidebars does not retarget composer send. If no valid target exists, Send is
disabled with a specific reason.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Action-backed bottom drawer using `composer.01` target projection and terminal runtime paste | Selected | Satisfies the exit criteria while reusing completed ownership, focus, command-routing, and terminal runtime work. |
| Add target picker and pinned target choice now | Rejected | The catalog allows an unavailable state, and target choice risks pulling in target pinning and broader paste targeting before `.03`. |
| Build a general paste-target service now | Rejected | `composer.03` owns broader paste targeting and snippet sends. `.02` only needs composer text to terminal-like targets. |
| Send raw terminal input directly | Rejected | Completed terminal paste behavior uses the runtime paste path with pasteboard preservation. Raw injection would bypass terminal paste semantics and existing tests. |

## Reference Lessons Applied

- Muxy, cmux, Zed, and t3code validate a plain multiline composer with clear
  target label, disabled send state, and modifier-aware newline behavior.
- cmux validates snapshotting target and body at submit time, preserving the draft
  on failure, and clearing only after accepted delivery.
- Warp validates explicit route/status display, but Ibudo does not adopt
  agent-first modes, queues, cloud handoff, or shell-mode switching.
- Ghostty validates treating paste/text delivery separately from key events.
- Macterm validates focus-history based target identity and explicit focus
  restoration.

## Scope

In scope:

- Replace the placeholder composer drawer with a real plain-text composer UI.
- Bind the drawer to the selected tab's `WorkspaceTabComposerProjection`.
- Extend `ComposerPresentationState` with tab-owned drawer visibility.
- Mutate `ComposerDraft.bodyText` and `ComposerPresentationState.drawerState`
  and visibility through `WorkspaceTabStore`.
- Add visible target label and unavailable state from `ComposerTargetAvailability`.
- Add action descriptors and handlers for toggling visibility, expanding,
  compacting, sending, and clearing the composer.
- Route UI buttons and command-palette rows through `ActionDispatcher`.
- Send exact draft body text to terminal and SSH terminal targets through the
  terminal runtime paste path.
- Preserve the draft on failed or unavailable sends.
- Clear the draft after successful send, while keeping the drawer open.
- Restore focus to the target terminal-like pane after successful send when the
  target still exists.
- Keep composer draft and presentation session-only and excluded from normal
  restart restore.
- Add focused tests at core, command, app-shell, runtime wiring, and terminal
  runtime layers.

Out of scope:

- Target picker, target pinning, broadcast send, or per-target draft ownership.
- General paste-target service.
- Snippet insertion, snippet sends through composer, or snippet placeholder
  expansion.
- File preview chips, diff chips, comment chips, image attachments, or image
  import/drop behavior.
- Browser input targeting and native text-input targeting.
- Composer preview, copy output, send history, recall history, selected-text-only
  sends, large-paste confirmation, clear-before-paste, or append-return send
  options.
- Bracketed-paste encoder work beyond the existing terminal runtime paste path.
- Persistent composer drafts, normal restart restore, crash recovery, storage
  schema changes, or session payload fields.
- Built-in agent modes, model selectors, approval flows, queues, or cloud handoff.

## Composer UI

The composer drawer is a dense work surface, not a landing panel.

Preferred structure:

```text
target/status row
  target label or unavailable reason
  compact/expand control
  close control

plain text input
  multiline body text
  placeholder only when empty

action row
  clear
  send
  inline failure/unavailable message
```

Target labels use user-facing pane metadata, not internal IDs:

| Target | Label shape |
| --- | --- |
| Local terminal | `Terminal <pane index> - <title>` |
| SSH terminal | `SSH <pane index> - <title>` |
| Missing target | `No terminal target` |
| Stale target | `Target unavailable` |
| Missing tab | `No workspace tab` |

Send is enabled only when the draft has non-whitespace author content and the
target is available. The sent payload preserves `bodyText` exactly.

Use a native macOS text control wrapped for SwiftUI where needed. The control is
plain text, soft-wrapped, undo-capable, and avoids smart substitutions that
change authored command text.

## Toggle And Focus Behavior

`composer.toggle` shows or hides the selected workspace tab's composer drawer.
It never sends text and never clears the draft.

When the drawer is hidden, `composer.toggle` sets drawer visibility to visible,
preserves the draft, and focuses the text input. When the drawer is visible,
`composer.toggle` sets drawer visibility to hidden, preserves the draft, and
returns focus to the target terminal-like pane when that target still exists and
is running.

Escape while the composer owns focus remains native/AppKit passthrough for now.
It does not dispatch `composer.toggle` and does not hide the composer. Explicit
hide paths remain the close button and `composer.toggle`.

`composer.expand` and `composer.compact` update the tab-owned presentation state.
Both preserve the draft. Switching workspace tabs shows the selected tab's draft,
visibility, presentation, and target.

The shell route context must report composer focus only while the composer text
control or composer-owned controls own focus. While composer is focused, typed
text must not leak to the terminal behind it. When the composer hides or after a
successful send, focus returns to the target terminal-like pane when it still
exists and is running.

## Keyboard Behavior

Composer text input owns composer editing keys while focused.

| Input | Behavior |
| --- | --- |
| Return | Send, when no IME marked text is active. |
| Shift-Return | Insert newline. |
| Option-Return | Insert newline. |
| Cmd-Return | Send through the existing composer shortcut route. |
| Escape | Native/AppKit passthrough; does not dispatch `composer.toggle` or hide the composer. |
| Text input, navigation, undo/redo, selection | Stay in the composer text control. |

IME and marked-text composition must not trigger send. Native text input safety
from `command-system.02` remains the policy boundary, and focused Escape remains
native/AppKit passthrough.

## Send Behavior

Send resolves against the selected workspace tab at dispatch time:

1. Read the selected tab's composer projection.
2. Reject empty or whitespace-only drafts.
3. Require `ComposerTargetAvailability.available`.
4. Snapshot `bodyText`, `workspaceTabID`, `paneContentID`, pane kind, and target
   label.
5. Paste the body text to the target pane through `TerminalRuntimeRegistry`.
6. On success, clear the draft for the same workspace tab if it still matches the
   submitted body.
7. Keep the drawer open.
8. Restore focus to the target terminal-like pane when it still exists.

On unavailable or failed delivery, keep the draft unchanged and display the
specific reason. Expected reasons include no terminal target, stale target,
terminal not running, paste unsupported, pasteboard snapshot failure, pasteboard
restore failure, and terminal paste binding failure.

No automatic Return is added. Authored trailing newlines remain authored content.

## Paste Delivery Boundary

`TerminalRuntimeRegistry.pasteText(_:to:)` is the delivery boundary for composer
sends.

Add a composer-specific result adapter for mapping terminal paste results to
composer action results. Do not create a general `PasteTarget` service in this
task. `pasteText` already snapshots and restores the pasteboard around the
Ghostty clipboard paste path. It must support running `.terminal` and
`.sshTerminal` pane IDs through the same terminal runtime path.

The delivery path must not log body text, terminal output, clipboard contents, or
environment values.

## Actions

Add a `ComposerActionHandlers` bundle in `IbudoCommands` and include it in
`ActionRegistry.builtIns(...)`.

| Action ID | Context | Behavior |
| --- | --- | --- |
| `composer.toggle` | `.workspaceTab` | If hidden, show selected tab composer and focus input. If visible, hide it and preserve the draft. |
| `composer.expand` | `.composer` | Set selected tab composer drawer to expanded. |
| `composer.compact` | `.composer` | Set selected tab composer drawer to compact. |
| `composer.send` | `.composer` | Send selected tab composer body to current target. |
| `composer.clear` | `.composer` | Clear selected tab composer body without changing target. |

Action semantics:

- `composer.toggle`: flips selected tab drawer visibility. It preserves body text,
  target state, and compact/expanded state.
- `composer.expand`: sets `ComposerDrawerState.expanded` for the selected tab's
  visible composer. It preserves body text, target state, and visibility.
- `composer.compact`: sets `ComposerDrawerState.compact` for the selected tab's
  visible composer. It preserves body text, target state, and visibility.
- `composer.send`: snapshots current body and target, pastes body text to the
  target, clears the matching submitted draft only after success, and keeps the
  drawer visible.
- `composer.clear`: sets the selected tab's composer body text to empty. It
  preserves target state, visibility, and compact/expanded state.

When the command palette opens while composer focus is active, composer-scoped
actions appear through the existing active-context filtering. `composer.toggle`
must appear from normal workspace-tab context when available.

There is no separate `composer.open`, `composer.hide`, or `composer.close` action
in `.02`.

Do not mark composer actions as durable session mutations. They mutate
session-only in-memory workspace-tab state and should refresh visible shell state
without scheduling normal session persistence.

Do not add `composer.copy_output`, `composer.preview`, `composer.choose_target`,
or history actions in `.02`.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Reuse existing composer draft, target, and capability values. Extend presentation with visibility. Add no storage-facing composer fields. |
| `IbudoPaneRuntime` | Continue owning tab-scoped draft, visibility, presentation mutations, and target availability. Add selected-tab projection helpers for visibility and target display. |
| `IbudoCommands` | Own composer action descriptors, handler bundle, availability checks, and pure action tests. |
| `IbudoTerminalRuntime` | Ensure `pasteText` works for running terminal-like panes including SSH. |
| `IbudoAppShell` | Own composer drawer view, focus state, text input behavior, target display, send/clear controls, and inline errors. No storage imports. |
| `Ibudo` | Wire selected composer projection, composer action handlers, runtime send closures, shell refresh, activity recording, and focus restoration. |
| `IbudoStorage` | No changes. Normal session payloads must continue excluding composer draft and presentation. |

## Error Handling

| Case | Behavior |
| --- | --- |
| Empty draft | Send disabled. |
| No selected workspace tab | Show unavailable state and disable Send. |
| No terminal-like target | Show `No terminal target` and disable Send. |
| Stale target | Show `Target unavailable`, disable Send, preserve draft. |
| Target runtime not running | Preserve draft and show runtime unavailable reason. |
| Paste failure | Preserve draft and show failure reason. |
| Pasteboard restoration failure | Preserve draft and return failed result. |
| Target closes during send | Preserve draft unless delivery already succeeded and the submitted draft was cleared. |

Routine draft edits should not create Activity Events. Send success/failure should
be visible through the existing action/activity path for `composer.send` with
bounded attributes such as target kind and diagnostic code. Do not record the
message body.

## Route Through Completed Work

- Use `composer.01`'s `ComposerDraft`, `ComposerPresentationState`,
  `ComposerTargetAvailability`, `WorkspaceTabComposerProjection`, and
  `ComposerTargetResolver`.
- Use `WorkspaceTabStore.updateComposerDraftBody`, `clearComposerDraftBody`, and
  `updateComposerPresentation`.
- Use completed pane focus and `lastFocusedTerminalLikePaneContentID` rules from
  the pane runtime.
- Use completed command routing, composer focus context, host shortcut policy,
  and native input safety instead of ad hoc key interception.
- Use completed local terminal lifecycle and SSH terminal pane lifecycle.
- Use `TerminalRuntimeRegistry.pasteText` and existing pasteboard
  preservation/restoration.
- Use existing action dispatch, command palette rows, runtime trace, and activity
  recording paths.
- Keep `storage-restore.03` session snapshot boundaries intact.

## Testing

Prefer SwiftPM for pure command and runtime behavior. Use focused Xcode/AppShell
tests for view focus and runtime wiring.

Required coverage:

- Composer action catalog includes toggle, expand, compact, send, and clear.
- Empty drafts make `composer.send` unavailable.
- Missing, stale, and non-terminal targets make send unavailable with clear
  reasons.
- Local terminal target sends exact body text without adding Return.
- SSH terminal target sends exact body text through the terminal runtime path.
- Successful send clears only the submitted draft for the same workspace tab.
- Failed or unavailable send preserves the draft.
- Hiding preserves the draft.
- Composer visibility is tab-owned and follows selected workspace tab switching.
- Expanding/compacting updates selected tab presentation only.
- Switching tabs shows the selected tab's draft, presentation, and target.
- Focusing non-terminal panes does not retarget composer send away from the last
  valid terminal-like pane.
- Composer focus prevents typed text from leaking to terminal passthrough.
- Return sends, Shift-Return and Option-Return insert newlines, Cmd-Return sends,
  and focused Escape remains native/AppKit passthrough without hiding the
  composer.
- Runtime wiring refreshes the shell after composer draft, presentation,
  visibility toggle, send, and clear actions without scheduling normal session
  persistence.
- Session snapshot projection still excludes composer body and presentation.
- Activity/trace assertions prove composer send does not log message body,
  clipboard contents, terminal output, or secrets.

Runtime acceptance evidence should include:

- The composer opens and focuses from `composer.toggle`.
- A local terminal pane receives exact composer text.
- An SSH terminal pane receives exact composer text, or an implementation note
  explains why the SSH runtime is unavailable in the test environment while
  focused automated tests prove the `.sshTerminal` paste path.
- Non-terminal focus shows a clear unavailable state or keeps the last terminal
  target according to the completed focus rules.
- Keyboard behavior does not steal terminal input when the composer is hidden.

Verification should use repo `just` recipes, shared DerivedData, serial Xcode
execution, and `-enableCodeCoverage NO`.

## Acceptance Evidence

`composer.02` is complete when evidence shows:

```text
Composer opens and focuses predictably.
Text can be sent to focused terminal-like target.
Non-terminal targets produce a clear unavailable state or target choice.
Keyboard behavior does not conflict with terminal input.
```

Additional evidence:

- Source scan proves no snippets insertion, target picker, browser/native input
  targeting, chips, attachments, preview, copy output, history, or composer draft
  persistence was added.
- Session snapshot tests prove normal restart restore still excludes composer
  draft and presentation.
- Completion docs update only `composer.02`.

## Deferred Tasks

- `composer.03`: general paste targeting, snippet insertion/sends, richer paste
  safety, and target routing beyond this basic terminal-like send.
- `composer.04`: file preview selection chips.
- `composer.05`: diff selection chips.
- Future `storage-restore.04`: crash-only unsent composer draft recovery.
- Future composer UX: target picker, copy output, preview, history, selected text
  send, send options, attachments, and close confirmation.
