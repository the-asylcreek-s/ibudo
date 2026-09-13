# Ibudo git-changes.10 completion

Date: 2026-09-13

Task: `git-changes.10`, Git Network Sync Workflows

Design: `docs/specs/2026-08-08-ibudo-git-changes-10-design.md`

Plan: `docs/plans/2026-08-10-ibudo-git-changes-10.md`

## Completion decision

`git-changes.10` is complete within its approved local Git network workflow scope.
The user directed this closeout after the live verification and task fixes described
below, with the full-suite baseline failures already disclosed. This is a task
acceptance decision, not a declaration that every repository test passes.

The plan originally required all maintained Xcode suites to pass before closeout.
The user-directed closeout accepts the task-specific evidence below despite the
known failures outside this task. Those failures remain open and were not repaired
or reclassified as passing. Full hosted integration coverage was not recertified;
the task's hosted Git panel suite was run and passed.

## Scope completed

The followed local repository exposes explicit Fetch, Pull, Push, and Publish.
Operations capture repository and branch authority, reacquire it inside the shared
repository queue, and use exact configured remotes and refs. They run with bounded
output, closed stdin, non-interactive credentials, cancellation and deadlines.
Started operations refresh local truth; ambiguous Push/Publish outcomes use exact
remote readback and never automatically retry.

The September closeout fixes additionally:

- Give the remote picker initial native focus, Tab/Shift-Tab traversal, Escape
  cancellation, and Return activation while preserving terminal input after dismissal.
- Recognize exact-ref non-fast-forward and fetch-first porcelain rejection summaries
  and show fetch/integrate guidance. Other rejection reasons remain distinct from
  this bounded classification; no raw output enters the message or traces.
- Emit command-start events after successful process launch, preserve actual phase
  timing, and distinguish process results from final classified operation outcomes.
  The coordinator no longer synthesizes command and reconciliation phases afterward.

## Exit criteria and evidence

| Exit criterion | Evidence |
| --- | --- |
| Explicit Fetch, Pull, Push, Publish; no combined Sync | Built-in action descriptors, Git panel model and hosted tests; all four actions exercised in rebuilt IbudoDebug. |
| Manual Fetch with one exact remote | Exact argv and local bare-repository tests; live Refresh did not update cached remote truth, while explicit Fetch did. Multi-remote picker cancellation started no operation. |
| Pull exact upstream while preserving Git policy | Service authority/argv tests and merge/rebase/ff repository fixtures; live fast-forward Pull and configured-merge conflict handling. |
| Pull rejects option-like remote before starting; other actions preserve exact names | GitRemoteSync parser, policy, action, authority and local-repository tests include option-like remotes and end-of-options separation. |
| Exact Push and same-name Publish without force | Live GitHub branch/upstream readback and local alternate-remote selection; divergent Push preserved remote history. Exact-ref rejection and Publish verification tests passed. |
| Captured context, final preflight, queueing, bounded execution, refresh | Service, runner and runtime tests cover stale authority, operation ownership, cancellation, refresh domains and production dispatch. Pending UI disables competing actions. |
| Ambiguous outcomes reconcile or remain unresolved without retry | Reconciliation authority/parser/service tests and lifecycle observer tests cover readback boundaries, refusal, uncertainty and no retry. |
| Targeted GitHub refresh without polling | Runtime effect and production wiring coverage; original task implementation remains responsible for the explicit-operation callback policy. |
| Remote contexts start no local work; private diagnostics | Action exclusion and privacy coverage; scoped production safety scans; live trace attribute audit. |
| Focused checks and Debug build pass | Results below; final visual and real-provider coverage is explicitly bounded below. |

## Live IbudoDebug verification

The app was quit, rebuilt with `just build-debug-app`, and launched from shared
DerivedData. Computer use exercised a fresh clone of the user-authorized
`Asylcreek/test-prs` repository on dedicated verification branches. Shell commands
prepared disposable data and independently checked Git refs, upstream configuration,
working-tree state and trace output; the actions under test were activated in the UI.

- Publish created the exact same-name GitHub branch and configured its upstream;
  the control changed from Publish to Push.
- Push uploaded a test commit; Push 1 returned to Push.
- A peer checkout advanced the remote. Local Refresh left HEAD and the cached
  upstream unchanged. Fetch advanced only cached upstream truth and displayed Pull 1.
- Pull advanced HEAD to that exact upstream commit, installed the peer file, left a
  clean tree, and cleared the behind count.
- Divergent Push was rejected without changing remote history. After the fix, the
  UI instructed the user to fetch and integrate the remote changes before pushing.
- With two remotes, cancellation created no upstream or remote branch. Selecting
  alternate published only to the selected disposable bare remote.
- Physical Publish activation focused the first remote. Tab and Shift-Tab moved
  inside the picker, Escape removed it, Return dispatched the selected remote, and
  subsequent terminal input worked after dismissal.
- Pull with conflicting edits retained MERGE_HEAD and an unmerged file. The UI
  displayed the conflict and instructed completion or abort through Git.
- A controlled slow Fetch remained repository-owned while its trace showed an
  actual start before completion. The temporary delay configuration was removed.

The test merge was aborted in the disposable clone. Existing project branches were
not changed. The dedicated test-prs branch and local fixture were retained for
reproduction; no pull request was created. Original IbudoDebug Tab 4 was restored.

## Trace verification

Runtime traces now correlate phases by operation ID and include action, bounded
command kind, start disposition, process outcome, final outcome, diagnostic code,
refresh domains and elapsed timing. Reconciliation events surround actual readback.

A live rejected Push recorded 3,959 ms remote observation, 3,558 ms Push, and
7,883 ms total operation duration, with `git_remote_push_non_fast_forward` and
`not_applied`. A controlled Fetch wrote `command_started` while still pending,
then recorded 14,336 ms command duration, 14,493 ms operation duration and refresh.

The 32 captured live records contained only the expected bounded attributes.
Checks found no repository path, remote name, URL, ref, object ID, command output,
or fixture credential material. Picker focus itself is verified by hosted event
routing and direct computer use; network traces do not claim picker-specific focus
instrumentation or subjective UI acceptance.

## Automated verification

| Command | Result |
| --- | --- |
| `swift test --no-parallel` | 2,848 tests in 281 suites passed. |
| `swift test --no-parallel --filter 'GitRemoteSync\|GitCommandRunnerSwiftPMTests'` | 101 tests in 13 suites passed; subsequent lifecycle/runner rerun passed 7 tests. |
| `just focused-test IbudoComponentTests IbudoComponentTests/GitPanelRemoteSyncTests` | 20 passed. |
| `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitRemoteSyncTests` | 11 passed, including trace timing, privacy and single Activity lifecycle. |
| `just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitPanelRemoteSyncHostedTests` | 7 passed. |
| `just build-debug-app` | Passed using shared DerivedData. |
| `swiftlint lint --no-cache --only-rule file_length` | Exit 0, no error-level findings. |
| `git diff --check` and new-file whitespace checks | Passed. |

Independent review found no material blocker in the rejection, picker or trace fixes.
The new routing test initially exposed missing Tab/Escape handling. Its final helper
checks visible windows, since dismissed native popover windows may remain retained.

Local transcripts and sanitized trace captures are retained under
`.build/verification/completion-audit/`, including `git10-fixes-verified.md`,
`git10-final-swiftpm.log`, `git10-final-hosted.log`, `git10-trace-component.log`,
`git10-fixed-traces.ndjson` and `git10-inflight.ndjson`. These ignored artifacts
supplement this committed evidence summary and may be removed by build cleanup.

## Remaining boundaries

Earlier full Xcode unit verification ran 456 tests with four assertion failures in
sidebar-mode and focus-trace tests. Full component verification ran 1,763 tests,
with three skipped and ten assertion failures in composer and SSH CWD tests. Those
failures are not claimed resolved by this completion record.

Real-host credential prompts/failures, protected-branch policies, hooks, cancellation,
timeouts and every multi-window interaction are not exhaustively manually certified.
Automated contracts cover deterministic failure and lifecycle handling. Final
subjective acceptance remains user-owned as the approved design specifies.

Force push, dedicated pull-rebase, combined Sync, automatic fetch, remote management,
remote SSH Git, credential storage, worktree/submodule UI and downstream tasks remain
outside this completion.
