# Ibudo Composer 01 Design

Date: 2026-07-06

Task: `composer.01: Composer Ownership Model`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining ambiguity is technical and is resolved from existing docs:
`composer.01` follows the newer pane/context and bottom-drawer rules. The
initial composer target is the last valid terminal-like pane in the current
workspace tab, not any focused input-capable surface. Browser input, native text
input, and broader paste targeting stay deferred.

`storage-restore.04` is listed as unblocked by `composer.01` in the catalog but
does not currently have a task-completion row. Treat it as the future composer
crash-recovery task, not as scope for `.01`.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `composer.01` purpose,
  dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed foundations
  and incomplete composer tasks.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for
  workspace-tab ownership, focus state, terminal-like context, and composer
  target selection.
- `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md`
  and `17-composer-and-bottom-drawer-architecture.md` for composer draft,
  output, send, and bottom-drawer targeting rules.
- `docs/architecture-decisions/01-app-state-and-pane-model.md`,
  `03-persistence-and-restore-model.md`,
  `15-workspace-tab-and-pane-operations-architecture.md`, and
  `18-pane-identity-titles-indexes-and-terminal-metadata.md`.
- `docs/ibudo-decisions.md`, `docs/ibudo-product-brief.md`,
  `docs/ibudo-architecture.md`, and `docs/ibudo-surfaces.md`.
- Completed specs for `panes-layout.01`, `panes-layout.03`, `terminal.02`,
  `terminal.04`, `storage-restore.03`, `snippets.01`, and `snippets.02`.
- Current code in `IbudoPaneRuntime`, `IbudoCommands`, `IbudoAppShell`,
  `IbudoTerminalRuntime`, `Ibudo`, and session snapshot tests.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`
  for structured prompt state, tab/pane-owned focus, command palette routing,
  and terminal paste safety.

## Decision

Implement `composer.01` as an explicit workspace-tab-owned composer state model
inside the existing pane runtime, backed by a pure target resolver.

The existing `ComposerTabState` already proves that tabs can carry independent
composer state, but it is still too thin: it stores only a draft string and an
expanded flag, has no target model, and is not projected into a real composer
contract. This task turns that placeholder into the authoritative model
that later UI, send, paste, snippets, file chips, diff chips, and crash recovery
can build on.

The model remains session-only. Normal app restart restore must continue to
exclude composer drafts. `composer.01` can expose enough state for future crash
recovery, but it must not persist or restore composer drafts across normal
startup.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Evolve `WorkspaceTabStore` composer state and add a pure resolver | Selected | It matches the existing ownership hierarchy, satisfies the exit criteria, and reuses completed focus and pane identity work. |
| Add a new `IbudoComposerRuntime` target now | Rejected | A separate runtime is premature before UI/send behavior exists; it would mostly wrap `WorkspaceTabStore` without owning real runtime effects. |
| Resolve the composer target from AppShell or AppKit first responder state | Rejected | It would leak UI focus into product state and conflict with the documented terminal-like target rule. |
| Build the reference-app-style rich composer and send pipeline now | Rejected | Muxy, cmux, Warp, and Zed show useful mature behavior, but attachments, paste safety, send rollback, broadcast targeting, and mode locking cross into later composer tasks. |

## Reference Lessons Applied

- Zed and t3code validate keeping prompt text and rich context as structured
  draft state, but `composer.01` keeps the implementation body-text-only.
  Image attachments, comment chips, and send options belong to later composer
  tasks.
- Muxy and cmux validate explicit target identity and stale-target failure, but
  Ibudo keeps one draft per workspace tab, not per target or broadcast group.
- Ghostty validates bracketed paste and unsafe-byte handling, but this task only
  records target capabilities. Paste encoding belongs to send/paste tasks.
- Warp validates mode-aware input surfaces, but shell/agent mode locking is not
  part of Ibudo's current composer ownership model.
- Macterm validates central action catalogs and focus restoration, but
  registering visible composer actions can wait until the UI/send task unless a
  minimal drawer action is needed for tests.

## Scope

In scope:

- Replace the placeholder draft string with an explicit composer draft value.
- Keep one composer state per workspace tab.
- Add pure composer draft mutations on `WorkspaceTabStore`.
- Add a pure target resolver for the selected/current workspace tab.
- Resolve targets only to terminal-like panes in the same workspace tab.
- Keep draft and target state isolated across workspace tabs and workspaces.
- Project enough composer state for future UI without adding the full UI.
- Preserve the current session snapshot exclusion for composer drafts.
- Add focused model and projection tests.

Out of scope:

- Sending text to terminal or SSH targets.
- General paste-target service.
- Browser or native text input targeting.
- Snippet insertion into the composer.
- Comment chips, image attachment state, or send option state.
- File preview or diff selection chips.
- Image attachment UI or file import/drop behavior.
- Composer history persistence.
- Crash-recovery persistence for unsent drafts.
- Close-confirmation UI for unsent composer drafts.
- Command palette child flows for choosing targets or recalling history.
- Any PR-review or persistent annotation model.

## State Model

`WorkspaceTabRecord` remains the owner of composer state.

Preferred shape:

```text
ComposerTabState
  draft
  presentation

ComposerDraft
  bodyText

ComposerPresentationState
  drawerState
```

`bodyText` is the only draft field this task defines or mutates. Do not add
stored image attachments, comment chips, or send options in `.01`; those are
deferred to later composer tasks.

No automatic final newline is implied. Whitespace is preserved in `bodyText`;
trimming is only used by helpers that answer whether the draft is empty.

`drawerState` models compact/expanded enough to replace the current
`isExpanded` boolean. Keep compatibility initializers only where they avoid
mechanical test churn.

## Draft Rules

Draft state is owned by the workspace tab:

- Creating a tab creates an empty composer draft.
- Selecting another tab exposes that tab's draft.
- Editing one tab's draft never changes another tab's draft.
- Switching workspaces exposes the selected tab in that workspace and its own
  draft.
- Hiding or showing the composer drawer preserves the draft.
- Clearing or discarding the draft empties body text.
- A successful send will clear the draft later, but no send path is added here.

The model exposes:

```text
hasAuthorContent
renderableBodyText
```

`hasAuthorContent` returns true when body text has non-whitespace content.
`renderableBodyText` returns the current body text exactly.

## Target Model

Add a pure target value that can be projected from a workspace tab:

```text
ComposerTarget
  workspaceTabID
  paneContentID
  paneIndex
  paneKind
  displayName
  localCWD
  capabilities
```

Remote cwd is not part of the required `.01` target contract. `ssh.03` remote
cwd tracking is deferred; `.01` must not add remote cwd tracking, storage, or
tests. If an existing SSH context snapshot already exposes remote cwd without
new tracking work, projection may surface it as best-effort optional context,
but target resolution must not depend on it.

Initial valid kinds:

- `.terminal`
- `.sshTerminal`

Initial capabilities:

| Capability | Terminal | SSH terminal |
| --- | --- | --- |
| `acceptsText` | yes | yes |
| `acceptsPaste` | yes | yes |
| `needsTerminalPasteEncoding` | yes | yes |
| `canAppendReturn` | yes | yes |
| `canClearPendingInput` | no | no |

`composer.01` only computes these capabilities. It does not deliver paste,
encode terminal input, inspect bracketed paste mode, or call terminal runtimes.

## Target Resolution

Target resolution uses current workspace-tab product state, not AppKit first
responder state.

Resolver order:

1. Read the active/current workspace tab.
2. Use `WorkspaceTabFocusState.lastFocusedTerminalLikePaneContentID`.
3. Validate that the ID still exists in the same tab.
4. Validate that the pane kind is `.terminal` or `.sshTerminal`.
5. Return `ComposerTarget.available`.
6. Otherwise return an explicit unavailable state.

Unavailable reasons:

| Reason | When |
| --- | --- |
| `no_workspace_tab` | No tab is selected or addressable. |
| `no_terminal_like_target` | The tab has no last valid terminal/SSH pane. |
| `stale_terminal_like_target` | Focus state points at a missing or non-terminal-like pane. |

Focusing panes follows existing pane-focus rules:

- Focusing a terminal updates focused pane and last terminal-like pane.
- Focusing an SSH terminal updates focused pane and last terminal-like pane.
- Focusing any non-terminal pane supported by the current model does not
  retarget to that surface.
- Switching tabs changes the composer target to the selected tab's last valid
  terminal-like pane.
- Closing a target pane uses existing focus pruning and fallback behavior. If no
  valid terminal-like pane remains, future send remains unavailable.

`composer.01` does not implement target pinning. A future target picker can pass
an explicit terminal-like target through a user action, but persistent pinned
targets are excluded from this task.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Shared composer value types that must be consumed outside `IbudoPaneRuntime`. No storage or UI imports. |
| `IbudoPaneRuntime` | Authoritative `ComposerTabState`, draft mutations, target resolution, and per-tab isolation tests. |
| `IbudoCommands` | No required composer action descriptors in this task. Keep the existing `Composer` shortcut context available for later UI actions. |
| `IbudoAppShell` | No required change. If the placeholder projection is touched, keep it read-only and do not add full input/send UI. |
| `Ibudo` | No required change. If shell projection is touched, wire read-only state only. No send, paste, or persistence side effects. |
| `IbudoStorage` | No schema or session-store changes. Existing snapshot exclusion must continue to hold. |

Do not add composer action descriptors in `.01`. In particular, do not add
`composer.send`, `composer.copy_output`, `composer.choose_target`, or history
actions.

## Route Through Completed Work

Use completed foundations instead of rebuilding them:

- `panes-layout.01` already creates tab-owned composer state.
- `panes-layout.03` already owns focused pane, last terminal-like pane, and
  focus-history pruning.
- `workspace.01` and `workspace.03` already isolate selected workspace tab stores.
- `terminal.02` already provides local terminal pane records and context.
- `ssh.02` provides first-class SSH terminal pane records where available.
- `terminal-context.02` through `.05` can enrich target display/context through
  existing terminal context snapshots, but composer resolution must not require
  tmux or nvim context to be present.
- `snippets.02` already added local terminal paste delivery. This task must not
  reuse it as composer send behavior.
- `storage-restore.03` already excludes composer drafts from normal restart
  restore. Keep that boundary intact.

## Error Handling

All composer model operations are pure or return explicit results:

| Case | Result |
| --- | --- |
| Missing workspace tab | No mutation; return not found or unavailable. |
| Missing target pane | Resolver returns stale target unavailable. |
| Non-terminal focused pane | Resolver falls back to last terminal-like pane if valid. |
| Empty draft | `hasAuthorContent == false`; later send is disabled. |
| Future attachment/chip/send option state | Do not create it in this task. |

No Activity Event is required for routine draft edits or target resolution.
If diagnostics are added, use trace-only hooks. Do not log composer body text.

## Testing

Prefer SwiftPM tests for pure model work.

Required coverage:

- A new workspace tab starts with an empty composer draft.
- Updating one tab's draft does not change another tab's draft.
- Updating one workspace's selected tab draft does not change another workspace's
  selected tab draft.
- Drawer compact/expanded state remains tab-owned.
- Target resolves to focused local terminal.
- Target resolves to focused SSH terminal when an SSH pane exists.
- Resolver whitelists `.terminal` and `.sshTerminal` only: an existing
  non-terminal pane kind, or a generic non-terminal resolver fixture, does not
  replace or resolve as the composer target.
- Closing or pruning the target pane falls back according to existing focus
  rules or returns unavailable.
- Resolver never returns a pane from another workspace tab.
- Session snapshot projection still excludes composer draft body and presentation
  state.

Focused Xcode/AppShell tests are only needed if implementation changes shell
projection or visible composer placeholder behavior.

## Acceptance Evidence

Completion evidence shows:

```text
Each workspace tab owns one composer draft.
Composer target resolves from focused pane rules.
Draft state does not leak across workspace tabs.
```

Additional evidence:

- Source scan or test evidence proving composer drafts are not persisted in the
  normal session snapshot.
- Source scan proving no send/paste, snippet insertion, browser input targeting,
  file chips, diff chips, comment chips, image attachments, send options, or
  composer history store was added.
- Task-completion tracker row updated only after implementation completion.

## Deferred Tasks

- `composer.02`: visible composer input, focus behavior, basic target display,
  and send to terminal-like targets.
- `composer.03`: broader paste targeting and snippet sends/insertion.
- `composer.04`: file preview selection chips.
- `composer.05`: diff selection chips.
- Future `storage-restore.04`: crash-only unsent composer draft recovery.
