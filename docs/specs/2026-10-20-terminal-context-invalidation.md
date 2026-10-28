# Terminal context invalidation

## Contract

Snapshot publication and resource invalidation have different purposes. Snapshot
generation describes meaningful provider updates, including presentation and action
metadata. A shared resource generation describes changes to the selected resource
context. Both belong to the provider store, not individual UI components.

Resource identity includes effective CWD, active tmux routing identity, selected
tool lifecycle, and availability. Remote connection and helper-session identities
remain part of execution authorization. Names, navigation lists, current files,
buffers, and tool action capabilities still update snapshots without independently
invalidating repository or directory data. Their consumers revalidate their own
action requirements against current snapshots.

Resource revisions remain monotonic across removal and return to an earlier
context. Freshness recovery invalidates outstanding work; ordinary heartbeat
renewal does not. Combined changes retain all applicable consequences.

### Same-directory Git presentation

Git request and action ownership still changes when focus moves between panes or
tmux targets. Completed sidebar diffs, syntax colors, and expanded context lines
are retained when workspace, tab, repository endpoint/root, CWD, and diff mode
remain unchanged. Revalidation replaces those previews without first blanking
them. Old requests and conflict actions cannot publish into the new owner.
Different endpoints are distinct even when their directory paths match.

This separates visible diff retention from execution authorization. It does not
suppress repository refreshes or change Files-panel targeting.

When the directory and execution connection are unchanged, Git also reuses the
resolved repository and service bundle. Source ownership advances synchronously,
without disabling the panel or awaiting discovery/cache reads. Repository status
summaries and an explicit repository selection are retained. A different remote
connection, unavailable source, directory change, pending resolution, or explicit
repository selection still takes the normal discovery/validation path.

## Producer inventory

| Producer | Ownership and changes |
| --- | --- |
| `TerminalContextProviderStore` | Local tmux, selected Nvim, remote snapshot publication and per-pane revisions. Preserve accepted-update semantics used by local control. |
| `NvimTerminalContextProviderRegistry` | Per-surface registration, instance-checked update/removal, heartbeat revival, active-surface selection. Inactive registrations must not invalidate the selected resource. |
| `TerminalContextResolver` | Effective CWD precedence, local/remote locality, time-based provider validity, selected tool and fallback context. Shell/requested/SSH context also comes from pane records. |
| `TmuxContextProvider`, `TmuxIdentityRegistry` | Local socket/server/client and active session/window/pane, CWD, navigation lists, labels, availability and registration lifecycle. |
| `LocalControlTerminalContextLifecycle` | Nvim instance/RPC/surface, CWD, current file, buffers, modes, heartbeat and unregister. |
| `WorkspaceTabStore+PaneContext`, metadata coordinator | Shell/requested CWD, terminal titles, SSH CWD, process and capability state outside the provider store. |
| `RemoteToolBridge`, `TerminalRuntimeRegistry+RemoteTools` | Ordered snapshots within connection/session, registration validation, freshness, publication and removal. The registry also owns revisions used by outstanding remote file reads. |
| Remote helper `remotetool/service.go`, `tmux.go` | Registration/tool generations, expiry, active tool selection, tmux polling and heartbeat publications. Wire revision is not resource identity. |

## Consumer inventory

| Consumer | Presentation/action inputs | Resource invalidation and disposition |
| --- | --- | --- |
| Git model, sidebar, diffs, branches, stash, captured changes, remote sync and GitHub | Source title/index, fresh action context; repository and capability checks before dispatch | Change Git targeting and live source checks to shared resource revision. Keep repository/pane/context generations, request IDs, execution receipts and mutation checks downstream. This prevents incidental cache eviction while preserving stale-result rejection. |
| Local Files tree | Source title/index and Nvim availability | Change provider-generation targeting to resource revision. Existing metadata-only update path preserves listings and selection. |
| Local file search and directory watches | Files root, editor options | Already use Files root generation, query IDs and subscription scope. They benefit from corrected tree targeting without separate changes. |
| Remote Files tree | Root, source tool, SSH launch, connection/session | Target/launch equality was already title-safe. Add the shared resource revision for live roots so active tmux pane/window changes and intervening transitions invalidate even at the same path. Captured-preview roots remain independent of the current tool revision. |
| Direct/selected remote file reads and Git discovery | Current target, root, selection/focus and connection | Change broad registration comparisons in both the registry and SSH capability store to shared selected-resource identity. The store ignores fallback shell CWD updates while a fresh tool owns the resource. Keep before/after RPC checks and monotonic revisions to reject intervening incompatible transitions. |
| Local previews | Persisted location and request identity | Already independent of provider generation. Keep load-generation checks. |
| Persistent remote previews | Captured root/file and SSH source | Already pin process/launch/connection/session rather than current terminal metadata. Preserve independent captured-resource behavior. |
| Preview/composer comments | File, loaded preview request, source target; incoming Nvim registration/path membership | Already revalidate relevant ownership and path. Preserve guards. |
| Terminal/tab/workspace/composer labels | Pane title/index and metadata projections | Already derive presentation from fresh metadata. Continue publishing changes. No data-cache invalidation needed. |
| Local tmux navigation | Names, membership, active flags, server/client | Already refreshes rows and re-resolves provider/server before selection. Preserve freshness and destination checks. |
| Remote tmux/Nvim palette | Target names, current file, buffers, membership, capabilities | Whole-registration row refresh is intentional. Action requests retain registration generation, capability ID and destination, excluding display names. Preserve both paths. |
| Local Nvim/editor integrations | Instance/RPC, active surface, CWD/files/buffers, modes | Already re-resolve instance, freshness, modes and trusted path before actions. Preserve action checks independently of resource revision. |
| Command palette, menu, shortcut and action routing | Keyboard owner, delivery target, locality, current capabilities | Already resolves fresh context and explicitly refreshes CWD-sensitive tmux actions. Keep broad presentation/action projection publication; downstream resource equality decides reloads. |
| SSH connection/capability views and execution | Process state, connection generation, helper session and trust | Already have independent lifecycle guards and projection bindings. Preserve disconnect/reconnect isolation. |
| Ports | Pane/workspace, CWD and process/capability state | Already builds its own request context rather than using provider generation. No change needed. |
| Local control, diagnostics, activity | Current context and owner | Snapshot consumers, not resource-cache owners. Continue publishing and reporting snapshot revisions. |

The search covered direct generation references, `contextTarget`, resolved-context
projections, remote transition revisions, callbacks, task/request identities and
action authorization. Relevant source families are `Ibudo/{Git,FileTree,FileSearch,
FileWatch,FilePreview,Runtime,RuntimeComposition,LocalControl,Tmux}`,
`IbudoCommands`, `IbudoPaneRuntime/TerminalContext`, and
`IbudoTerminalRuntime/SSH`.

## Verification matrix

- Shared store/resolver tests: presentation, file/buffer/capability updates,
  selected versus inactive providers, CWD/routing changes, combined changes,
  replacement, removal, reconnection, heartbeat renewal and revival.
- Git and Files runtime integrations: preserve context/selection for presentation
  updates, update source metadata, retain action availability, invalidate on real
  selected-resource changes.
- Remote registry integration: compatible pending reads survive metadata changes;
  incompatible transitions and return-to-original sequences reject stale work.
- Preserve existing action/bridge, palette, resolver, Git stale-result and mutation
  regression coverage.
- Build IbudoDebug, run serial Xcode checks without coverage, run repository-wide
  SwiftLint `file_length`, and check whitespace.
- Live IbudoDebug check using the saved `coder-adapt-aurum` profile, without sending
  commands to an agent pane or writing remote project files. Record any transitions
  that require fixtures instead.

## Automated results

- Final SwiftPM selection passed 221 tests across the context, remote tool,
  remote Files and SSH capability transport suites. This includes ten shared
  resource-revision tests and pending-read tests using authenticated fixture events.
- Three new component tests passed: Git action authority and expanded diff retention,
  Files listing/selection retention with genuine CWD retarget, and title changes
  during suspended Git resolution.
- Broader component coverage passed all 81 Files tests, all 19 sidebar-diff tests,
  and 131 of 134 Git-context tests. The remote tree test was updated from its old
  snapshot-generation assumption to verify presentation retention and resource
  invalidation; all six remote tree tests then passed.
- Three Git refresh tests fail in both the changed implementation and a comparison
  run with the original five Git targeting/model/coordinator files from HEAD.
  These tests concern automatic failure activity, manual refresh scheduling and
  materialized refresh slice selection. They do not update terminal providers.
  No full clean-HEAD build is claimed.
- Quality review found and resolved active tmux routing beneath selected Neovim,
  fallback CWD precedence, expired-Neovim CWD ABA protection, and title changes
  during pending Git resolution. No code blockers remain.
- Final restored-source component rerun passed all nine selected tests (three new
  context integrations and six remote tree tests). `just build-debug-app` succeeded.
  Repository-wide `swiftlint lint --no-cache --only-rule file_length` exited zero:
  67 warnings, no errors, 1,476 files. `git diff --check` passed.

## Live verification and limits

The rebuilt IbudoDebug connected using saved profile `coder-adapt-aurum`. From a
visually verified plain shell, `ta 0` attached the existing session. No input was
sent to the agent after attachment, and no remote project files were modified.

- The terminal label changed from the shell title to the existing tmux target.
- The genuine shell-to-tmux transition changed execution/CWD/source/resource
  identity at 18:03:13 UTC and retargeted Git from the home directory to the project.
  The repository branch and seven changed files loaded, and an existing diff
  expanded successfully.
- Files loaded the matching remote project directory and its entries.
- The expanded diff remained open while Git stayed visible. Switching to Files
  and back recreated the Git sidebar with collapsed diffs; that view-lifecycle
  behavior is separate from provider invalidation and was not changed.
- Through 18:04:30 UTC, the attached agent remained idle. There were no post-attach
  title-only provider changes, so this run does **not** establish live retention
  during a spinner/title-change sequence. Automated shared and surface tests cover
  that case. The subsequent user-driven run below supplies live confirmation.

### Subsequent user-driven title-change verification

The user worked in the attached IbudoDebug tmux pane and reported no Git sidebar
flashing. Inspection of the Debug trace confirmed 37 provider updates between
18:24:06.316 and 18:25:45.908 UTC on October 20. Every update reported
`tmux.target.pane.name,tmux.tmux.targets`; snapshot generation advanced from 4 to 41.

Across 18:24:00–18:27:39.886 UTC there were zero Git retarget events and zero
sidebar context resets. Git remained active: all 44 refresh starts retained
context generation 5 and reported a cache hit. This confirms the previously
observed title-change-to-reset chain did not recur during this run, consistent
with the user's visual observation.

The probes identify changed fields, not exact title strings or which listed tmux
target changed. Refresh cache hits do not independently prove every file-diff
cache entry was retained. The confirmed result is continued snapshot publication
without Git context invalidation or sidebar reset.

The extracted evidence is saved in
`/Users/asyl/Library/Caches/ibudo-context-live-title-validation.json`.

Local Neovim transitions, capability changes, selected tmux route changes,
registration replacement, freshness recovery, and incompatible in-flight work
were exercised with fixtures rather than by disturbing the remote agent.
Persistent previews, palette actions, ports, and comment delivery were audited
and retain their existing guards; they were not manually exercised in this run.

The first Debug launch stalled during terminal startup; a second launch was
responsive. The cause was not established and no speculative code change was made.

Evidence is saved under `/Users/asyl/Library/Caches/`: `ibudo-context-live-validation.json`,
`ibudo-context-swiftpm-final.log`, `ibudo-context-final-component-tests.log`,
`ibudo-context-regressions.log`, `ibudo-context-debug-build.log`, and
`ibudo-context-file-length.log`. The original-Git comparison log is in
`ibudo-context-git-baseline/`.

The existing DEBUG reset probes are deliberately retained for validation. They
record changed field names and generations rather than remote title/path contents.
Snapshot generation remains visible in provider probes; Git's existing
`terminalProviderGeneration` field now holds the shared resource revision.

The three independently reproduced Git refresh failures are intentionally deferred.
No commit or push is part of this change.
