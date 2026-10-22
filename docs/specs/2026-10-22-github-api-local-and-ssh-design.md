# GitHub API operations for local and SSH repositories

## Decision and scope

Use one Swift GitHub service for API queries, decoding, workflow policy, and reconciliation. Execute authenticated HTTP locally for local repositories and through the Go remote helper for SSH repositories. Credentials come from the environment of the repository/worktree root on the machine that owns it.

Implement and verify local parity first. Add SSH only after the local acceptance gate passes. This design changes the execution mechanism in the [repository environment contract](2026-10-21-repository-github-environment-design.md), while preserving its root anchoring, system login shell, session baseline, workflow freshness, and failure behavior.

GitHub operations include repository metadata, PR lists/details/checks, create metadata, PR creation/closure/merge, and remote branch deletion. Working-tree operations continue through native Git, including publication, fetch, checkout, and local branch cleanup. PR checkout becomes API lookup followed by native Git.

No Ibudo OAuth/account system, credential-file parsing, automatic Mac-to-SSH credential forwarding, new Git implementation, or bundled gh distribution is part of this change. Existing global gh login remains supported through a small credential adapter.

## Architecture

```text
GitHub UI and workflow coordinators
                 |
Shared Swift GitHub service
queries, decoding, policy, mutation reconciliation
                 |
Repository-bound authenticated HTTP execution
          /                         \
Local executor                  SSH executor
local environment               authenticated helper channel
local credentials               remote environment and credentials
local HTTP                      remote HTTP
```

The shared service owns REST/GraphQL selection and operation sequencing. The helper owns environment resolution, credential attachment, HTTP execution, and bounded transport results. It must not duplicate PR workflows or parse CLI commands into HTTP requests. Native Git retains its existing local/SSH runners.

The preferred local transport is Foundation. Go uses its HTTP facilities. These are implementation choices subject to the proxy/certificate compatibility gate below. Do not introduce a second local helper process unless evidence shows the local transport cannot meet the contract without substantially greater complexity.

## Repository and workflow identity

- Use `GitRepositoryID`, which includes endpoint and root. GitHub host/owner/name identifies the hosted repository but cannot identify the credential source alone.
- Normalize local roots locally. Resolve and validate remote roots on the remote host; never resolve remote symlinks on the Mac.
- Resolve one immutable environment and credential selection per workflow. Final mutation preflight and dispatch share it. The next workflow resolves afresh, including token removal, rotation, account switch, and changed configuration paths.
- Local execution retains the current account/launchd baseline and system login shell behavior. Terminal-local exports and focused subdirectories remain outside the contract.
- Remote execution uses the remote account's home, identity, and system login shell. Build its session baseline from an allowlist of the authenticated SSH session's configuration, locale, agent, proxy/certificate, and token variables captured before repository activation. Never seed it with the Mac's environment or a previously activated repository snapshot. Establish and test this provenance at helper bootstrap.
- Run supported zsh/bash/fish startup and directory hooks at the bound root. Shell capture remains private, bounded, cancellable, and fail-closed. Unsupported shells produce a clear environment failure.

Remote workflows need an opaque helper-owned context, bound to the repository binding and connection generation. It holds the snapshot in memory, is invalid outside that binding, and expires on completion, cancellation, disconnect, or a bounded idle timeout. Impose a bounded context count. No credentials or captured environments cross the SSH protocol. Reconnection starts a fresh workflow.

## Authentication compatibility

Resolve the API host from repository identity, not ambient `GH_HOST` or `GH_REPO`. Apply GitHub CLI's host-specific environment rules: `GH_TOKEN`, then `GITHUB_TOKEN` for GitHub.com and applicable ghe.com hosts; `GH_ENTERPRISE_TOKEN`, then `GITHUB_ENTERPRISE_TOKEN` for GitHub Enterprise Server. Empty values behave as absent. Validate host classification against the supported CLI behavior with fixtures.

If no applicable environment token exists, invoke `gh auth token --hostname <host>` through the captured PATH and environment. Preserve HOME, GH_CONFIG_DIR, and XDG_CONFIG_HOME so the active global account and its credential store work unchanged. The adapter is noninteractive, time bounded, and captures only the credential output privately. Strip diagnostic/paging controls that could expose it. Never log stdout/stderr, include the token in arguments, persist it, or inspect gh's config/keychain directly.

Environment-token workflows must work when gh is absent. A token-free workflow requires gh on the repository's machine to reuse its stored login. Missing gh, missing login, environment failure, and API rejection have distinct redacted outcomes. An invalid or underprivileged environment token must not fall back to stored login. An SSH repository must not silently fall back to the Mac's login.

Ibudo holds credentials only in workflow memory. API requests attach authentication at the executor, after validating the destination. Native Git keeps its existing authentication behavior. An API token does not automatically configure Git HTTPS or SSH authentication.

## HTTP contract and networking

Use a typed request/result boundary instead of `GitHubCommandRequest` and process exit codes. Exact type names may follow existing conventions. Each request carries:

- Repository/workflow identity and a correlation ID.
- A validated API destination, method, relative path/query, permitted headers, and bounded body.
- Explicit operation semantics, read or mutation. GraphQL POST queries are reads, not mutations merely because they use POST.
- Deadline and response-size limits.

Return HTTP status, allowlisted response metadata needed for pagination/rate limits/correlation, bounded body, and a transport outcome. Distinguish definitely not dispatched, response received, and outcome uncertain. Receiving a response does not by itself prove mutation success. GraphQL errors and partial data require operation-level interpretation.

Use HTTPS with normal certificate and hostname validation. Support GitHub.com and the GitHub Enterprise host forms already accepted by repository resolution, with explicit REST/GraphQL endpoint mapping. Validate pagination and redirect destinations against the bound API origin. Reject cross-origin credential forwarding and HTTPS downgrade. Do not transparently replay mutation bodies on redirects or transport failures.

HTTP sessions must not mutate process-global environment, share authorization headers/cookies between repositories, or persist authenticated responses in an incidental disk cache. Repository-derived network settings belong to the workflow. Carry existing product caches separately and retain stale-data/authority rules.

Before selecting the local transport, establish the settings the current gh path actually honors using synthetic proxy and CA fixtures. Match those settings in local and remote executors, including proxy bypass and custom trust roots. Capturing an environment variable is not proof the HTTP library honors it. Unsupported active settings must produce an explicit error rather than silently bypass the configured proxy or weaken TLS. Do not promise support for variables that gh itself ignores.

Local HTTPS API requests select the first nonempty `HTTPS_PROXY`/`https_proxy` value from the repository snapshot. HTTP CONNECT, TLS-protected HTTPS CONNECT, SOCKS5, and SOCKS5h proxies support URL credentials scoped to that request. `NO_PROXY`/`no_proxy` matches the mapped API destination, including domains, ports, literal IPs, and CIDRs. An active proxy never falls back to a direct connection on failure. TLS uses system trust for both the proxy and GitHub; repository credentials remain inside the GitHub TLS connection. `HTTP_PROXY` and `ALL_PROXY` do not select proxies for HTTPS requests, matching the established gh/Go contract. Do not combine Foundation's legacy proxy dictionary with Network proxy configurations: the empty legacy dictionary prevents the explicit proxy from connecting.

The SSH helper validates the selected proxy separately from Go's environment proxy parser, which silently ignores some malformed URLs. Preserve Go's `NO_PROXY` matching, but return `unsupportedNetworkConfiguration` with `notDispatched` before credential lookup or any connection when an active proxy is invalid. An explicit or built-in loopback bypass may still select a direct connection even when the unused proxy setting is malformed. Never substitute the lower-priority proxy setting after the selected setting fails validation.

Read retries are bounded by the request deadline and respect GitHub rate-limit headers. Retry only operations declared safe reads. Do not retry authentication failures using a different credential. Mutation timeout, cancellation, disconnect, or ambiguous server failure triggers reconciliation instead of automatic replay.

## Operation parity and safety

| Existing behavior | API implementation requirement |
| --- | --- |
| Repository resolution and viewer access | Native Git remote discovery plus explicit metadata/viewer queries; preserve fork/organization/enterprise identity rules |
| PR lists, details, current PR, create metadata | Reuse existing queries and decoders where possible; preserve filters, pagination, empty states, and access errors |
| Checks | Preserve the existing status buckets and distinction between no checks, pending checks, and denied/failed reads |
| Create | Preserve branch publication preflight; record PR creation separately from labels, assignees, and reviewer application |
| Checkout | Resolve head/fork identity with API, then safe fetch/checkout through Git; preserve dirty-tree, branch collision, and stale-head protection |
| Close and merge | Preserve user confirmation, fresh authority, expected-head binding, allowed merge methods, and merge-queue behavior |
| Branch cleanup | Preserve protected/default/current-branch checks and expected identity; native Git owns local cleanup and API owns remote ref deletion |

A PR created successfully remains a known created PR if metadata application fails. Report the incomplete metadata step and refresh actual state. Never retry PR creation to repair metadata. Reconcile ambiguous creation by existing consequence evidence; retain unresolved state when evidence is inconclusive. Verify the existing merge-queue semantics against GitHub's current API before replacing `gh pr merge`; never substitute an ordinary merge when a queue is required.

All mutations retain operation exclusion, confirmation, final preflight, durable uncertainty, and Activity outcomes. Refused preflight dispatches no mutation and leaves repository/GitHub state unchanged. A failed action may have applied; report observed consequences rather than a fabricated rollback. Local checkout must never discard user changes or force-reset to recover.

Durable records need endpoint-aware repository identity before SSH is enabled. Decode existing `localRepositoryRoot` records as local. Rootless legacy records remain unresolved unless existing explicit binding rules establish provenance. Do not serialize transient helper handles or connection receipts. Restart recovery obtains a fresh valid endpoint binding and credentials, observes the outcome, and never replays automatically. A changed or unavailable SSH profile cannot authorize reconciliation against a different host.

Cached viewer/merge authority cannot authorize an action after a workflow or endpoint change. Keep existing display caches stale where useful, reacquire authority, and suppress late results from superseded contexts.

## SSH protocol and rollout

Add a negotiated GitHub HTTP capability to the existing authenticated helper transport. Reuse its correlation, bounded framing, cancellation, and connection-lifecycle patterns. A helper without the capability keeps GitHub unavailable; do not fall back to local HTTP or remote gh operations. Version and regenerate helper artifacts through the existing build/manifest pipeline.

Preserve uncertainty if a request was handed to the channel and the connection fails before the app receives a definitive result. Missing acknowledgement is not proof the mutation never reached GitHub. Cancellation tears down outstanding work and contexts but cannot promise that GitHub cancelled a received mutation.

During local migration, select one implementation per operation. Never shadow-run mutations or automatically fall back from failed API mutations to CLI execution. Remove the production gh operation runner after local parity, retaining only the credential adapter. SSH remains unavailable until its identity, recovery, transport, and acceptance checks pass.

## Acceptance gates

Local completion requires the existing local feature matrix, root-scoped environment behavior, and real token-free global gh login to pass using HTTP. Test at least two actual token-configured repositories, including one outside Ibudo. Verify token workflows with gh absent through an isolated fixture. Do not change the user's authentication/configuration to manufacture a passing result.

SSH completion additionally requires a real managed SSH repository with remote tokens and a token-free remote stored-login case. Verify equal root strings on different endpoints remain isolated, remote network settings are honored, and reconnect/restart cannot replay mutations or reuse stale credentials. Exercise disconnect-before-dispatch and disconnect-after-dispatch deterministically with fixtures.

Both phases need protocol/service tests for read parity, partial mutation success, cancellation, output bounds, redaction, and endpoint safety. Live production-repository checks are read-only. Mutation acceptance uses controlled fixtures or a specifically authorized disposable GitHub repository. Record what was tested live separately from automated coverage.

## Research basis

- [VS Code PR API clients](https://github.com/microsoft/vscode-pull-request-github/blob/8f35cbb6f32faf3912f4a7bc49b0665d97e4d7bf/src/github/credentials.ts#L666-L743) use REST/GraphQL; [PR checkout](https://github.com/microsoft/vscode-pull-request-github/blob/8f35cbb6f32faf3912f4a7bc49b0665d97e4d7bf/src/github/folderRepositoryManager.ts#L2608-L2734) still uses Git.
- [VS Code remote extension architecture](https://code.visualstudio.com/api/advanced-topics/remote-extensions) separates workspace execution and authentication storage. Its [dev-container credential sharing](https://code.visualstudio.com/remote/advancedcontainers/sharing-git-credentials) forwards Git credentials/agents rather than replacing Git with HTTP APIs.
- [GitHub Desktop API client](https://github.com/desktop/desktop/blob/development/app/src/lib/api.ts) and [native Git layer](https://github.com/desktop/desktop/blob/development/app/src/lib/git/core.ts) provide another example of this split.
- [CLI environment contract](https://cli.github.com/manual/gh_help_environment), [stored token retrieval](https://cli.github.com/manual/gh_auth_token), and [REST API practices](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api) define compatibility and network requirements.
