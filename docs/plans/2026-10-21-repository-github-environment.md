# Repository GitHub Environment Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make local GitHub workflows use the repository's configured system-shell environment while preserving global gh login.

**Architecture:** Resolve a fresh macOS session baseline through the system login shell at the worktree root. Carry a workflow-scoped snapshot to existing gh execution, preserve local context for recovery, and retain existing GitHub operation safeguards.

**Tech Stack:** Swift 6, Foundation/Darwin process APIs, Swift Testing, XcodeGen, GitHub CLI.

**Source Spec:** [Repository environments for GitHub](../specs/2026-10-21-repository-github-environment-design.md)

---

## Verified ownership and constraints

- Modify `IbudoServices/GitHub/GitHubCommandRunner.swift`: currently inherits ProcessInfo.environment and selects gh once with fixed path fallbacks.
- Modify GitHub workflow/store entry points: `Ibudo/GitHub/`, `IbudoServices/GitHub/GitHubRepositoryStore.swift`, and `Ibudo/RuntimeComposition/GitHubRuntimePersistenceComposition.swift`. Read queries currently lose the local root and execute at `/`.
- Create resolver/session/capture files under `IbudoServices/Environment/`; names and internal decomposition may adapt to cohesive responsibilities.
- Modify `IbudoCore/GitHub/GitHubMutationContracts.swift` and mutation services for backward-compatible root persistence.
- Test pure contracts, environment capture, command routing, and persistence under existing `SwiftPMTests/*SwiftPMTests/` targets. Package.swift already discovers these directories.
- Test app wiring through existing GitHub component suites where needed.
- Regenerate Xcode project after source additions with `just generate`; project.yml uses directory membership.
- No commits. No app launch that interrupts the user's active instance. No real GitHub mutations in tests.
- Swift/Xcode commands run with unrestricted execution, shared DerivedData, serial Xcode testing, and `-enableCodeCoverage NO`. SwiftPM coverage remains disabled by default.
- Run repository-wide `swiftlint lint --no-cache --only-rule file_length`; do not suppress rules or modify unrelated files to pass.

## Task 1: Environment resolution

**Outcome:** A Sendable resolver produces the complete root-scoped exported environment without inherited terminal contamination.

**Ownership:** New Environment services and focused IbudoServices SwiftPM tests.

**Contract:** Account-derived identity; explicit launchd session baseline; system login shell; zsh/bash/fish directory and prompt hooks; bounded private capture; timeout/cancellation that stops descendants; typed redacted failures. Preserve custom tool/config paths. No credential-file parsing or tool-provider framework.

**Evidence:** `swift test --no-parallel --filter RepositoryEnvironment` proves shell fixtures, custom paths, variable removal, noisy output, unsupported shells, hangs/cancellation, isolation, and baseline provenance. Tests use synthetic secrets only and clean temporary fixtures.

**Replan if:** A supported shell requires persistent terminal emulation or reliable cancellation cannot be achieved with a bounded subprocess.

## Task 2: Workflow-scoped gh execution

**Outcome:** Every existing GitHub read/action has a root and one lazy immutable environment snapshot.

**Ownership:** GitHub command runner and a small workflow context; GitHub app/store entry points and corresponding service/component tests.

**Contract:** Replace rather than merge app environment. Resolve gh via the final PATH. Apply noninteractive controls after resolution. Retain normal gh credential precedence. Rootless unscoped production requests fail closed. Bind context at refresh, presentation validation, mutation, and background-read boundaries. Reuse within a workflow and isolate simultaneous roots. Avoid changing native Git execution.

**Evidence:** `swift test --no-parallel --filter GitHub` plus focused new tests prove one resolution per workflow, concurrent isolation, no-token stored-config delivery, no fallback after capture failure, dynamic executable paths, and context propagation for remote-oriented requests. Run app GitHub composition component tests after generation/build.

**Replan if:** Context must be inferred from global mutable state or a remote host alone.

## Task 3: Recovery, authority, and errors

**Outcome:** Restart reconciliation uses the originating root and failures cannot silently change identity.

**Ownership:** Durable mutation contracts, create/close/merge services, reconciliation composition, GitHub error projection, authority refresh boundaries, and related SwiftPM tests.

**Contract:** Add backward-compatible optional local-root persistence; new production records include it. Legacy records without recoverable root remain unresolved. No secret persistence. Reacquire viewer-sensitive authority on fresh workflows; invalidate stale authority where environment refresh makes old results unsafe. Surface environment failures separately without diagnostic output.

**Evidence:** GitHub durable/reconciliation tests cover encode/decode, retained root, missing legacy root, and denied/failed resolution with no mutation started. Existing confirmation and reconciliation suites continue passing.

**Replan if:** Recovery requires replaying a mutation or guessing a root/account. Never do either.

## Task 4: Review and final validation

Run `just generate`, affected SwiftPM suites, serial GitHub component tests through `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitHubTests`, and a debug app build using shared DerivedData. Run `swiftlint lint --no-cache --only-rule file_length` and `git diff --check`.

Perform a read-only production-resolver smoke check on this repository without printing secrets. Use controlled gh fixtures for global-login/config selection; do not alter the user's auth setup. Explicitly record any real credential-store behavior not exercised.

Request spec and quality review against the source spec. Fix correctness findings and rerun affected checks. Record verified outcomes and remaining limitations in the design/plan or completion note. Leave changes uncommitted.

## Implementation and verification — 2026-10-21

All four tasks are implemented. `RepositoryEnvironmentResolver` supplies the account/session baseline and shell adapters; `GitHubEnvironmentScope` carries one lazy snapshot through each workflow. The runner resolves gh from the captured PATH and replaces the inherited environment. Durable mutations retain their originating root, and merge authority is isolated by local repository. Standalone cleanup and restart reconciliation use the same root policy.

Shell capture uses a bounded private pipe and a dedicated POSIX process session. Cleanup stops and kills session members, including job-control children reparented after shell startup exits. It is not a sandbox for user startup code; deliberately detached daemons can establish their own sessions.

Verified:

- `swift test --no-parallel --filter 'GitHub|RepositoryEnvironment'`: 242 tests passed across four test bundles, including 10 resolver tests.
- `RuntimeLaunchBootstrapGitHubTests`: 47 component tests passed.
- `GitHubRuntimePersistenceCompositionTests`: 10 component tests passed.
- `just build-debug-app`: succeeded; the app was not launched.
- `just generate` and `git diff --check`: passed.
- Repository-wide file-length lint: exit 0, 67 warnings, no errors.
- Production resolver smoke at the real repository root: account home, tool PATH, and root capture passed without printing environment values.
- Actual gh stored-config fallback: isolated synthetic HOME/GH_CONFIG_DIR, no token environment variable, expected synthetic credential recovered. Real authentication files were untouched.
- Spec and quality reviewers reported no remaining blocking findings after fixes.

The initial component run exposed a test double that omitted the newly required originating root; it now matches production persistence. A cache-restoration test also failed once, then passed unchanged in isolation and in the complete rerun. It remains a possible timing flake, not a confirmed environment regression.

Not exercised locally: fish startup/hooks (fish is unavailable), real Keychain-backed gh login, and interactive app acceptance. No commits or real GitHub mutations were made.

### Live IbudoDebug acceptance

On 2026-10-21, launched the built IbudoDebug bundle through LaunchServices with the actual `/Users/asyl/Documents/ibudo` repository open. A presence-only process check confirmed the app itself had no inherited GH_TOKEN, GITHUB_TOKEN, or DIRENV_DIR. The terminal showed the existing directory environment loading GH_TOKEN; no credentials or configuration were changed.

The Git sidebar's Refresh pull requests action completed successfully. Activity recorded `github.refresh_pull_requests.applied` at 16:14:43 WAT. The Open filter returned an authoritative empty list. Selecting Merged performed a fresh load and rendered 30 PRs, including #32, #31, and #30 with their titles and branch identities. This verifies the live read path through repository resolution, authentication, API retrieval, and UI projection. No GitHub mutations were performed. Fish and real Keychain-backed login remain unverified.

### Cross-repository follow-up

Found `.env.auth` in `free-discover`, `note`, `coder-templates/isolated-proxmox-vm`, and `learnings/terraform` without reading credential files. Tested the Coder template and Note repositories through IbudoDebug, plus read-only production-runner probes for Coder, Note, and Free Discover. GitHub operations failed during this follow-up: gh reported `error connecting to api.github.com`, and independent curl checks reported `Could not resolve host: api.github.com`.

A control rerun failed for Ibudo as well. Presence-only checks confirmed Note's resolved environment contained GH_TOKEN and PWD matched the Note root. This verifies environment loading outside Ibudo, but cross-repository GitHub API/UI acceptance remains blocked by DNS and must be retried after connectivity returns. The temporary diagnostic test was removed; it made no GitHub mutations or credential changes.

### Cross-repository retry after connectivity recovery

On 2026-10-21, api.github.com returned HTTP 200 again. Note's pull-request refresh succeeded in IbudoDebug at 16:41:32 WAT, Activity event `3D86AB45-CB0B-4F85-84B1-EF02B34989B3`, with `github.refresh_pull_requests.applied`. The Open list showed an authoritative empty result and Create PR became available. This confirms the live repository-environment path beyond Ibudo.

Read-only probes through the production resolver and command runner confirmed root-matching PWD and GH_TOKEN presence for both Free Discover and the Coder template repository, without printing values. Free Discover passed repository lookup, authentication status, all-state PR listing, and main-ref lookup. Its PR list contained zero entries. Its separate IbudoDebug Git panel reported repository metadata unavailable, including after leaving and re-entering the directory; UI acceptance for Free Discover remains unresolved.

The Coder template repository passed repository lookup, authentication status, and main-ref lookup. PR listing failed with `GraphQL: Resource not accessible by personal access token (repository.pullRequests)`. IbudoDebug also recorded a failed refresh, event `A7255BA5-76CB-4DF9-B19F-1616A7669B58`. Authentication succeeds, but this credential cannot read that repository's pull requests. No token permissions or authentication configuration were changed. The temporary probe was removed; no GitHub mutations were made.

Later directory switching also left Note without Git metadata. At restart, the previously launched IbudoDebug bundle was absent from its DerivedData location. `just build-debug-app` succeeded and restored the bundle. After relaunch, Note's Git context returned and another fresh PR refresh succeeded, Activity event `A80CA1A7-1C76-4268-BF3D-F7A1F027321C`. No application code change was needed for this recovery; the cause of the removed bundle was not investigated.

Free Discover also recovered after rebuilding and relaunching. Its fresh PR refresh succeeded, Activity event `A33CA7B5-9427-46D7-AE5A-7A0C5088A38C`, and the Open list showed an authoritative empty result. This resolves the earlier Free Discover UI acceptance gap. Note and Free Discover both pass the live read path with their existing repository environments. File-length lint exited 0 with 67 warnings and no errors; `git diff --check` passed.

### Global-login acceptance — 2026-10-22

The user confirmed that SSH GitHub support belongs to a separate phase. Remaining local acceptance is a real global gh login without repository tokens.

A temporary read-only probe used the production environment resolver and GitHub command runner at `/Users/asyl/Documents`. The resolved environment contained no nonempty GH_TOKEN, GITHUB_TOKEN, GH_ENTERPRISE_TOKEN, or GITHUB_ENTERPRISE_TOKEN. The gh executable launched successfully, but `gh api --hostname github.com user --jq .login` failed with login-required instructions, not a network error. No usable stored login was demonstrated. The user must complete global gh authentication before this acceptance check can finish. No authentication configuration was changed or credential values printed. The temporary probe was removed.

After the user completed browser authentication, gh reported a configuration write failure. Filesystem inspection confirmed `~/.config/gh/config.yml` is a Home Manager symlink into the read-only Nix store, while `hosts.yml` is writable. No permissions or Home Manager configuration were changed.

The subsequent production-runner check at `/Users/asyl/Documents` confirmed all four token environment variables were absent, gh reported `tokenSource=keyring` with successful authentication, and an authenticated `/user` API request succeeded. For repository acceptance, a disposable shared clone of Note's Git metadata was created without checking out environment files and pointed at Note's existing GitHub remote. The production resolver again confirmed no token environment variables; Keychain authentication, authenticated API access, and repository resolution all passed.

IbudoDebug refreshed that isolated repository's pull-request list successfully at 17:21:41 WAT on 2026-10-22. Activity event `61B4722A-36BB-4A26-A118-2488A01A914A` recorded `github.refresh_pull_requests.applied`; the Open filter showed an authoritative empty list and Create PR became available. This completes real global Keychain-login acceptance without repository tokens. No GitHub mutations were performed. The debug terminal was returned to Ibudo, and the disposable clone and temporary test were removed. SSH support remains deferred. Fish startup/hooks remain untested on this machine.

### Final local review — 2026-10-22

Independent correctness, reuse/API-boundary, and efficiency/process-lifecycle reviews found no actionable issues or shipping blockers. A fresh affected SwiftPM run passed 242 tests. Remaining acceptance limits are fish startup/hooks, which are unavailable locally, and live mutations, which rely on automated service/component coverage. The PR scope remains local repository environments; SSH support and gh bundling are deferred.

The branch was rebased cleanly onto main at `c865389`. Final validation on that base passed: 242 affected SwiftPM tests, 47 RuntimeLaunchBootstrapGitHub component tests, 10 GitHubRuntimePersistenceComposition component tests, and a signed IbudoDebug build. Repository-wide file-length lint exited 0 with 67 warnings and no errors across 1,487 files. Diff whitespace validation passed after removing one extra trailing blank line from the extracted reader-contract file.
