# GitHub API local and SSH implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Migrate local GitHub operations to direct APIs, then enable the same workflows over SSH, preserving repository tokens and global gh login.

**Architecture:** Keep queries, decoding, and workflow policy in one Swift service. Local and SSH HTTP executors attach credentials from repository-bound workflow environments; native Git continues to operate beside the working tree.

**Tech Stack:** Swift 6, Foundation, Go remote helper, native Git, gh for stored-login credential retrieval, Swift Testing, XCTest, XcodeGen.

**Source Spec:** [GitHub API operations for local and SSH repositories](../specs/2026-10-22-github-api-local-and-ssh-design.md)

---

## Execution boundaries

Work on `feat/repository-github-environment`. Complete phase A before phase B. Keep the completed local environment behavior as the baseline. Do not commit, push, merge, or change the PR without an explicit request. Do not modify user auth files or perform live GitHub mutations without authorization for the specific disposable target.

The tasks below describe implementation after design review. This document does not claim any API migration is implemented. New file/type names are preferred shapes and may adapt to existing naming and cohesive ownership. Do not introduce parallel Swift and Go implementations of PR workflows.

## Verified ownership map

| Action | Files/modules | Responsibility |
| --- | --- | --- |
| Modify | `IbudoServices/GitHub/GitHubService.swift`, `GitHubCreateMetadataService.swift`, `GitHubParsers.swift`, `GitHubRepositoryReaders.swift` | Replace gh operations with explicit API requests and domain decoding |
| Modify | `IbudoServices/GitHub/GitHubEnvironmentScope.swift`, `IbudoServices/Environment/` | Preserve local environment resolution; bind workflow context to endpoint/root |
| Create | Cohesive HTTP contract, local executor, and credential adapter files under `IbudoServices/GitHub/`; shared wire/value contracts in `IbudoCore` only where needed | Typed transport and private credential attachment |
| Replace/remove | `IbudoServices/GitHub/GitHubCommandRunner.swift` | Retire gh operation execution after all callers migrate; preserve only needed credential process support |
| Modify | `GitHubCreateService.swift`, `GitHubCheckoutPullRequestService.swift`, `GitHubPullRequestMutationService.swift`, `GitHubMergeCleanupService.swift`, `GitHubMutationReconciliationService.swift` under `IbudoServices/GitHub/` | Preserve preflight, operation exclusion, confirmation, and reconciliation |
| Modify | `IbudoCore/GitHub/GitHubMutationContracts.swift`, `Ibudo/RuntimeComposition/GitHubRuntimePersistenceComposition.swift` | Backward-compatible durable endpoint/root provenance |
| Modify | `Ibudo/GitHub/`, `Ibudo/Git/GitFocusedRepoRuntimeStore+GitHub.swift`, `Ibudo/Git/GitFocusedRepoRuntimeModel+GitHub.swift`, `Ibudo/NativeWorkspaceTabWindowFactory.swift` | Dependency composition, Activity, availability, stale-result isolation |
| Reuse/discover | `IbudoServices/Git/GitRemoteCommandRunner.swift`, `IbudoCore/Git/GitRepositoryIdentity.swift`, existing Git mutation services | Endpoint-bound native Git and connection receipts |
| Modify/create | `RemoteHelpers/ibudo-remote/internal/protocol/`, `internal/server/`, cohesive new environment/HTTP packages | Negotiated capability, workflow contexts, remote credential and HTTP execution |
| Modify/discover | `IbudoTerminalRuntime/SSH/`, `IbudoCore/SSH/SSHRemoteHelperManifestContracts.swift`, `scripts/build-ibudo-remote.sh`, `scripts/verify-ibudo-remote-bundle.sh` | Client transport, bootstrap provenance, artifact compatibility; update hardcoded version/capability expectations together |
| Test | `SwiftPMTests/Ibudo{Core,Services,Storage,Commands,TerminalRuntime}SwiftPMTests/`, relevant `IbudoTests/` suites, helper Go tests | Pure policy/transport tests, composition, lifecycle, persistence |
| Generated/config | `Package.swift`, `project.yml`, generated Xcode project and helper resources/manifests | Add membership only where needed; regenerate through existing recipes |

Current constraints: the runner accepts CLI arguments/results; mutation services construct commands directly. Existing explicit GraphQL queries are reusable. The environment resolver is Darwin-specific. Durable mutations currently store `localRepositoryRoot`. SSH GitHub UI currently returns `remoteUnavailable`. Resolve these at their owning layers rather than hiding them behind a command-to-HTTP interpreter.

## Phase A: Local API parity

### A1. Define transport and credential behavior

**Outcome:** Tested API execution and credential contracts exist without changing production routing.

**Ownership:** New HTTP/credential services and their SwiftPM tests; existing environment scope and process utilities.

**Contract:** Typed read/mutation semantics, bounded request/result data, safe destination handling, and explicit dispatch uncertainty. Reuse one environment per workflow. Select repository token by host or invoke private, noninteractive `gh auth token` through captured PATH/config. Missing gh must not affect token users. No credential fallback after rejection and no secret diagnostics.

**Evidence:** Add focused `GitHub` SwiftPM tests for precedence, empty values, Enterprise hosts, custom configuration paths, gh absence, account isolation, rotation on the next workflow, cancellation, credential command noise/failure, and redaction. Run `swift test --no-parallel --filter 'GitHub|RepositoryEnvironment'`. Use synthetic credentials only.

**Guidance:** Keep credential retrieval separate from HTTP dispatch. An injectable process executor and HTTP transport should support deterministic failure tests. Reuse existing environment capture rather than rewriting shell startup.

**Replan if:** Stored login requires parsing private gh storage or tests reveal the host/credential policy differs from the CLI. Preserve the existing behavior until the mismatch is resolved.

### A2. Implement local networking and migrate reads

**Outcome:** Local metadata, PR lists/detail/checks, head/merge authority, and create metadata use direct HTTP with existing UI behavior.

**Ownership:** Local executor, GitHubService, metadata/readers/parsers, repository store and composition tests.

**Contract:** Reuse existing API queries and normalize responses into existing domain values. Replace remaining CLI projections explicitly. Preserve pagination, filters, check buckets, no-checks state, partial GraphQL error handling, and authentication/permission error distinctions. Protect against late results and stale authority. Safe read retries respect deadlines and rate-limit responses.

**Evidence:** Before selecting Foundation, compare current gh behavior against synthetic proxy, bypass, and CA fixtures. Prove equivalent supported behavior or explicit unsupported-setting failure. Exercise TLS rejection, cross-origin redirect/pagination rejection, response bounds, 401/403/404, rate limiting, and GraphQL partial results through deterministic HTTP fixtures. Run the A1 command plus the two GitHub component suites listed under final verification. A read-only IbudoDebug refresh must display actual PR results through the new executor.

**Guidance:** HTTP fixture coverage must test transport behavior, not only mocked domain results. Avoid process-global proxy settings and persistent authenticated HTTP caches. Preserve current app cache ownership.

**Replan if:** Foundation cannot honor active supported network settings safely, or a query changes the existing permission requirements. Resolve the transport/query decision before migrating mutations.

### A3. Migrate mutations and native Git checkout

**Outcome:** Create, checkout, close, merge, and cleanup retain their safeguards using API plus native Git.

**Ownership:** Mutation/create/checkout/cleanup/reconciliation services, relevant contracts, Activity projection, existing Git runner integration, and SwiftPM mutation suites.

**Contract:** Keep confirmations, final preflight, operation exclusion, and expected-head checks. Preserve merge-queue semantics. PR creation and metadata application have separate outcomes. A known created PR is never recreated because labels/reviewers failed. Fetch/checkout uses native Git without discarding changes. Refusal starts no mutation. After possible dispatch, cancellation or lost response retains uncertainty and triggers observation rather than replay.

**Evidence:** Extend existing create/close/merge/checkout/cleanup/reconciliation suites to cover success, preflight refusal, head movement, dirty tree, branch collision, no dispatch, ambiguous dispatch, partial creation, restart, and metadata failure. Assert the Git/API mutation count, not only error text. Use disposable local Git repositories for checkout/fork/ref behavior, and HTTP fixtures for external writes. Run `swift test --no-parallel --filter GitHub` and both component suites.

**Guidance:** Trace current `gh pr merge` queue behavior against current GitHub API documentation/source before choosing mutation queries. Preserve operation outcomes in Activity without logging credentials, request bodies, or raw authenticated headers. Do not shadow-run or fall back to CLI mutations.

**Replan if:** GitHub lacks an equivalent required merge/expected-head guarantee or reconciliation cannot distinguish existing outcomes. Keep the operation unavailable during development rather than weakening protection.

### A4. Remove CLI operation execution and accept local parity

**Outcome:** Every local GitHub operation uses HTTP, with gh used only for credential retrieval. SSH remains unavailable.

**Ownership:** Old command runner/callers/tests, local composition, debug acceptance, generated membership where needed.

**Evidence:** Complete the local checklist below, including real repository-token and token-free Keychain/global-login checks. Inspect scoped production references with `rg -n 'GitHubCommandRunning|GitHubCommandRequest|GitHubProcessCommandRunner|"gh"' IbudoServices/GitHub Ibudo/GitHub Ibudo/RuntimeComposition`. Every remaining gh execution must be credential retrieval. Keep tests for the environment contract, replacing obsolete CLI-shape assertions with behavior assertions.

**Review:** Request the quality reviewer to inspect auth isolation, network behavior, mutation parity, and test evidence. Fix blocking findings and rerun affected checks before phase B.

**Replan if:** Local live behavior regresses, any operation still depends on CLI execution, or global login needs user reauthentication/configuration changes to work.

## Phase B: SSH API execution

### B1. Make context and recovery endpoint-aware

**Outcome:** Identical root strings on different machines cannot share credentials, authority, workflow state, or recovery provenance.

**Ownership:** GitHub environment/workflow scope, durable contracts, repository store/cache consumers, operation coordination, runtime persistence composition, Core/Services/Storage tests.

**Contract:** Reuse `GitRepositoryID` and established SSH identity/receipt patterns. Decode existing local-root records as local and preserve unresolved rootless records. Store stable endpoint/root identity, not transient context handles. Recovery requires a fresh matching connection binding; changed profiles and missing endpoints remain unresolved. Review cache keys and late-result publication as well as mutation records.

**Evidence:** Round-trip new records and decode existing serialized fixtures. Test same path on two endpoints, two worktrees, profile revision changes, stale connection receipts, restart without endpoint access, and late reads. Assert no mutation replay or local fallback. Run `swift test --no-parallel --filter 'GitHub|GitRemote'` and persistence component tests.

**Replan if:** Existing durable identity cannot safely distinguish a changed remote target. Define a compatible persistence migration before permitting remote actions.

### B2. Implement remote environment and HTTP capability

**Outcome:** The helper can resolve a remote repository workflow and execute bounded authenticated API requests without returning secrets.

**Ownership:** Go protocol/server and new cohesive environment/HTTP packages; Swift SSH transport contracts/client; helper bootstrap and capability negotiation.

**Contract:** Capture the authenticated SSH session baseline before repository activation, then use the remote account's login shell at the validated root. Match local token and gh-login selection. Bind opaque workflow contexts to repository and connection; enforce lifecycle, idle expiry, and count limits. Validate API origin, headers, redirects, body sizes, and deadlines. Keep PR business logic in Swift. Negotiate capability support and fail closed with older helpers.

**Evidence:** `just remote-helper-lint` and `just remote-helper-test` cover baseline provenance, zsh/bash/fish fixtures where installed, token/config isolation, missing gh with a token, global-login adapter behavior, HTTP/proxy/CA compatibility, destination rejection, context mismatch/expiry, cancellation, and disconnect cleanup. Share synthetic request/result fixtures across Swift and Go to prove contract agreement. Add/run focused SSH transport SwiftPM coverage through `swift test --no-parallel --filter 'GitHub|SSHRemoteHelper|GitRemote'`.

**Guidance:** Reuse existing authenticated framing and cancellation patterns, with an additive capability and an appropriate version change if framing is incompatible. Never expose a general authenticated URL proxy. Any environment process diagnostics remain redacted. Test the actual bootstrap path for unwanted inherited repository activation.

**Replan if:** Bootstrap cannot establish baseline provenance, supported shells need persistent terminal emulation, or helper/client compatibility would silently route to a different executor.

### B3. Wire SSH workflows, recovery, and artifacts

**Outcome:** SSH repositories expose the same GitHub actions through shared services and existing remote native Git.

**Ownership:** GitHub app composition, native projection availability, SSH transport lifecycle, remote Git checkout/cleanup adapters, persistence and Activity, helper artifacts/manifests.

**Contract:** Enable GitHub only with valid repository binding and negotiated capability. Final preflight, API dispatch, and native Git target the same endpoint. Connection loss before a definitive result preserves uncertainty even if the app never received a start acknowledgement. Cancellation/reconnect invalidates contexts and late results. No automatic replay, credential forwarding, or local fallback.

**Evidence:** Cross-layer tests interrupt before dispatch, after dispatch, after server application but before reply, and during metadata application. Reconnect/restart must observe or remain unresolved with zero duplicate mutations. Test outdated helper rejection and continued ordinary Git behavior. Run B1/B2 suites and both GitHub component suites. Run `just remote-helper-sync`, `just remote-helper-verify-fresh`, `just generate`, and `just build-debug-app`. Resolve the built app location from the shared Xcode build settings as the existing justfile recipes do, then run `scripts/verify-ibudo-remote-bundle.sh --compare-shipping` with its `Contents/Resources/remote-helpers` directory.

**Replan if:** HTTP and Git cannot share verified repository provenance, or packaging/capability changes regress existing remote Git/filesystem channels.

### B4. Accept SSH parity and review

**Outcome:** Real managed SSH reads work with both remote repository tokens and remote global gh login, and fault tests prove safe mutations/recovery.

**Ownership:** IbudoDebug acceptance, quality review, final evidence record.

**Evidence:** Complete the SSH checklist below. Use one saved managed SSH connection and verify repository identity through its actual helper path. Record unsupported shell/platform or unavailable remote-login scenarios as incomplete acceptance, never as passing fixtures. Request quality review of the full local/SSH contract and remedy blocking findings.

**Replan if:** Real environment behavior differs from fixtures or success requires editing the user's credentials, git config, or repository setup.

## Final verification and acceptance

After source additions, update membership/settings only where needed and run `just generate`. Pure tests belong in SwiftPM and are owned by `Package.swift`. Use Xcode only for runtime/composition/host behavior. Swift/Xcode commands run unrestricted, with shared DerivedData from `justfile`; Xcode tests stay serial with `-enableCodeCoverage NO`. SwiftPM coverage stays disabled. Use `just build-for-testing` then `just test-without-building` for unchanged Xcode reruns.

Required local commands:

```sh
swift test --no-parallel --filter 'GitHub|RepositoryEnvironment'
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitHubTests
just focused-test IbudoComponentTests IbudoComponentTests/GitHubRuntimePersistenceCompositionTests
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
```

Local acceptance checklist:

- All reads and mutations meet the parity table through HTTP/native Git; gh operation execution is gone.
- Two real token-configured repositories, including one outside Ibudo, load PR data in IbudoDebug. A synthetic token workflow works with gh absent.
- An actual token-free root uses the existing global gh login. Custom PATH/config paths, credential precedence, rotation, and invalid-token non-fallback pass controlled tests.
- Proxy/bypass/CA settings, TLS rejection, destination validation, limits, rate limits, cancellation, and redaction pass transport tests.
- Create partial success, merge/head guards, checkout safety, and restart uncertainty pass deterministic tests with no duplicate writes.
- Quality review has no blocking findings; Swift file-length lint exits successfully without rule changes or unrelated edits.

Additional SSH commands:

```sh
swift test --no-parallel --filter 'GitHub|RepositoryEnvironment|SSHRemoteHelper|GitRemote'
just remote-helper-lint
just remote-helper-test
just remote-helper-verify-fresh
```

SSH acceptance checklist:

- A real managed SSH repository loads PR data with its remote repository token and with token-free remote stored login. No Mac credential is forwarded.
- Remote shell/config/tool paths and supported proxy/CA behavior are verified; unsupported cases are explicit failures.
- Equal paths on separate endpoints, concurrent roots, stale receipts, changed profiles, expired contexts, and old helpers cannot cross credentials or authorize actions.
- Disconnect/restart fault tests preserve uncertainty and reconcile without duplicate mutations; late responses cannot update a new context.
- Shared Swift API queries/decoders drive both transports; Go does not duplicate PR workflows.
- Helper manifests/resources match built artifacts, local acceptance remains passing, and quality review has no blockers.

Use only IbudoDebug for app acceptance without interrupting the user's production instance. Keep live production checks read-only. Controlled mutation fixtures must cover both applied and ambiguous outcomes; a live mutation check requires a separately authorized disposable target. Record commands, counts, Activity evidence, and live-test limitations after each phase. Do not leave large temporary build artifacts or modify unrelated tests to satisfy lint.

## Phase A verification record — 2026-10-22

Local implementation replaces GitHub CLI operations with the typed HTTP executor; `gh auth token` remains the stored-login adapter. Native Git checkout retains upstream binding and request-scoped HTTPS authentication, with effective-URL checks and no persisted credentials.

- 255 focused SwiftPM tests passed; 13 checkout tests passed again after preserving fork SSH aliases/user/port.
- 47 runtime GitHub component tests and 10 persistence component tests passed.
- Signed `IbudoDebug` build passed. The fresh build displayed 30 Ibudo PRs with the All filter.
- Read-only production API acceptance passed in `/Users/asyl/Documents/ibudo` and `/Users/asyl/Documents/note` with repository tokens. A temporary Note repository outside those environments passed with no token variables and the user's refreshed global gh login.
- Redirect testing exercised URLProtocol's redirect callback: baseline followed, production refused with zero destination loads. A real self-signed TLS handshake through a loopback CONNECT fixture failed before application bytes were sent.
- Repository-wide file-length lint passed with zero errors. Quality review found no remaining local blockers after fixing Closed-filter parity, mixed-provider discovery, SSH aliases, upstream tracking, and checkout authentication.
- Initial transport limitation (resolved in the proxy follow-up below): active `HTTPS_PROXY`/`https_proxy` failed explicitly. The macOS gh probe honored HTTPS proxy and NO_PROXY settings, while ignoring the tested SSL_CERT_FILE/CURL_CA_BUNDLE/NODE_EXTRA_CA_CERTS variables. Foundation uses system trust and no implicit system proxy; no machine settings were changed.
- No live GitHub writes, user credential/configuration edits, commits, or pushes were performed. Verification logs are in `.build/github-api-*.log`; the local source checkpoint is `.build/github-api-phase-a-snapshot/`.

## Phase B verification record — 2026-10-22

SSH uses the same Swift GitHub services through the existing managed Git channel. Helper 0.3.0 advertises `github.http`, captures the remote account's login-shell environment at the bound repository root, and retains credentials in the helper. Native Git, caches, durable records, operation queues, and recovery carry endpoint/root identity. Reconnect invalidates opaque contexts; uncertain writes are not replayed.

- 368 focused SwiftPM tests passed across GitHub, repository environments, and remote Git. Subsequent targeted gates passed 53 cleanup/queue/create/checkout tests, 9 root-normalization tests, and 170 helper/transport/discovery tests. These gates overlap; counts are not a unique-test total.
- The final Xcode component run passed all 88 tests: runtime GitHub workflows, persistence, repository execution/recovery, and three remote-backend composition tests. The new entry-path test calls `reconcileGitFocusedRepoRuntime` and checks both supported and unsupported helper capabilities.
- All 11 Go packages passed `go test ./...`. Focused GitHub/Git/protocol/server vet and race checks passed. Repository-wide `go vet ./...` remains blocked by the pre-existing unreachable return at `internal/remotetool/actions.go:106`, also present in HEAD; it was not changed.
- `just remote-helper-sync`, `just remote-helper-verify-fresh`, the signed `IbudoDebug` build, and the built-app helper comparison passed. All three shipped platforms were rebuilt. File-length lint exited successfully with 67 warnings and zero errors; `git diff --check` passed.
- Real managed-SSH acceptance used saved profile `coder-adapt-backend`. `/home/coder/projects/gateway` resolved its repository token and displayed the merged PR with the All filter. A temporary token-free remote Git repository pointing at Ibudo displayed 30 PRs using the user's remote global gh login. The helper ran from `/home/coder` with all four GitHub token variables absent in its initial environment. Its `/proc` executable SHA-256 matched the packaged Linux amd64 artifact. Only presence booleans were inspected; credential values were not logged.
- Final local production API checks still passed for Ibudo and Note with repository tokens and for a token-free temporary Note repository with the Mac's global gh login.
- Review fixes covered endpoint queue keys, exact checkout command allowlisting, cleanup fetch destination binding, relative PATH and CA paths, D-Bus session preservation, token-independent host inspection, canonical local-root resolution, and the remaining local-only runtime initialization/refresh gates. The quality reviewer cleared the final code and acceptance evidence.
- Live checks were read-only. Create/merge/close/checkout/cleanup and ambiguous outcomes were verified with controlled fixtures, not writes to the user's GitHub repositories. Bash and zsh environment fixtures ran; fish was unavailable. Real SSH acceptance covered Linux amd64/zsh, not every packaged platform or a corporate proxy/CA deployment. The local active-HTTPS-proxy limitation was subsequently resolved in the follow-up below.
- Temporary local and remote acceptance repositories were removed. IbudoDebug was returned to the real gateway repository. No credentials/configuration were edited, and no commit or push was made. Logs are in `.build/github-api-*.log` and `.build/github-ssh-*.log`.

## Local proxy follow-up — 2026-10-22

All executable verification in this follow-up ran through `ssh mini`, using `~/Library/Caches/ibudo-proxy-verification/source`. No Coder sessions were used. The original executor failed the new repository-proxy regression before implementation.

- Per-request Network proxy configurations now support HTTP, HTTPS, SOCKS5, and SOCKS5h proxy URLs, authentication, and repository-scoped bypass. Malformed active settings fail explicitly. There is no direct fallback after proxy failure and no process-wide proxy or credential mutation.
- Real loopback socket tests cover proxy authentication, concurrent repository isolation, destination binding, and rejection of an untrusted HTTPS proxy before credentials. They exposed an interaction missed by URLProtocol mocks: an empty `connectionProxyDictionary` prevents `proxyConfigurations` from connecting. The executor now sets the legacy empty dictionary only when no explicit proxy configuration exists.
- Live authenticated HTTP, HTTPS, SOCKS5, and SOCKS5h tunnels reached GitHub and returned the expected 401 for a synthetic invalid token. Real bypass reached GitHub without touching the proxy; a rejecting proxy produced transport failure without direct fallback. The HTTPS success fixture trusts only its own certificate on that connection, preserving hostname validation; system/keychain trust was not changed.
- The initial live timeouts were isolated to Python and the Swift test runner on mini while curl reached the same address. After the user accepted the Little Snitch prompts, all live checks passed. No firewall policy was changed by the agent.
- `swift test --skip-update --no-parallel --filter 'GitHub|RepositoryEnvironment|GitRemote'` passed with 292 + 57 + 20 reported tests. The opt-in live tests were then run separately with `IBUDO_GITHUB_PROXY_LIVE=1`; all three test functions passed, including the three HTTP/SOCKS parameter cases.
- The final combined `IBUDO_GITHUB_PROXY_LIVE=1 swift test --skip-update --no-parallel --filter 'GitHubProxy|GitHubHTTP'` run passed all 18 tests in six suites in 4.18 seconds, with no skipped tests. A test-only concurrent teardown hang was traced with a process sample to `Process.waitUntilExit()` and fixed by using the termination handler for fixture cleanup.
- `just generate` and the `IbudoDebug` Xcode build passed using the shared DerivedData path and `CODE_SIGNING_ALLOWED=NO`. Repository-wide `swiftlint lint --no-cache --only-rule file_length` passed with 67 warnings and zero errors.
- The quality reviewer cleared the final proxy implementation and mini evidence with no blocking findings.
- Evidence is retained on mini under `~/Library/Caches/ibudo-proxy-verification/evidence/`: `proxy-red.log`, `proxy-focused.log`, `proxy-live-prompt.log`, `proxy-final.log`, `github-regression.log`, `debug-build.log`, and `file-length.log`. The nine changed source/test/documentation files also passed whitespace checks on mini. Live requests were read-only, used no user tokens, and made no GitHub mutations. No commit or push was made.

## SSH malformed-proxy correction and second audit — 2026-10-22

The completeness audit found that Go's environment proxy parser silently selected DIRECT for `HTTPS_PROXY=http://%`. This was a real remaining omission after the local proxy correction. A new regression against the original helper confirmed that a request reached the controlled origin and returned 200 through a direct connection.

- The helper now strictly parses the selected proxy URL independently, retaining Go's existing `NO_PROXY` matcher. Malformed active settings return the redacted `unsupportedNetworkConfiguration` failure with `notDispatched`, before credential lookup or any dial. Explicit destination bypass and built-in loopback bypass still work when an unused proxy is malformed.
- Regression coverage proves zero dials and zero origin requests for invalid proxies for both read and mutation semantics. It also exercises real HTTP success under explicit bypass, precedence without fallback, supported proxy schemes and credentials, domains, ports, IPv4/IPv6 CIDRs, wildcards, loopback, and validation before missing-login errors.
- All checks ran on mini. `go test -p 1 ./... -count=1` passed all 11 packages. The first default-parallel package run failed the existing tmux registration integration test; that test passed unchanged on an isolated rerun, followed by the passing full serialized run. No tmux code or tests were changed.
- `go test -race ./internal/remotegithub -count=1` and focused `go vet` for remotegithub, remotegit, protocol, and server passed. The earlier documented unrelated repository-wide vet finding is not claimed resolved.
- All three packaged helper platforms were rebuilt with the pinned Go toolchain. `build-ibudo-remote.sh --check` confirmed source freshness. The IbudoDebug build passed on shared DerivedData with signing disabled, and `verify-ibudo-remote-bundle.sh --compare-shipping` confirmed its bundled helpers match shipping artifacts. The executed Darwin helper's self-check digest and `github.http` capability matched the manifest.
- Changed Go files passed formatting and whitespace checks. Evidence is under mini's `~/Library/Caches/ibudo-proxy-verification/evidence/ssh-proxy-*.log`. No Coder sessions, user credentials, real GitHub writes, commits, or pushes were used.
- The quality reviewer re-audited the final implementation and evidence and found no remaining blocking omissions. A separate SSH integration audit confirmed typed error propagation, no retry after validation failure, digest-based helper replacement, and stale-digest handshake rejection. Existing sessions are not hot-upgraded; the rebuilt app must establish a fresh connection. No new live SSH-host acceptance was claimed for this controlled proxy regression.
