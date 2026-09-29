# Remote Git and repository controls implementation plan

**Goal:** Support existing Git workflows locally and over SSH, discover direct child repositories under a non-Git CWD, and provide compact repository, branch, network and commit controls with traces and Activity events.

**Architecture:** Reuse Git services and parsing behind immutable execution bindings. Repository identity includes its endpoint; connection generation belongs to request lifetime. Extend the existing helper protocol for remote execution and narrow repository file access.

**Source specification:** The user-approved requirements in this chat.

## Required behavior

- A CWD inside a repository uses its enclosing repository.
- Otherwise discover only direct child repository roots, including valid `.git` files. Sort alphabetically and default to the first. Preserve an explicit selection while it remains valid in the same context.
- A picker switches repository context without changing the terminal CWD. A parent with no repositories shows the no-repository state.
- Existing Git actions execute on the selected repository's host. Preserve local behavior and captured Changes ownership.
- Follow the supplied Zed controls as interaction/layout references, implemented using Ibudo's architecture. Expose only existing Git actions. Remote GitHub/`gh` workflows are outside this change; preserve local GitHub behavior.
- Correlate traces across the operation. Activity records meaningful operations and actionable failures, preserving SSH privacy.
- No source commits or pushes. Fixture commits are permitted solely to test Git functionality in disposable repositories.

## Task 1: Identity and discovery

Modify Core Git identity/context contracts, resolver, identity-keyed stores and queues, captured Changes contracts, and their pure tests. Add a Codable endpoint to repository identity with legacy records decoding as local. Never canonicalize remote paths through the Mac filesystem. Keep immutable session/connection receipts separate from repository equality. Add enclosing-first, direct-child-only discovery, deterministic alphabetical order and valid selection retention. Preserve complete identity through caches, mutation gates and captured panes, including refresh coordinator reconstruction. Verify host collisions, legacy decoding, local resolution, child ordering, grandchildren exclusion, `.git` files and selection retention with focused SwiftPM tests.

## Task 2: Remote helper Git transport

Modify helper protocol/server and Swift SSH contracts/runtime; add a runner bound to an immutable target. Preserve command argv, stdin, approved environment, output limits, deadlines and start evidence. Run Git directly without a shell. Cancellation terminates subprocesses; a lost response is not proof a mutation did not run. Validate negotiated capability and current session. Repository authority permits the enclosing root or validated direct children of trusted CWD without widening existing remote-file authority. Preserve caller output limits, including existing unlimited working-tree diff/numstat requests; transport chunk size is not a total diff limit. Test wire validation, real helper subprocesses, binary output, stdin, missing Git, bounds, cancellation and stale sessions.

## Task 3: Host-aware services

Reuse refresh, mutation, branch, diff, history/stash and network services with bound runners. Add narrow async repository-file access for untracked content and administrative path existence, with local and remote implementations. Remove local filesystem assumptions from untracked diffs, pull continuation and error classification. Feed unstaged stash patches to `git apply` through stdin rather than local temporary paths. Verify equivalent fixture behavior for local and remote execution, text/binary/symlink content, stash and pull continuation.

## Task 4: Runtime and observability

Wire immutable execution bundles into focus, repository selection, action handlers and captured Changes. Replace blanket SSH refusal with validated remote routing. Preserve local FSEvents; remote visible demand uses bounded polling through current refresh coalescing. Refresh after mutations/reconnect; reject stale results. Do not replay mutations on disconnect; retain uncertain outcomes until readback. Trace discovery, selection, requests, operation lifecycle and reconciliation using operation/request correlation and bounded metadata. Never emit SSH profile, credential, session, instance or generation identities, even opaque forms. Endpoint identity uses the immutable SSH launch snapshot; remote context follows existing Neovim, tmux, then trusted-shell precedence. Use a dedicated Git capability, never generic command execution through remote-tool ingress. Activity covers user operations and deduplicated failures. Exclude remote paths, hosts, commit messages, payloads and raw stderr from diagnostics. Verify switching, two-host identity, captured panes, disconnects and privacy in focused runtime tests.

## Task 5: Git controls

Modify existing app-shell Git panel and presentation bindings. Provide compact repository / branch controls with separate searchable pickers. Group existing network actions under primary action plus dropdown. Place the existing staged-commit button within the commit-message area. The current extra-modes menu is a disabled placeholder, so omit that empty menu; do not add Amend, Commit Tracked, Signoff or Skip Hooks. Preserve enablement, confirmations and command dispatch. Add no new Git actions. Inspect actual IbudoDebug appearance and test search, keyboard navigation, dismissal and disabled/loading states.

## Task 6: Acceptance and final review

Run local regression on this Mac and remote Git acceptance on both `coder-adapt-backend` and `coder-connect-hub`. Disposable local repositories belong in `~/Documents`; remote fixtures belong under each remote home `Documents` directory. Use unique task-owned directories, never existing user repositories. Test enclosing/direct-child/empty contexts; tracked and untracked diffs; stage/unstage; staged commit; branches/history/stash; network operations against disposable bare remotes; selection/captured panes; reconnect; traces/Activity. Verify actual Git state on the intended host. Clean up only identified task-owned fixtures when no longer needed.

## Execution and verification constraints

- Run implementers sequentially with fresh context. Spec review must pass before separate code-quality review for every slice. Resolve findings before advancing.
- Follow AGENTS.md. Keep the smallest cohesive change; no unrelated cleanup or arbitrary file splitting.
- Pure tests go under SwiftPMTests. Use focused filters; existing tests need not have their fixture locations rewritten. New disposable repositories use Documents.
- Xcode uses justfile's shared DerivedData, coverage disabled and serial workers. No reusable build artifacts in `/private/tmp`.
- After Swift changes, repository-wide `swiftlint lint --no-cache --only-rule file_length` must exit successfully. No threshold changes or suppressions.
- Regenerate project membership as needed. Verify helper builds, bundled helper freshness, focused SwiftPM/Xcode suites, debug app build, `git diff --check`, and actual UI behavior.
- Replan if identity routing requires an unsafe global mutable host, if remote operations could fall back to local execution, or if an existing Git operation cannot preserve its behavior remotely. Do not silently omit it.

## Progress

- Planning and baseline inspection complete; the baseline SSH Git panel reported unavailable. Remote execution is now implemented.
- Tasks 1–6 complete. Implementation slices and final acceptance corrections passed spec and quality review. Local and both-host live workflows passed, followed by final combined debug build and controls inspection.
- Task 4 verification: focused runtime, owner, polling, privacy and failure regressions passed; final debug build succeeded; file-length check has 0 serious violations. Live helper checks passed on both remote machines. Local and workspace-102 app stage/unstage smoke passed; full acceptance remains in task 6.
- Task 3 verification: 243 focused SwiftPM tests, one component regression, 39 focused quality-fix regressions, app build and file-length checks passed. Bound service APIs and review evidence are under `.build/verification/remote-git/`.
- Task 2 verification: 96 focused Swift tests, full Go race suite, missing-file and concurrent-request regressions, helper source freshness, project generation and file-length checks passed. Source checkpoint and final logs are under `.build/`.
- Task 1 verification: 71 focused tests; 126 independent regression tests; existing resolver suite 12 tests; component test build succeeded; repository file-length check passed with 0 serious violations. Logs and source checkpoint are under `.build/verification/remote-git/`.
- Work stays in `/Users/asyl/Documents/ibudo` on `feat/remote-git`, as requested. The initial managed worktree was removed after transferring the plan.
- Pre-change IbudoDebug local detection, stage-all and unstage-all verified on the task-owned `alpha` fixture, including Git index readback.

## Relevant existing documentation

- `docs/specs/2026-06-02-ibudo-task-catalog.md:2647`: remote Git deferred until helper depth and service abstraction exist; no earlier dedicated implementation plan.
- `docs/architecture-decisions/32-ssh-pane-launch-identity-and-remote-capability-channels.md:26`: immutable launch destination. Lines 130–168 define trusted current context and diagnostic privacy.
- `docs/architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md:129`: remote-tool ingress is not arbitrary command execution. Git needs its own capability.
- `docs/architecture-decisions/07-ssh-architecture.md:176`: remote operations belong to the capability layer.
- `docs/specs/2026-08-08-ibudo-git-changes-10-design.md:389`: network operation authority, queue-time validation, bounded noninteractive execution and no replay. Lines 520–541 define one Activity lifecycle per user action.
- `docs/specs/2026-07-28-ibudo-git-changes-07-design.md:481`: remote paths must not reach local filesystem operations; captured Changes retain their repository ownership.

Old release exclusions are superseded by the approved remote Git scope. The ownership, transport separation and privacy invariants remain applicable.

## Zed transport comparison

Zed SSH uses whole protobuf envelopes with a u32 length prefix (`crates/remote/src/protocol.rs`, `transport.rs`), without a 1 MiB limit. The 1 MiB constant in its WebSocket message stream controls retained buffer capacity. Generic GitDiff truncation is separate from editor diff-base responses, which carry whole content. Ibudo keeps small streaming frames for existing transport and operation lifecycle, while preserving each caller’s total output limit. No blanket 64 MiB remote output ceiling is introduced.

## Live acceptance evidence

Disposable repositories under Documents were exercised on this Mac and both requested remote profiles. Repository discovery and switching, tracked/untracked diffs, staging, commits, branch creation, Publish, Fetch/Pull, Push, history, and stash workflows passed with Git state read back on the intended host. Captured Changes remained bound to its original repository while the sidebar selection changed. Terminating the dedicated Git channel allowed a later refresh to open a new channel; closing the original source terminal produced an unavailable-source error rather than substituting another terminal.

Acceptance corrections preserve remote endpoint identity through branch adapters, bind each captured read to one execution receipt, renew future independent requests after channel failure, and prune obsolete authority bindings. Interrupted mutations are never replayed. Remote GitHub PR operations remain explicitly unavailable; local GitHub behavior is preserved.

The final live diagnostics audit found one terminal Activity record per tested mutation/network action and no remote protected-value leaks in 5,549 Git/GitHub/action spans. Targeted recovery/privacy suites passed (77 component and 12 SwiftPM tests). Full details and logs are in `.build/verification/remote-git/app-acceptance.md` and `task4-live-evidence.md`.

Final controls verification passed 83 component tests and 11 hosted tests. The actual picker passed keyboard search/selection/dismissal; compact height and long-name layout were checked in the rebuilt app. Local stash Apply restored the expected untracked file while retaining the stash. Final debug build, helper bundle freshness, and diff checks passed. Repository-wide file-length lint reported 67 warnings and zero serious violations. Only the local checkout remains; no source commits were created. Disposable Documents fixtures remain available for user verification.

## Controls and switching follow-up

User-requested revision: show adjacent, left-aligned branch icon, repository name when available, slash, and branch name. Preserve separate pickers. Remove the ellipsis. Arrange tabs, action row, expanding file/history content, then the repository/network and commit container anchored at the bottom.

Verification uses existing hosted geometry/keyboard coverage and live narrow/wide app inspection. Compare Zed's retained repository state with Ibudo's discovery and cache lifecycle before changing switching behavior. Live warm local picker switching currently rediscovers for 120–130 ms before using an existing cached snapshot. Any adoption must preserve exact endpoint, source receipt, stale-result rejection, and mutation authorization; arbitrary CWD changes and reconnects still require valid discovery.

Follow-up complete: identity controls are adjacent with one branch icon; the details menu is removed; tabs/actions/content precede the bottom repository/network/commit container. Hosted checks passed 16 short/tall/narrow/wide geometry cases across both existing tabs (4 tests total). Live final app inspection confirms the order and spacing.

Zed keeps repository entities and cached status, then changes the active entity without rediscovering siblings. Ibudo now retains only the latest verified discovery per tab and uses that for same-context picker selection. It verifies the selected live root before publishing its matching bundle and existing cached snapshot. Normal CWD/reconnect discovery remains. Request ownership prevents stale validation/cache results and closed-tab fallback from restoring retained state. No Zed code was copied.

Twenty focused component tests pass. Final debug build, full file-length check (68 warnings, zero serious violations), and diff check pass. Warm local picker resolution measured 44 and 48 ms, versus the earlier 120 and 128 ms; these measure resolving-to-published-context spans, not a universal frame-latency guarantee. Both remote profiles passed alpha/zulu switching with correct branch/file state; warm remote returns measured 119 and 136 ms including remote validation. Cold status still requires a first refresh. Findings, exact deltas, and logs are in `.build/verification/remote-git/{switch-research.md,layout-revision.patch,selection-revision.md,selection-revision-live.json}`.

### Discovery status and picker indicators follow-up

Completed the empty-state footer correction and discovery-triggered branch/working-tree loading. Discovery still returns repository identities without waiting for sibling status; a serial background pass fills the existing shared store, prioritizing selection. While the current Git context is visible, unselected siblings refresh every five seconds. History, stash and diffs remain demand-driven. The picker projects cached status as conflict/deleted/modified/added indicators, with clean and unknown states distinguished.

Source/context loss, tab changes, overlapping reconciliation and shutdown reject obsolete background work. Remote failure diagnostics preserve the existing privacy boundary. Independent specification and code-quality reviews passed after lifecycle and diagnostic corrections.

Validation: 33 component tests, 6 hosted tests, debug build and repository-wide file-length check passed. Live local and both remote profiles verified first sibling selection using prefetched snapshots, status indicators, stage/unstage against actual indexes, empty-state controls and unselected status updates. The actual adapt-backend projects picker matched Git status for all five repositories. Evidence: `.build/verification/remote-git/status-revision-report.md`, `status-revision-acceptance.md`, and `status-revision-live.json`.
