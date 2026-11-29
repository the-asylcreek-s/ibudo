# IBD-239 forwarded composer: shared composer comments

Agreed with the user on 2026-11-29. The parent task is IBD-239; the subtasks are IBD-313 to IBD-316. The plan comes from source review at `be065604`.

## Decisions

- **Typed body text stays per app**, held in memory in each app's tab store and never persisted, like T3 Code drafts.
- **Composer comments live on the server that owns the workspace**, as an ordered per-tab list of items with stable IDs. Comments are only added or removed, never edited. Every attached app sees the same list.
- **All server-backed tabs use the server list**, including the owner app's own tabs (option (a)). The local Mac already restores its layout through a `ServerSessionService` pinned to its own server (`Ibudo/ManagedSSHServerBootstrap.swift:33`, `Ibudo/IbudoAppLaunch.swift:148`), and a forwarded graph restores the same owner layout (`Ibudo/RuntimeComposition/ForwardedWorkspaceGraph.swift:185`). So mini's app and book see the same comments for a mini tab. Existing producers keep their selection, validation and rendering. Only their writes move behind one owner-bound add/remove path. The server list is projected back into the existing tab store, so current observers keep working.
- **Neovim on the server appends to that list**, so no rule is needed for which app receives a comment.
- **Send:** capture the body, comment IDs and target pane; paste; then clear only the matching body and remove exactly the captured IDs on the server. If removal fails after a paste, report it and retry only the cleanup, never the paste.
- **Comments are not persisted** across a server restart. That is acceptable because drafts aren't persisted today.

## IBD-313: server store, RPCs and Swift client (M)

- Keep an ordered list per tab **in memory** on the server.
  - Validate tab membership against the SQLite session rows.
  - Serialise lookups and mutations with `sessionMu` (`TerminalServer/host_session.go:190`, `:233`).
  - Prune after a successful session replace or reset, inside the same lock, so a racing add can't recreate a deleted tab.
  - Publish `composer` change-domain invalidation when visible comments change (`host_services.go:21`, `:126`, `:396`).
- RPCs, with the standard host identity and epoch checks:

  | RPC | Request | Result |
  |---|---|---|
  | `composer.list` | `{workspaceTabID}` | `{comments}` in insertion order, with the response cursor |
  | `composer.add` | `{workspaceTabID, comment}` | `{changed}` |
  | `composer.remove` | `{workspaceTabID, commentIDs}` | `{changed}` |

- Idempotency:
  - An identical add is a no-op; reusing an ID with a different payload fails; removing absent IDs is a no-op.
  - Keep removed IDs with a payload digest for the tab's lifetime, so a late add retry can't bring back a sent comment.
  - Publish one change per effective mutation.
- Comment JSON fields: `id`, `location`, `lineRange {startLine, endLine}`, `selectedText`, `selectedTextWasTruncated`, `commentText`, and optional `diffSide` and `diffProvenance`.
- `location` is tagged:
  - `ownerFile {path, rootPath?}`. The pinned service identifies the owner. Local host-file producers map to this at the shared boundary.
  - `ssh`: the existing remote file location plus the captured source identity (pane, connection generation, capability session and the other target fields used by equality). This is source metadata only; it is revalidated against the owner's live SSH context before opening.
- `diffProvenance` keeps `sourceKey`, anchor, selected-text digest, lane, the captured Changes context and the context line count.
- Limits:
  - Selected text: 65,536 bytes (`ComposerSourceComment.selectedTextUTF8ByteLimit`). Keep the truncation flag and clip on a UTF-8 boundary.
  - Comment text: 8,192 bytes. Comment ID: 128 bytes and non-empty (the Neovim limits, `RemoteHelpers/ibudo-remote/internal/remotetool/comments.go:20`).
  - Line ranges: positive and ordered. Comment text: not blank.
  - Per tab: 64 live items and 1 MiB encoded. Bound the remove batch too.
  - `composer.add` gets a method-specific 1 MiB frame allowance, because the normal 64 KiB request envelope can't carry a maximum-size selection (`host_connection.go:11`, `host_services.go:456`).
- Swift client: `IbudoServices/Server/ServerComposerService.swift`, `ServerComposerService(client:identity:)` with `list`, `add`, `remove` and `waitForChanges(after:)` for the `.composer` domain. Seed it from the list cursor, refresh after a change, and relist on reconnect.
- Also land the **app-side mutation interface** that IBD-314, IBD-315 and IBD-316 call: one owner-bound `add(comment, tabID)` / `remove(ids, tabID)` entry point, plus the observer that projects the list into `WorkspaceTabStore`.
- Tests:
  - Go: real framed requests, two peers, domain wake-up, retry after removal, tab deletion and reset, rollback.
  - `IbudoServicesSwiftPMTests`: wire fixtures, truncation round-trip, identity and cursor handling.

## IBD-314: comment kind for owner files (M), depends on 313

- Add a composer-specific location `.ownerFile(path, rootPath?)`. Preview pane snapshots keep their existing format; convert at the capture and open boundaries. Both apps resolve an owner-file comment through the owning runtime: the forwarded route uses the graph's Files or Git services even if the same path exists on the viewer.
- Boundaries to change:
  - Validation and labels: `IbudoCore/Composer/ComposerSourceCommentContracts.swift:98`, `Ibudo/ComposerActionReporting.swift:54`.
  - Preview capture: `Ibudo/Runtime/FilesRuntimeCoordinator.swift:457`, `Ibudo/RuntimeComposition/ForwardedFilesRuntime.swift:176`. Forwarded preview currently passes an empty composer projection and unavailable comment actions.
  - Diff sources: `IbudoCore/Composer/ComposerDiffSelection.swift:75`, `ComposerDiffCommentProjection.swift:39`, `IbudoAppShell/Git/GitSidebarComments.swift:10`. Keep the existing range, digest, lane and anchor checks.
  - Mutations, bound to owner add/remove: `Ibudo/RuntimeComposition/ForwardedGitRuntime.swift:65` (currently `supportsComposerComments: false`), `Ibudo/Runtime/DiffRuntimeCoordinator.swift:506`, `ChangesPaneRuntimeModel+Comments.swift:77`, `ChangesPaneRuntimeModel+NativeSupportComments.swift:34`, `Ibudo/Git/GitFocusedRepoRuntimeStore+SidebarComments.swift:34`.
  - Availability and reveal, routed before the existing local and SSH branches: `Ibudo/WorkspaceTabComposerActions.swift:92`, `WorkspaceTabActionContextProjection.swift:331`, `Ibudo/Git/GitRepositoryExecutionRuntime.swift:623`.
- Tests:
  - Pure Core: location, diff projection, stale anchors.
  - Component: extend the forwarded Files/Git ownership fixtures with equal paths, check that capture and reveal hit the owner, and check that stale sources fail closed.

## IBD-315: composer runtime for owner and forwarded tabs (L), depends on 313 and 314

- Mount the shared comment observer for the direct-owner app and for each forwarded graph.
  - The store's comment array becomes a projection of server state.
  - Apply list replies to the captured graph, workspace and tab, with an epoch and request-generation check.
  - Keep body and presentation across same-tab layout updates.
  - Keep the viewer's in-memory body and drawer state across graph replacement for matching owner, workspace and tab IDs, including when the owner's epoch changes. The new graph lists its own comments. An epoch change discards pending removal feedback from the old process.
- Route the drawer, shortcuts and palette through the active graph, and add composer descriptors and capability checks to `makeForwardedRegistry`. Remove the non-local nil at `Ibudo/IbudoApp.swift:101`. Cover the main window and detached windows. References: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift:179`, `CommandRoutingLaunchBootstrap+Registry.swift:639`, `CommandRoutingLaunchBootstrap+PaletteSearch.swift:69`.
- Reuse `ComposerActionHandlers.storeBacked` with the graph's store and terminal registry.
  - Track composer focus in the displayed graph and keep the last terminal target available for sending.
  - Restore focus through `graph.claimFocus` only while the captured graph and tab are still displayed.
  - Paste goes through Ghostty's clipboard binding and the PTY `input` message; forwarded paste needs an input-ready session.
- Treat `deliveredWithPasteboardRestoreFailure` as delivered (`ComposerActionRuntimeHandlers.swift:118`, `:362`; `WorkspaceTabStore+Composer.swift:224`).
- Tests:
  - SwiftPM: submitted-body and ID semantics.
  - Component: equal IDs across owners, switching away during a read, focus restoration, paste failure, and a concurrent comment surviving a send.

## IBD-316: Neovim ingress (M), depends on 313

- Resolving the tab for an ordinary PTY:
  - Join `session_pane_tabs.id → workspace_tab_id → session_workspace_tabs.id` using the terminal ID bound at launch. The ordinary PTY ID equals the pane ID (`Ibudo/SessionSnapshotProjection.swift:107`, `TerminalServer/host_session.go:94`, `GhosttyTerminalRuntimeAdapter.swift:153`).
  - Read the current committed membership on each append. Reject missing or stale terminals and uncommitted tabs.
  - Managed SSH uses `ssh-…` PTY IDs and gets pane identity through its connection binding (`host_ssh_connections.go:252`).
- Pass a PTY-bound callback from `prepareHostTools` into `hosttools.Start` (`TerminalServer/host_tool_launch.go:40`). Install `SetCommentForwarder` before ingress starts (`RemoteHelpers/ibudo-remote/hosttools/session.go:82`). Reuse the existing registration, sequence and registered-file checks, then append with the original ID.
- Switch dual-mode Lua comment capture to the host helper when the server advertises support (`Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua:936`).
- Route any retained legacy app ingress and the managed SSH bridge to the same server list, acknowledging only after the add succeeds (`Ibudo/Runtime/IbudoRuntime+RemoteNvimComments.swift:6`, `ForwardedWorkspaceGraph+ManagedSSH.swift:66`).
- Tests:
  - Go: helper-only and dual mode, correct tab without an app socket, stale membership, retry with the same ID.
  - Component: the managed bridge's server acknowledgement.

## Waves

1. IBD-313: the contract and foundation, including the app-side mutation interface.
2. IBD-314 and IBD-316 in parallel.
3. IBD-315.

## Final acceptance (two Macs)

Use an owner app and a forwarded viewer on the same tab. Check:
- bodies typed in each app stay independent;
- one Neovim comment is visible in both apps;
- a comment from a forwarded preview or Changes pane is visible on the owner;
- a send reaches the intended PTY and removes only the submitted IDs.

Test ordinary and managed forwarded paste separately.

**Known limit:** two users can still send the same snapshot concurrently. There is no cross-app delivery claim.
