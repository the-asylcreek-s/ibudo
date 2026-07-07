# Ibudo Git Changes 01 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Build the local Git service/model foundation for `git-changes.01` without adding Git UI, action handlers, diff rendering, GitHub, watcher refresh, remote Git, or public CLI behavior.

**Architecture:** Put pure Git contracts in `IbudoCore` and create the first real `IbudoServices` target for local Git process execution, parsing, repository resolution, repo-scoped models, refresh identity, cache freshness, and per-repo operation queue state. Keep views, command dispatch, pane runtime, storage, terminal runtime, and GitHub out of this slice; later Git tasks consume the typed service surface.

**Tech Stack:** Swift 6, Foundation `Process`, Git CLI, SwiftPM tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-06-ibudo-git-changes-01-design.md`

---

## Repo Reconciliation

- Verified: the unstaged source spec maps to catalog task `git-changes.01: Git Service Foundation`.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `architecture-contracts.04` and `app-shell.03` complete, and marks `git-changes.01`, `.02`, `.03`, `.04`, `.05`, `.06`, `.07`, `.08`, `.09`, and `hardening.02` not started.
- Verified: the catalog exit criteria for `.01` are repo root resolution for local paths, stable status parsing, per-repo branch/status/history/stash/cache ownership, and structured Git failures.
- Verified: `git-changes.02` owns focused terminal cwd to repo follow behavior; `git-changes.03` owns the Git sidebar; `git-changes.06` owns watcher/coalesced refresh; later Git tasks own diff, stash, branch, GitHub, and large-repo hardening.
- Verified: `Package.swift` currently has products and targets for `IbudoCore`, `IbudoDiagnostics`, `IbudoPaneRuntime`, `IbudoStorage`, `IbudoCommands`, and `IbudoTerminalRuntime`; it has no `IbudoServices` product, target, or test target.
- Verified: `project.yml` currently has Xcode targets for app, debug app, app shell, core, diagnostics, pane runtime, commands, storage, terminal runtime, and Xcode test schemes; it has no `IbudoServices` target.
- Verified: source membership for SwiftPM targets is directory-based in `Package.swift`; project membership for Xcode targets is declared in `project.yml`.
- Verified: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift` already declares `ModuleBoundaryID.services` as a future module; its current service descriptor only allows `IbudoCore`, while this spec allows `IbudoCore`, `IbudoDiagnostics`, and Foundation.
- Verified: `IbudoDiagnostics/ExternalOperationTraceRecorder.swift` already has `.git` and `.github` categories; `IbudoDiagnostics/AsyncServiceTraceRecorder.swift` already records async service spans and stale-result discard events.
- Verified: `IbudoCore/Diagnostics/SensitiveDataRedaction.swift` provides bounded redaction helpers for authorization strings and sensitive key/value pairs.
- Verified: `IbudoCommands/BuiltInActions.swift` currently exposes `git.commit` and `git.discard_selected` only as unavailable runtime descriptors; `.01` must not make those actions operational.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Put pure unit tests under `SwiftPMTests/<TargetName>SwiftPMTests/`; run focused SwiftPM checks with `swift test --filter <TargetName>SwiftPMTests`.
- Use `just build-debug-app` for the app-project build check so XcodeGen and the shared DerivedData path from `justfile` are used.
- Use `-enableCodeCoverage NO` through repo `just` recipes for any Xcode test run needed during implementation.
- Keep reusable build state under `~/Library/Developer/Xcode/DerivedData/ibudo-dev`; do not put reusable build state in `/private/tmp`.
- Temporary Git repositories used by tests must live under unique test-owned temporary directories and be removed by test teardown.
- After adding or changing Xcode target membership in `project.yml`, run `just generate` or a `just` recipe that runs it.

## File / Ownership Map

- Modify: `Package.swift`
  Owns the `IbudoServices` library product, target dependencies, and `IbudoServicesSwiftPMTests` test target.
- Modify: `project.yml`
  Owns the Xcode `IbudoServices` static library target and app/debug-app dependencies needed to prove the new target builds through the project.
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
  Owns the documented `IbudoServices` dependency boundary.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`
  Proves the service boundary allows only the dependencies permitted by this spec.
- Create: `IbudoCore/Git/GitContracts.swift`
  Owns pure Git repository identity, snapshots, branch state, working tree state, changed-file state, history entries, stash entries, cache freshness, request identity, operation identity, operation families, pending operation state, availability, and error contracts.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitContractSwiftPMTests.swift`
  Proves contract stability, status buckets, request identity, operation metadata, and domain error values.
- Create: `IbudoServices/Git/GitCommandRunner.swift`
  Owns local Git command request construction, environment policy, timeout/cancellation behavior, process output bounds, and result capture.
- Create: `IbudoServices/Git/GitRepositoryResolver.swift`
  Owns absolute local path validation, file-to-parent resolution, canonical repo root resolution, and structured unavailable states.
- Create: `IbudoServices/Git/GitParsers.swift`
  Owns parsing for porcelain v2 status/branch records, bounded history records, bounded stash records, and parse-failure classification.
- Create: `IbudoServices/Git/GitErrorClassifier.swift`
  Owns mapping command, path, parse, timeout, cancellation, stale-result, and remote-unavailable failures into stable `IbudoCore` Git errors.
- Create: `IbudoServices/Git/GitRepositoryStore.swift`
  Owns per-repo model identity, last known good snapshot, current snapshot, cache freshness, refresh generation, stale-result rejection, and pending refresh state.
- Create: `IbudoServices/Git/GitOperationQueue.swift`
  Owns per-repo serialized mutation queue abstraction, operation IDs, pending operation state, completion hooks, and targeted refresh requests without binding concrete Git mutations beyond test fakes.
- Create: `IbudoServices/Git/GitDiagnostics.swift`
  Owns Git-specific use of `ExternalOperationTraceRecorder`, `AsyncServiceTraceRecorder`, and `SensitiveDataRedaction`.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryResolverSwiftPMTests.swift`
  Proves local repo root resolution and unavailable cases with real temporary Git repositories.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitParserSwiftPMTests.swift`
  Proves parser coverage for status, branch, history, stash, ignored, conflicted, renamed, deleted, untracked, staged, unstaged, and partially staged records.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`
  Proves refresh identity, stale-result rejection, last-known-good preservation, and cache freshness transitions.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests.swift`
  Proves same-repo serialization, cross-repo concurrency, pending state, completion hooks, and no automatic retry.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitDiagnosticsSwiftPMTests.swift`
  Proves redacted diagnostics, bounded command summaries, structured error classification, and stale-result trace events.

Preferred file names above are ownership boundaries. Split files if the implementation becomes clearer, but keep the same target ownership and dependency direction.

## Explicit Non-Goals

- Do not implement Git right-sidebar UI, focused repo follow mode, or sidebar retargeting from terminal context.
- Do not populate `ActionContextSnapshot.repo` from live Git state.
- Do not make `git.commit`, `git.discard_selected`, or any other Git action operational.
- Do not create Changes panes, captured diff panes, diff parser payloads, diff renderer host, hunk staging, line staging, or file preview routing.
- Do not implement filesystem watching, automatic refresh coalescing, or large-repo performance hardening.
- Do not add durable SQLite Git/GitHub caches or migrations.
- Do not implement `gh`, GitHub PR service, PR actions, remote Git, SSH Git inference, or public `ibudo` CLI commands.
- Do not import SwiftUI, AppKit, WebKit, `IbudoAppShell`, `IbudoCommands`, `IbudoPaneRuntime`, `IbudoStorage`, or `IbudoTerminalRuntime` into `IbudoServices`.
- Do not store full Git command output, patch content, secrets, environment dumps, or unbounded path text in diagnostics.

## Task 1: Target Wiring And Core Git Contracts

**Goal:** `IbudoServices` exists as a real service target, and `IbudoCore` exposes pure Git contracts without any process execution or UI behavior.

**Files / Ownership:**

- Modify: `Package.swift`
- Modify: `project.yml`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Create: `IbudoCore/Git/GitContracts.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`

**Contract Delta:**

- Add an `IbudoServices` SwiftPM product and target depending on `IbudoCore` and `IbudoDiagnostics`.
- Add an `IbudoServicesSwiftPMTests` target depending on `IbudoCore`, `IbudoDiagnostics`, and `IbudoServices`.
- Add an Xcode `IbudoServices` static library target depending on `IbudoCore` and `IbudoDiagnostics`.
- Add `IbudoServices` as an app and debug-app dependency only to prove target compilation through `just build-debug-app`; do not instantiate Git services in runtime bootstrap.
- Update module-boundary descriptors so `IbudoServices` allows `IbudoCore` and `IbudoDiagnostics`, and forbids app shell, commands, storage, pane runtime, terminal runtime, SwiftUI, AppKit, WebKit, SQLite, and libghostty.
- Add pure `IbudoCore` Git contracts for repository identity, snapshots, branch, working tree, changed files, status buckets, history, stash, cache freshness, request identity, operation IDs, operation families, pending operations, availability, and structured error values.
- Preserve existing action descriptors where Git runtime remains unavailable.

**Required Evidence:**

- Before implementation, `swift test --filter IbudoCoreSwiftPMTests/GitContractSwiftPMTests` should fail because the contracts do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
```

- `IbudoServicesSwiftPMTests` may be empty only during this task; it must compile as a real target and receive behavioral tests in later tasks.

**Implementation Guidance:**

- Keep contracts renderer-neutral and service-neutral; no `Process`, URL loading, SwiftUI/AppKit, storage, or command-dispatch types belong in `IbudoCore`.
- Use stable raw-value enums for status buckets, operation families, availability reasons, retry suitability, and error codes.
- Model optional downstream identity fields on refresh requests: workspace ID, workspace tab ID, pane content ID, panel mode, and diff source.
- Keep `RepoActionContext` unchanged in this task; live repo context population is outside `.01`.

**Allowed Freedom:**

- Choose exact type and file splits inside `IbudoCore/Git/` as long as the contract covers every source-spec value family and stays pure.
- Keep the service boundary descriptor in the existing `futureModules` collection if that matches current repo convention; the dependency rules must still reflect the real target.

**Do Not Change:**

- Do not modify Git sidebar, command availability, pane runtime, storage schema, terminal context, local control endpoint, or app runtime bootstrap.

**Replan If:**

- Adding `IbudoServices` to the app/debug-app dependency graph forces runtime initialization or UI changes.
- The module-boundary descriptor model cannot represent `IbudoServices` with diagnostics access without weakening unrelated module rules.

## Task 2: Local Git Command Runner And Repository Resolution

**Goal:** `IbudoServices` can run bounded local Git read commands under explicit repo scope and resolve absolute local paths to canonical repo roots or structured unavailable states.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitCommandRunner.swift`
- Create: `IbudoServices/Git/GitRepositoryResolver.swift`
- Create: `IbudoServices/Git/GitErrorClassifier.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryResolverSwiftPMTests.swift`

**Contract Delta:**

- `GitCommandRequest` carries repo root, arguments, environment overrides, timeout, and request identity.
- The runner executes local Git through `Process` with explicit `git -C <repoRoot>` scope for repo-scoped commands.
- Machine-read commands disable color, pagers, prompts, and external diff behavior through environment and arguments.
- Runner output is bounded before it enters diagnostics or parse input.
- Runner supports cancellation where Swift concurrency and `Process` allow it.
- The resolver accepts absolute local paths only.
- Relative paths are rejected before any process is spawned.
- Missing paths return a structured path error.
- File paths resolve from their parent directory.
- Directory paths resolve from the directory itself.
- Non-repo paths return `not_a_repository` availability, not a thrown programming error.
- Remote-like strings and SSH contexts return `remote_git_unavailable`; they are not parsed as local paths.

Contractual Git command forms for this slice:

```text
git -C <candidate-directory> rev-parse --path-format=absolute --show-toplevel
git -C <repoRoot> status --porcelain=v2 --branch -z --untracked-files=all --ignored=matching
git -C <repoRoot> log --max-count=<bounded-count> --date=iso-strict --format=<record-format>
git -C <repoRoot> stash list --format=<record-format> --max-count=<bounded-count>
```

Adapt argument ordering only if Git requires it; preserve the stable-output families above.

**Required Evidence:**

- Add failing SwiftPM tests before implementation for relative paths, missing paths, non-repo directories, file paths, subdirectories, root paths, and remote-like strings.
- Add real temporary repo tests that initialize a repo, commit once, resolve from root and subdirectory, and assert the canonical repo root is returned.
- Add a runner test proving command environment disables pager/color/prompt behavior without leaking full environment values into diagnostics.
- Passing focused check after implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests/GitRepositoryResolverSwiftPMTests
```

**Implementation Guidance:**

- Inject a process-running seam for command tests that do not need real Git.
- Use real Git only for resolver and end-to-end read behavior that cannot be proven from fixtures.
- Bound stdout and stderr separately; keep raw command output out of domain errors except for redacted/truncated diagnostic summaries.
- Test fixtures may run `git init`, `git config user.name`, `git config user.email`, `git add`, and `git commit` only inside the test-owned temporary repo.

**Allowed Freedom:**

- Use `URL.resolvingSymlinksInPath()` or `FileManager` canonicalization if it preserves the spec requirement that repo models are keyed by canonical local repo root.
- Use a test fake for process timeout/cancellation paths if forcing a real hung process would make tests slow or flaky.

**Do Not Change:**

- Do not use `gh`, libgit2, shell scripts, terminal text, SSH state, or app focus state for resolution.
- Do not create durable cache files or database rows.

**Replan If:**

- The local Git version cannot produce the required stable command output.
- Reliable cancellation or timeout behavior requires a platform abstraction larger than this service boundary.

## Task 3: Stable Git Parsers And Error Classification

**Goal:** `IbudoServices` converts stable Git CLI output into typed branch, working tree, history, stash, and error values.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitParsers.swift`
- Modify: `IbudoServices/Git/GitErrorClassifier.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitParserSwiftPMTests.swift`

**Contract Delta:**

- Parse porcelain v2 branch headers into head, upstream, ahead, behind, and detached-head state.
- Parse porcelain v2 NUL records into staged, unstaged, untracked, conflicted, renamed, deleted, ignored, and partially staged states.
- Preserve paths and old paths without choosing UI labels or layout groups.
- Parse bounded history records into hash, parents, author name, author email, authored timestamp, and subject.
- Parse bounded stash records into ref, index, hash, and subject.
- Classify Git unavailable, path not absolute, path missing, not a repository, repo unavailable, command failed, parse failed, timeout, cancelled, stale result, remote unavailable, and operation busy into stable domain errors.
- Errors carry repo root when known, original path when relevant, operation family, diagnostic code, retry suitability, bounded message, and redacted command summary.

**Required Evidence:**

- Add fixture-based tests for clean status, staged, unstaged, staged plus unstaged for the same path, untracked, deleted, renamed, conflicted, ignored, partially staged, detached head, upstream ahead/behind, no upstream, empty history, and empty stash.
- Add parse-failure tests proving malformed status/history/stash records return `parse_failed` with bounded diagnostics.
- Add real-repo tests proving staged, unstaged, untracked, one commit, and one stash entry produce the same typed states as fixture tests.
- Passing focused check after implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests/GitParserSwiftPMTests
```

**Implementation Guidance:**

- Keep parser code independent of `Process`; parsers accept bytes or strings produced by the runner.
- Prefer small parser functions per Git output family rather than a generic parser abstraction.
- Treat unknown porcelain record types as parse failures unless Git documentation defines them as ignorable metadata.
- Use bounded custom separators for history and stash records; reject records that cannot be split without ambiguity.

**Allowed Freedom:**

- Represent `partiallyStaged` as a derived property or stored value, as long as the service can distinguish a path with both staged and unstaged state.
- Keep ignored files in the snapshot only if the command was asked to include them; default command policy for `.01` includes ignored parsing coverage because the spec requires the bucket.

**Do Not Change:**

- Do not parse human-oriented `git status`, `git log`, or `git stash list` output when stable formats are available.
- Do not create UI strings, section ordering, icons, or action enablement policy in parsers.

**Replan If:**

- Porcelain v2 cannot represent one of the required status buckets without an additional stable command.
- Real Git output differs materially from fixture assumptions.

## Task 4: Repo Store, Refresh Identity, Cache Freshness, And Last Known Good State

**Goal:** `GitRepositoryStore` owns one repo model per canonical repo root and accepts only fresh refresh results for that repo/generation.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitRepositoryStore.swift`
- Modify: `IbudoServices/Git/GitCommandRunner.swift`
- Modify: `IbudoServices/Git/GitParsers.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`

**Contract Delta:**

- Store models are keyed by canonical repo root.
- Each model tracks current snapshot, last known good snapshot, cache freshness, refresh generation, pending refreshes, pending operations, and last structured error where useful.
- Refresh requests carry repo root, request ID, refresh generation, optional operation ID, workspace ID, workspace tab ID, pane content ID, panel mode, and diff source.
- A refresh updates current and last-known-good state only when repo root and refresh generation match the current model.
- Stale refresh results are discarded and traced without mutating model state.
- Failed refreshes preserve the last known good snapshot unless the repo is confirmed unavailable.
- Confirmed unavailable repo state becomes a structured unavailable snapshot.
- The service does not require a workspace or pane identity to refresh a repo.

**Required Evidence:**

- Add tests proving one model per canonical repo root, generation increment on refresh start, stale result discard by generation mismatch, stale result discard by repo mismatch, last-known-good preservation after command failure, and unavailable-state replacement after confirmed repo unavailability.
- Add tests proving optional workspace/pane/panel/diff identity fields survive request construction and completion hooks without being required.
- Add tests proving cache freshness records refresh start, success, failure, stale discard, and last-known-good age.
- Passing focused check after implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests
```

**Implementation Guidance:**

- Prefer an actor or other concurrency-safe owner for mutable repo models.
- Keep refresh orchestration separate from parser functions so parser tests stay pure.
- Use injected clock and ID generators for deterministic freshness and request-identity tests.
- Use `AsyncServiceTraceRecorder.recordStaleResultDiscarded` when rejecting stale results.

**Allowed Freedom:**

- Implement branch/status/history/stash refresh as one combined read or as separate internal reads, provided the public snapshot preserves all required model domains and stale checking applies before state mutation.
- Defer sophisticated coalescing; `git-changes.06` owns watcher/coalesced refresh behavior.

**Do Not Change:**

- Do not wire refreshes to focused terminal changes, sidebar visibility, filesystem watchers, or app lifecycle.
- Do not write cache state to SQLite.

**Replan If:**

- The store cannot reject stale results without redesigning the request identity contract.
- Real command failures make it impossible to distinguish safe last-known-good preservation from confirmed repo unavailability.

## Task 5: Per-Repo Operation Queue Abstraction

**Goal:** The service exposes serialized per-repo mutation queue semantics and pending operation state without implementing concrete stage, unstage, commit, stash, branch, fetch, pull, push, or PR mutations.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitOperationQueue.swift`
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests.swift`

**Contract Delta:**

- Mutations for one repo run serially.
- Mutations for different repos may run concurrently.
- Reads may run concurrently when identity-checked by the refresh model.
- Pending operations expose operation ID, operation family, repo scope, started-at timestamp, request identity, and retry suitability.
- Completion hooks can request targeted refresh of branch, status, history, stash, or cache state.
- Mutations are not auto-retried.
- Structured failures preserve operation family, repo scope, command scope, and retry suitability.
- Test fake operations may stand in for future concrete Git mutations; the service surface must make room for later concrete operations without adding them now.

**Required Evidence:**

- Add tests using injected async fake operations proving same-repo FIFO serialization.
- Add tests proving operations for two repos can overlap.
- Add tests proving pending operation state appears before execution completes and clears after success or failure.
- Add tests proving completion can request targeted refresh domains without running an actual Git mutation.
- Add tests proving failure does not auto-retry and carries operation family, repo scope, command scope, and retry suitability.
- Passing focused check after implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests
```

**Implementation Guidance:**

- Keep operation queue APIs typed around operation families and completion hooks, not concrete command strings.
- Use fake operations in tests to avoid destructive Git mutations.
- If a real process command is needed for a smoke check, restrict it to a test-owned temporary repo and prefer harmless reads.

**Allowed Freedom:**

- Choose an actor, keyed task queue, or serial executor implementation as long as same-repo and cross-repo semantics are observable in tests.

**Do Not Change:**

- Do not expose stage, unstage, discard, commit, branch, stash, fetch, pull, push, or PR operations to `IbudoCommands` or app UI in this task.
- Do not add destructive operations against user repositories.

**Replan If:**

- Queue serialization cannot be proven without binding concrete Git mutations.
- Pending-state ownership overlaps materially with future sidebar UI state.

## Task 6: Git Diagnostics, Redaction, And Trace Evidence

**Goal:** Git service failures and stale refresh discards produce bounded, redacted diagnostic evidence without storing sensitive or oversized command output.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitDiagnostics.swift`
- Modify: `IbudoServices/Git/GitCommandRunner.swift`
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
- Modify: `IbudoServices/Git/GitErrorClassifier.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitDiagnosticsSwiftPMTests.swift`

**Contract Delta:**

- Git command failures can record external operation failures through `ExternalOperationTraceRecorder.OperationCategory.git`.
- Refresh work can record async spans through `AsyncServiceTraceRecorder`.
- Stale result rejection records a stale-result trace event.
- Diagnostic command summaries include command family and repo scope, but not full stdout, full stderr, patch content, secrets, environment dumps, or unbounded paths.
- Sensitive text is passed through existing redaction helpers before being stored in error details or traces.
- Activity events are not invented for `.01` because this task has no user-facing Git operation surface.

**Required Evidence:**

- Add tests proving a failing Git command records `operation.category = git`, a stable diagnostic code, bounded message, and redacted command summary.
- Add tests proving authorization-like text, token-like key/value text, and oversized output are redacted or truncated before entering domain errors and trace attributes.
- Add tests proving stale refresh discard emits `async_service.stale_result_discarded`.
- Passing focused check after implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests/GitDiagnosticsSwiftPMTests
```

**Implementation Guidance:**

- Reuse `SensitiveDataRedaction`; do not create a parallel redaction policy.
- Keep diagnostic adapters small so tests can inject in-memory trace sinks.
- Prefer stable diagnostic codes matching the domain error value unless a more precise command-family code is needed.

**Allowed Freedom:**

- Extend `ExternalOperationTraceRecorder` only if the existing API cannot express bounded command summaries without leaking sensitive detail.

**Do Not Change:**

- Do not write Git diagnostics to SQLite or add Activity panel UI feedback.
- Do not widen diagnostics module dependencies.

**Replan If:**

- Existing diagnostics APIs require broad changes outside `IbudoDiagnostics` and `IbudoServices`.
- Trace evidence cannot be recorded without retaining unsafe raw command output.

## Task 7: Final Build, Boundary Audit, And Completion Evidence

**Goal:** The service foundation is proven by focused tests, project build, source-boundary checks, and completion docs without marking downstream Git tasks complete.

**Files / Ownership:**

- Create: `docs/specs/2026-07-06-ibudo-git-changes-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Discovery: production source paths for excluded downstream work

**Contract Delta:**

- Completion evidence links the design spec, implementation plan, tested behavior, and commands run.
- Completion tracker marks only `git-changes.01` complete after implementation evidence exists.
- Downstream tasks remain not started unless they were already completed independently before this implementation.
- Source-boundary audit confirms `IbudoServices` has only allowed dependencies and no Git UI/action/CLI/GitHub/watcher/diff implementation leaked into `.01`.

**Required Evidence:**

Run and record these completion-critical checks:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-06-ibudo-git-changes-01-completion.md
```

Run these scoped boundary scans and record the result:

```sh
rg -n "import (SwiftUI|AppKit|WebKit|IbudoAppShell|IbudoCommands|IbudoPaneRuntime|IbudoStorage|IbudoTerminalRuntime)" IbudoServices
rg -n "GitRepositoryStore|GitRepositoryResolver|GitWorkingTreeSnapshot|GitChangedFile" IbudoAppShell IbudoCommands IbudoPaneRuntime IbudoStorage IbudoTerminalRuntime Ibudo --glob '*.swift'
rg -n "gh |GitHub|pull request|PR|DiffRenderer|ChangesPane|file watcher|FSWatcher|ActionContextSnapshot\\.repo" IbudoServices IbudoCore SwiftPMTests/IbudoServicesSwiftPMTests SwiftPMTests/IbudoCoreSwiftPMTests --glob '*.swift'
```

Expected scan interpretation:

- The first command must have no matches.
- The second command must have no matches in app/runtime/UI code.
- The third command must have no matches; GitHub, PR, diff renderer, Changes pane, watcher, and live repo context matches require replanning or removal.

**Implementation Guidance:**

- Keep the completion doc factual: summarize implemented files, tests, build result, source-boundary scans, and deferred downstream tasks.
- Interpret `git diff --no-index --check /dev/null <new-file>` by empty output for whitespace success.
- If `just build-debug-app` regenerates `Ibudo.xcodeproj`, inspect the generated project diff and keep only expected target/dependency membership changes.

**Allowed Freedom:**

- If focused SwiftPM tests reveal a slow real-Git fixture, reduce the real-repo matrix to the minimum needed while preserving fixture coverage for parser branches.

**Do Not Change:**

- Do not update completion status for `git-changes.02`, `.03`, `.04`, `.05`, `.06`, `.07`, `.08`, `.09`, or `hardening.02`.
- Do not add a commit, branch, PR, or push unless the user explicitly requests it.

**Replan If:**

- The project build requires app-runtime integration beyond target dependency wiring.
- Boundary scans show implementation touched downstream UI, command dispatch, diff, GitHub, watcher, remote, or CLI behavior.

## Final Verification

Completion requires all acceptance-critical checks below:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-06-ibudo-git-changes-01-completion.md
rg -n "import (SwiftUI|AppKit|WebKit|IbudoAppShell|IbudoCommands|IbudoPaneRuntime|IbudoStorage|IbudoTerminalRuntime)" IbudoServices
rg -n "GitRepositoryStore|GitRepositoryResolver|GitWorkingTreeSnapshot|GitChangedFile" IbudoAppShell IbudoCommands IbudoPaneRuntime IbudoStorage IbudoTerminalRuntime Ibudo --glob '*.swift'
rg -n "gh |GitHub|pull request|PR|DiffRenderer|ChangesPane|file watcher|FSWatcher|ActionContextSnapshot\\.repo" IbudoServices IbudoCore SwiftPMTests/IbudoServicesSwiftPMTests SwiftPMTests/IbudoCoreSwiftPMTests --glob '*.swift'
```

The implementation is complete only when:

- `IbudoServices` exists and compiles through SwiftPM and `just build-debug-app`.
- `IbudoCore` exposes pure Git contracts for repo identity, branch, status, history, stash, cache, request identity, operations, and errors.
- Repo root resolution works for real temporary local repositories and structured non-repo cases.
- Status, branch, history, and stash parsing use stable machine-readable Git output.
- `GitRepositoryStore` owns per-repo branch, status, history, stash, cache freshness, refresh generation, last-known-good state, and pending operation state.
- Refresh identity rejects stale results and preserves last known good state after safe failures.
- Per-repo operation queues serialize same-repo mutations without blocking unrelated repos.
- Git failures produce structured domain errors with redacted diagnostics.
- No Git sidebar UI, Changes pane UI, diff renderer, GitHub PR service, remote Git, watcher refresh, concrete Git action dispatch, or public CLI behavior is implemented.
- The completion doc and task-completion tracker link the design, plan, implementation evidence, and deferred downstream tasks.
