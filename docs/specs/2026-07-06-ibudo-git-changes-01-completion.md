# Ibudo Git Changes 01 Completion Evidence

Date: 2026-07-07

Task: `git-changes.01` Git Service Foundation

Design: `docs/specs/2026-07-06-ibudo-git-changes-01-design.md`

Plan: `docs/plans/2026-07-06-ibudo-git-changes-01.md`

## Completed Scope

- Added the `IbudoServices` target and SwiftPM test target for service-owned
  local Git behavior.
- Added pure `IbudoCore` Git contracts for repository identity, branch and
  working-tree snapshots, changed files, history, stash, cache freshness,
  request identity, operation identity, pending operations, availability, and
  structured errors.
- Added local Git command running and repository resolution for explicit local
  paths and canonical repo roots.
- Added stable parsers for Git status, branch, history, stash, and structured
  failure cases.
- Added a per-repo Git repository store with snapshot ownership, cache
  freshness, refresh generation, stale-result rejection, and last-known-good
  preservation.
- Added a per-repo operation queue foundation for serialized repo mutations,
  pending operation state, completion hooks, and refresh requests.
- Added Git diagnostics and redaction coverage for bounded command summaries,
  structured errors, and stale-result tracing.

## Deferred Scope

- No Git UI or right sidebar.
- No focused repo follow behavior.
- No live Git population of `ActionContextSnapshot.repo`.
- No command dispatch for commit, discard, stage, unstage, stash, branch, fetch,
  pull, push, or PR actions.
- No Changes panes, captured Changes pane restore, diff parser payloads, diff
  renderer, hunk staging, line staging, or file preview routing.
- No filesystem watcher, refresh coalescing, or large-repo hardening.
- No durable SQLite Git or GitHub caches.
- No GitHub, PR, or `gh` integration.
- No remote Git, SSH Git inference, or public `ibudo` CLI behavior.

## Verification Evidence

Core SwiftPM tests:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

Result: passed, with 139 Swift Testing tests in 19 suites. The XCTest wrapper
also printed 0 tests first.

Services SwiftPM tests:

```sh
swift test --filter IbudoServicesSwiftPMTests
```

Result: passed, with 60 Swift Testing tests in 6 suites. The XCTest wrapper
also printed 0 tests first.

Diagnostics SwiftPM tests:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests
```

Result: passed, with 39 Swift Testing tests in 9 suites. The XCTest wrapper
also printed 0 tests first.

Debug app build:

```sh
just build-debug-app
```

Result: succeeded. The recipe ran `xcodegen generate --spec project.yml` and
`xcodebuild build ... -scheme IbudoDebug ... -derivedDataPath
~/Library/Developer/Xcode/DerivedData/ibudo-dev`; output ended
`** BUILD SUCCEEDED **`.

Whitespace check:

```sh
git diff --check
```

Result: passed with no output.

Untracked completion doc whitespace check:

```sh
git diff --no-index --check /dev/null docs/specs/2026-07-06-ibudo-git-changes-01-completion.md
```

Result: passed with no output. The command exited 1 because `--no-index`
compares `/dev/null` with the untracked completion document; empty output is
the relevant whitespace evidence.

## Boundary Audit

`IbudoServices` dependency scan:

```sh
rg -n "import (SwiftUI|AppKit|WebKit|IbudoAppShell|IbudoCommands|IbudoPaneRuntime|IbudoStorage|IbudoTerminalRuntime)" IbudoServices
```

Result: no matches.

Downstream implementation leakage scan:

```sh
rg -n "GitRepositoryStore|GitRepositoryResolver|GitWorkingTreeSnapshot|GitChangedFile" IbudoAppShell IbudoCommands IbudoPaneRuntime IbudoStorage IbudoTerminalRuntime Ibudo --glob '*.swift'
```

Result: no matches.

Broad downstream-scope scan:

```sh
rg -n "gh |GitHub|pull request|PR|DiffRenderer|ChangesPane|file watcher|FSWatcher|ActionContextSnapshot\\.repo" IbudoServices IbudoCore SwiftPMTests/IbudoServicesSwiftPMTests SwiftPMTests/IbudoCoreSwiftPMTests --glob '*.swift'
```

Result: four non-actionable matches:

- `IbudoServices/Git/GitCommandRunner.swift:231` matched `PR` inside the
  intended `GIT_TERMINAL_PROMPT` prompt-disabling Git environment key.
- `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryResolverSwiftPMTests.swift:147`
  matched the same `GIT_TERMINAL_PROMPT` assertion.
- `IbudoCore/Keymaps/KeymapContracts.swift:150` matched the pre-existing
  `ChangesPane` keymap enum string.
- `SwiftPMTests/IbudoCoreSwiftPMTests/KeymapContractSwiftPMTests.swift:16`
  matched the pre-existing `ChangesPane` keymap test string.

Follow-up actionable leakage scan:

```sh
rg -n "gh |GitHub|pull request|\\bPR\\b|DiffRenderer|file watcher|FSWatcher|ActionContextSnapshot\\.repo" IbudoServices IbudoCore SwiftPMTests/IbudoServicesSwiftPMTests SwiftPMTests/IbudoCoreSwiftPMTests --glob '*.swift'
```

Result: no matches.

Interpretation: the boundary checks support that `.01` stayed inside the local
Git service foundation. The broad scan's matches are not downstream Git UI,
GitHub, PR, watcher, diff-renderer, or live action-context population work. The
exact-scan paths showed no implementation diff in the pre-existing
`ChangesPane` keymap files, and `GIT_TERMINAL_PROMPT` is the intended Git
environment key from Task 2.
