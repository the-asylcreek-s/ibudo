# Ibudo `git-changes.09` Completion

Date: 2026-08-01

Task: `git-changes.09` — GitHub PR Workflows

Design: `docs/specs/2026-07-30-ibudo-git-changes-09-design.md`

Plan: `docs/plans/2026-07-30-ibudo-git-changes-09.md`

## Scope Completed

`git-changes.09` is complete.

The implementation adds a local-only GitHub pull-request workflow through
non-interactive `gh` and existing Ibudo Git/browser/runtime seams:

- exact-host repository resolution with distinct missing executable,
  authentication, unresolved, ambiguous, unsupported, and ready states
- independent current-branch and Open/Closed/Merged/All last-known-good query
  slices, bounded to 30 rows and protected against context/query ABA results
- native Create and Merge forms plus exact target-bound Checkout, Close, and
  Merge confirmation flows
- explicit push/publish consequences through the existing local Git queue,
  with authoritative post-command GitHub readback
- versioned cached query state and durable unresolved mutation records in the
  existing `github_cache` storage seam
- exact-repository operation exclusion, relaunch restoration, reconciliation,
  termination persistence, and remaining-step cleanup
- opaque `github.*` registry actions, bounded Activity events, privacy-safe
  traces, browser handoff, modal lifecycle, and remote/SSH rejection
- production Git-panel projection, async dispatch, scheduled repository-context
  capture, post-dispatch refresh, and signed debug-app composition

## Catalog Exit Criteria

The task catalog exit criteria are satisfied:

1. **`gh` authentication failure is handled clearly.**
   Repository resolver, parser, service, command-runner, runtime, and Git-panel
   tests distinguish missing `gh`, pre-resolution authentication, exact-host
   authentication, malformed/unresolved identity, ambiguity, and readiness.
2. **Current branch PR metadata is shown when available.**
   Head-bound current-query contracts, typed check aggregation, deleted-fork
   projection, stale-result rejection, and Git-panel component tests cover the
   required metadata and distinct state presentation.
3. **Create PR supports title, body, base, draft, and push/publish as needed.**
   Create policy/service/local-repository suites and native hosted form tests
   cover exact form capture, stdin-only body handling, explicit consequence,
   local queueing, post-push equality, retained form state, and authoritative
   applied/not-applied/unresolved classification.
4. **Merge/close/checkout confirm when high consequence.**
   Checkout, Close, Merge, mutation-contract, reconciliation, cleanup, runtime,
   and hosted modal suites cover exact one-use authority, final preflight,
   queue/immediate merge behavior, and cleanup ordering.
5. **PR review conversations and approvals are not modeled.**
   Create-time reviewer assignment is metadata only. The action family, UI,
   stores, services, and safety scans contain no review conversation, comment,
   files, approval, or check-log workflow.

## Boundary Held

The implementation remains within the accepted `.09` boundary:

- no review conversations/comments/approval workflows, PR files, check details,
  or check reruns
- no general Git sync, polling, pagination, search, worktree management, or
  provider abstraction
- no force/admin workflow, implicit fork/remote/upstream creation, or guessed
  `origin`
- no GitHub Local Control exposure, Root Search PR rows, remote/SSH execution,
  new pane/tab/sidebar, renderer work, or surrounding UI redesign
- no mutation title/body, raw arguments/output, repository path/private
  identity, token/scopes, remote URL, browser query/fragment, or worktree path
  in trace or Activity projection

## Task 1–7 Evidence

The counts in this section capture the original completion snapshot. Later
feature-branch verification is recorded under Post-completion Updates.

| Plan task | Concrete evidence |
| --- | --- |
| 1 — contracts/configuration | `GitHubContractSwiftPMTests` 6/6, `GitHubCheckPolicySwiftPMTests` 4/4, `GitHubMutationContractSwiftPMTests` 15/15, `ConfigurationBoundarySwiftPMTests` 2/2, and `ConfigurationTemplateWriterSwiftPMTests` 6/6. |
| 2 — command runner/resolution/read service | `GitHubCommandRunnerSwiftPMTests` 5/5, `GitHubParserSwiftPMTests` 9/9, `GitHubRepositoryResolverSwiftPMTests` 9/9, `GitHubServiceSwiftPMTests` 9/9, and `GitCommandRunnerSwiftPMTests` 2/2. |
| 3 — cache/store/operation ownership | `GitHubCacheStoreSwiftPMTests` 11/11, `GitHubRepositoryStoreSwiftPMTests` 18/18, `GitHubOperationCoordinatorSwiftPMTests` 10/10, and `MigrationRunnerSwiftPMTests` 2/2. |
| 4 — Create | `GitHubCreatePolicySwiftPMTests` 4/4, `GitHubCreateServiceSwiftPMTests` 18/18, `GitHubCreateLocalRepositorySwiftPMTests` 4/4, and `GitOperationQueueSwiftPMTests` 16/16. |
| 5 — Checkout/Close/Merge/reconciliation | `GitHubCheckoutPullRequestSwiftPMTests` 9/9, `GitHubClosePullRequestSwiftPMTests` 8/8, `GitHubMergePullRequestSwiftPMTests` 15/15, `GitHubMutationReconciliationSwiftPMTests` 10/10, `GitHubMergeCleanupSwiftPMTests` 9/9, and `GitBranchMutationServiceSwiftPMTests` 24/24. |
| 6 — actions/runtime/privacy | `GitHubActionSwiftPMTests` 8/8, `BuiltInActionCatalogSwiftPMTests` 29/29, `LocalControlAllowlistSwiftPMTests` 13/13, `RuntimeLaunchBootstrapGitHubTests` 26/26, `RuntimeLaunchBootstrapBrowserTests` 53/53, `RuntimeLaunchBootstrapTraceTests` 18/18, and `RuntimeLaunchBootstrapGitSSHPrivacyTests` 1/1. |
| 7 — Git panel/native modals | `GitPanelViewTests` 39/39, `GitHubRuntimePersistenceCompositionTests` 8/8, Create/control `GitHubPullRequestModalHostedAppTests` 2/2, retained/not-applied/unresolved `GitHubPullRequestModalRetentionHostedAppTests` 6/6, Merge authority/control `GitHubPullRequestModalMergeHostedAppTests` 6/6, confirmation/focus `GitHubPullRequestModalConfirmationHostedAppTests` 3/3, sequential-session `GitHubPullRequestModalStressHostedAppTests` 1/1, and termination `GitHubPullRequestModalShutdownHostedAppTests` 1/1. |

The runtime persistence selector proves zero-network startup restoration,
same-repository exclusion, exact unresolved-record survival, termination
ordering across the modal-submission/coordinator-begin race, bounded failed-write
retry that cancels Quit without losing in-memory exclusion, later Quit retry,
and restored-operation-first explicit Sync. The storage and operation
coordinator SwiftPM suites separately prove unresolved-record corruption/version
handling, exclusive ownership, retry retention, classification, and deletion.

## Done Boundary Evidence

| Required boundary | Evidence |
| --- | --- |
| Exact host plus `owner/name`; distinct resolution/auth states | Repository resolver, parser, service, command-runner, runtime, and panel suites. |
| Exact `--repo`, `--hostname`, encoded API endpoint; no ambient repository | Service/command-runner request assertions and production privacy scans. |
| Panel observation and watcher refresh start no GitHub read | Repository-store observation tests and runtime GitHub tests. |
| Current PR is bound to local ref/HEAD and retains typed metadata | Contract, parser, service, repository-store, and panel projection suites. |
| Check aggregation remains conservative and keeps no-checks distinct | `GitHubCheckPolicySwiftPMTests` and parser tests. |
| Independent bounded filters with Open initial state | Repository-store, service, and Git-panel tests. |
| All loading/empty/failure/auth/detached/active/unresolved states differ | Runtime and Git-panel projection tests. |
| Cache identity, TTL, corruption, version, and repository separation | `GitHubCacheStoreSwiftPMTests`. |
| Repository/branch/query ABA results are rejected | `GitHubRepositoryStoreSwiftPMTests` and runtime restoration tests. |
| Create captures exact form/consequence and keeps body off argv/files/traces | Create policy/service/local-repository, hosted form, Activity, and trace tests. |
| Create never guesses remote or pushes implicitly | Create policy/service/local-repository suites. |
| Full upstream/live-head publish matrix is enforced | Create policy and service suites. |
| Push/publish uses local queue and exact post-push equality | Create service/local-repository and queue suites. |
| Open PR validates exact host and TOML browser destination | Browser runtime and GitHub runtime selectors. |
| Checkout uses exact target, dirty-only confirmation, final queue preflight, and no force | Checkout and branch mutation suites. |
| Close always confirms and sends no comment/delete flags | Close, mutation-contract, and runtime confirmation tests. |
| Ordinary Merge binds method/head and sends no admin flag | Merge and mutation-contract suites plus forbidden-flag scan. |
| Queue-required Merge binds queue authority and sends no user strategy | Merge and mutation-contract suites. |
| Started mutations classify only through authoritative server truth | Create, Close, Merge, and reconciliation suites. |
| Durable unresolved state survives relaunch and reconciles before Sync | Cache, operation-coordinator, reconciliation, persistence composition, and runtime termination tests. |
| Immediate cleanup defaults off and runs Switch → local delete → remote delete | Merge cleanup, reconciliation, and persistence composition suites. |
| Scheduled/queued/unresolved Merge performs no cleanup | Merge, reconciliation, cleanup, and persistence tests. |
| Pending/unresolved/classified operations reproject beyond view lifetime | Repository-store, operation-coordinator, runtime lifecycle, and persistence tests. |
| Opaque registry actions; presentation actions create no mutation Activity | Action, catalog, runtime, and Activity tests. |
| Palette has captured current actions; Root Search has no PR rows; Local Control rejects GitHub | Action/catalog/Local Control suites. |
| One bounded `.github` Activity event owns each user-visible operation | Action, runtime, Activity-store, and reconciliation tests. |
| Trace/Activity privacy omits private and raw fields | Runtime trace/privacy selectors and scoped scans. |
| GitHub dispatch spans omit `context.repo_path` | Runtime trace tests and forbidden-field scan. |
| Remote/SSH contexts start no GitHub workflow | Action and GitSSH privacy suites plus remote-helper scan. |
| Existing local Git/browser/config/storage/action behavior remains covered | Focused Git command/branch, browser, config, storage, catalog, and full-suite attempts. |
| No excluded product families entered scope | Action/source/UI scans and the boundary review above. |
| Focused SwiftPM/component/integration evidence is nonzero | All Task 1–7 selectors listed above passed. |
| Generated project, signed debug app, formatting, lint, and catalog integrity | `just generate`, `just build-debug-app`, `git diff --check`, file-length lint, design checksum, and empty catalog diff. |
| Subjective UI and real mutation acceptance remain user-owned | Manual read-only runtime check below; no Create/Close/Merge/Checkout mutation was submitted. |

## Runtime Corrections Found By Manual Evidence

The manual runs against the real debug app exposed six integration
faults that focused code reasoning had not proven:

1. mutation availability was published before captured authority restoration
   completed
2. the production scheduled Git reconciliation did not capture the GitHub
   target before panel projection
3. GitHub panel actions fell through synchronous dispatch and recorded
   `missing_handler` because the async helper admitted only `git.*`
4. real `gh pr list` output omitted `headRepository.url`, although it retained
   exact `nameWithOwner`, so the list parser rejected valid rows
5. a failed first list acquisition updated the store but did not reproject the
   panel, leaving the visible list in `Loading`
6. GUI launch supplied only the system PATH while the installed `gh` lived in
   the user Nix profile, so executable discovery misclassified it as missing

Each fault was corrected with focused runtime regression coverage. The final
async path traces dispatch, preserves GitHub modal-owned confirmation, refreshes
after completion, and publishes the captured ready target.

Final review also found that production-owned presentation tasks did not own the
modal's nested mutation task. Production now records modal submission tasks and
their durable Create/Close/Merge operation IDs. Termination rescans across the
submission/coordinator-begin race, persists any active record before
cancellation, and cancels Quit with explicit feedback when bounded persistence
retry remains unavailable. That failure path retains in-memory mutation
exclusion and leaves GitHub read/restoration state usable for a later Quit
retry. Operation-coordinator ownership rejects double persistence or
completion. The production-path regressions failed before the fixes, then
passed with exact persistence-before-cancel, permanent-write-failure, later
Quit, and second-runtime restoration evidence.

Final review also found that a canceled merge-presentation task could resume
after its preflight reads and repopulate a modal after shutdown. The production
path now checks cancellation after the reads and before creating the session or
presenting. Its focused regression terminates at that boundary, releases and
awaits the canceled task, and proves that no merge session or window reappears.

## Recorded Verification

The final closeout produced this automated evidence:

- every Task 1–6 focused SwiftPM selector listed above executed a nonzero test
  count and passed
- the latest focused `swift test --filter GitHub` run passed 198 tests in 29
  suites
- the final Task 7 focused matrix passed 73/73 tests
- `just swiftpm-test`: 2,593 Swift Testing tests in 254 suites passed
- every `.09` focused component/integration selector listed above executed a
  nonzero test count and passed
- `just build-debug-app`: `** BUILD SUCCEEDED **`; the signed output is
  `/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app`
- `swiftlint lint --no-cache --only-rule file_length`: scanned 1,139 files,
  reported 60 warning-level findings and 0 serious violations, and exited zero
- `git diff --check`: passed with no output
- the approved design SHA-256 matched
  `9f6f6b0922fc86e913b4bd5e662630169fbf38bc9eb565e659500ae71e1e8623`
- the task-catalog diff was empty
- remote-helper and forbidden `--show-token`, `--admin`, `--force`, and
  `context.repo_path` scans were empty
- the only `GH_REPO` match is the intentional
  `environment.removeValue(forKey: "GH_REPO")` isolation in
  `GitHubCommandRunner.swift`

All Xcode recipes used the shared ibudo-dev DerivedData path, serial test
execution, and `-enableCodeCoverage NO`.

### Maintained-suite baseline blockers

The required full maintained commands were run, but three unrelated existing
areas prevented a wholly green aggregate. No related code was changed to force
these checks green:

- `just unit-test` stalled for more than eight minutes in
  `SSHProfileEditorValidationTests.testArrayEditorRemovalDoesNotReadElementBindingsDuringMutation`.
  Two process samples showed the same sleeping stack blocked in
  `String(contentsOf:)` at `SSHProfileEditorValidationTests.swift:171` while
  opening the existing local `SSHProfileEditorView.swift`. The exact focused
  selector reproduced the stall and both runs were interrupted.
- the first `just component-test` run executed 1,554 tests with 3 skips and one
  failure: the unrelated Changes-pane session-restore timing test remained
  loading at its 31-second bound. Its focused rerun passed in 2.349 seconds.
  A full retry again executed 1,554 tests with 3 skips and reported five
  failure records across that test, a WebKit release-bound test, and a Tmux
  command-palette refresh test.
- both `just integration-test` attempts completed an aggregate 124 tests with
  2 skips and no ordinary assertion failure, but xcodebuild exited 65 because
  the unrelated `.08` detached numeric-window branch-picker test crashed with
  `SIGSEGV`. Its exact focused selector passed in 0.245 seconds.

The complete `.09` focused matrix, pure-module closeout, signed debug build,
lint, privacy scans, checksum, catalog check, and formatting check remained
green independently of those baseline failures.

## Manual Runtime Verification

Computer Use verification ran against the exact signed bundle in the shared
ibudo-dev DerivedData directory. The final read-only pass confirmed:

- Sync was enabled and completed in approximately eight seconds
- the runtime trace recorded the applied Sync dispatch
- Current Branch and the selected PR list both showed successful empty states
- the Closed filter selected and rendered its independent state
- Create opened a native modal with the intended layout and initial focus
- no Create, Checkout, Close, or Merge mutation was submitted

A subsequent read-only run against the real ememo repository supplied the
exact two-row `gh pr list` output that exposed the optional
`headRepository.url` parser mismatch and confirmed the failed-list `Loading`
projection. After the GUI-safe executable lookup, parser, and projection fixes,
the rebuilt app completed Sync in 8.492 seconds and rendered the ememo rows,
including open pull requests #218 and #211. The final signed-bundle rerun after
all corrections recorded two successful ibudo Sync dispatches in 7.232 and
6.357 seconds, then retargeted to ememo, loaded those same two open rows, and
opened and canceled the native Create Pull Request modal without submitting a
mutation.

This is runtime evidence for composition, dispatch, read-only `gh` behavior,
and modal presentation. Subjective density, wording, keyboard/pointer feel,
long-content readability, failure copy quality, and real mutation/provider
acceptance remain user-owned.

## Post-completion Updates

After the initial completion commit `9f561777`, 30 feature-branch commits through
`7f2ef68c` extended and hardened the workflow before merge:

- pull-request filters now default to Open, retain independent refresh buckets
  and empty results, hide an unavailable current-branch filter, enrich row
  presentation, initialize list state reliably, and revalidate restored
  repository metadata
- Create, Merge, and confirmation flows use SwiftUI forms with deterministic
  sheet presentation, live form state, clearer target details, and reliable
  workflow refresh after presentation and mutation
- merge authority is revalidated against the live target, stale rows retain
  target-bound actions for dispatch-time validation, and applied merge cleanup
  reliably owns switch and local/remote branch deletion ordering
- Create supports modal branch selection, sole-remote selection, published
  remote recovery, retained validation errors, refreshed authority, and
  searchable/default reviewer, assignee, and label metadata
- PR row menus keep Checkout, Close, and Merge first, then expose Open in Browser
  Pane, Open in Default Browser, and Copy URL after a divider. Explicit menu
  destinations override the configured browser default; generic Open retains
  the configured fallback when no destination is supplied

Reviewer assignment remains create-time metadata. Review conversations,
comments, approval workflows, PR files, and check reruns remain outside `.09`.

### Follow-up Verification

The final follow-up verification recorded:

- `IbudoCommands` SwiftPM: 483 tests passed
- `GitHubActionSwiftPMTests`: 10/10 passed
- `RuntimeLaunchBootstrapBrowserTests`: 56/56 passed
- `GitPanelViewTests`: 46/46 passed
- production registry routing and closed-row target authority: 1/1 each passed
- repository-wide file-length lint exited zero with warning-level findings only
- `git diff --check` passed

The broader GitHub component class still encountered the unrelated existing
restoration timing failure and AppKit crash path documented during review. The
changed focused selectors passed independently.

## Tracker Scope

Only `git-changes.09` is marked complete by this record. The task catalog and
all other tracker rows remain unchanged.
