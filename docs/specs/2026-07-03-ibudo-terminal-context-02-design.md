# Ibudo Terminal Context 02 Design

Date: 2026-07-03

Task: `terminal-context.02: Resolved Terminal Context Snapshot`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, ADR 27, ADR 28, completed terminal metadata,
SSH, file preview, pane, and local-control work answer the product questions.
The remaining choices are implementation placement and provider contracts owned
by `.02`.

This design resolves them as follows:

- Add one resolved terminal-context snapshot contract consumed by panels,
  actions, diagnostics, and local-control context reads.
- Implement a centralized resolver with explicit cwd precedence:
  trusted nvim context, tmux active pane, shell context, then requested cwd.
- Treat SSH as a terminal-like pane with structured remote context, never as a
  local cwd.
- Ship production shell, requested-cwd, and SSH providers in `.02`.
- Add app-internal provider seams for tmux and nvim, but leave actual tmux
  querying and nvim registration to `.03` and `.04`.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal-context.02`
  scope, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `terminal.05`, `terminal-context.01`, `file-preview.02`,
  `command-system.05`, SSH, pane, workspace, and restore work.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Completed `terminal.05`, `file-preview.02`, and `command-system.05` design
  and completion docs.
- `docs/architecture-decisions/05-command-and-action-registry.md` and
  `docs/architecture-decisions/16-right-sidebar-panel-architecture.md`.
- Current code around `TerminalPaneContext`, `SSHTerminalPaneContext`,
  `WorkspaceTabStore`, `ActionContextSnapshot`, `LocalControlTargetResolver`,
  and terminal metadata diagnostics.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}` for terminal cwd
  inheritance, helper/local-control discovery, stale cwd guards, tmux format
  parsing, and title/context provenance.

## Decision

Implement `.02` as a resolver and snapshot contract:

```text
focused or last terminal-like pane
  -> TerminalContextResolver
     -> nvim provider snapshot, when registered by future .04 work
     -> tmux provider snapshot, when supplied by future .03 work
     -> terminal.05 shell metadata
     -> SSH remote context metadata
     -> pane requested cwd fallback
  -> ResolvedTerminalContextSnapshot
  -> ActionContextSnapshot, panel context, diagnostics, and local-control context.current
```

The resolver is the only place that chooses the effective cwd source. Consumers
must not inspect tmux, nvim, shell metadata, or SSH metadata directly when they
need context-aware cwd, capabilities, or unavailable reasons.

For `.02`, tmux and nvim are resolver-capable provider slots with no production
external writer. They are exercised through pure resolver tests and app-internal
provider APIs so `.03` and `.04` can plug in without changing consumers.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Central resolver plus provider snapshots | Selected | Matches ADR 27, keeps precedence falsifiable, and gives downstream panels/actions one contract. |
| Defer resolver until tmux and nvim are implemented | Rejected | Would force `file-preview.03`, Git, Ports, and helpers to keep reading provider-specific cwd data. |
| Put cwd precedence in each panel/action | Rejected | Duplicates precedence rules and makes stale/unavailable provider behavior inconsistent. |
| Treat SSH remote cwd as a local cwd string | Rejected | Contradicts the completed SSH boundary and would misroute local filesystem consumers. |

## Scope

Included:

- Add resolved terminal-context contracts.
- Add provider snapshot contracts for shell, requested cwd, SSH, tmux, and nvim.
- Resolve context for focused and last-focused terminal-like panes.
- Resolve local terminal cwd precedence as nvim, tmux, shell, requested cwd.
- Resolve SSH panes as structured remote context with no local cwd.
- Expose cwd source, tool contexts, capabilities, provider statuses, and
  unavailable reasons.
- Route action-context and panel-context projection through the resolver.
- Include resolved context in `context.current` local-control responses where
  context snapshots are already exposed.
- Add bounded diagnostics showing which provider supplied cwd and why providers
  were skipped.
- Add focused SwiftPM/component coverage for contracts, precedence, degradation,
  projection, and diagnostics.

Excluded:

- Querying tmux, parsing tmux output, tmux palette actions, or tmux navigation.
- nvim plugin registration, nvim RPC, nvim file routing, or nvim buffer actions.
- Helper installation, helper config mutation, or endpoint command families.
- Tool-pane directional navigation across Ibudo, tmux, or nvim.
- Files sidebar/tree, Git repo resolution, Ports scanning, Composer chips, or
  file-preview pane routing beyond using the resolved snapshot where existing
  context reads already happen.
- Remote helper/SFTP context, remote Git, or remote tmux/nvim over SSH.
- Shell prompt parsing, command history capture, scrollback capture, process
  restore, command replay, or terminal mux ownership.
- Persisting resolved snapshots. Restore rebuilds them from pane metadata and
  fresh provider state.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Resolved snapshot, provider snapshot, source, capability, unavailable-reason, and tool-context value types. |
| `IbudoPaneRuntime` | Pure resolver, selected/focused/last-terminal-like snapshot helpers, and store projection through existing pane records. |
| `IbudoCommands` | Extend action-context contracts so existing `localCWD` and `remoteCWD` values come from resolved context, with optional resolved snapshot detail for capable consumers. |
| `IbudoTerminalRuntime` | No ownership change. Continue to publish terminal metadata through `terminal.05` contracts. |
| `Ibudo` | Wire resolver/provider store into runtime bootstrap, `WorkspaceTabActionContextProjection`, `LocalControlTargetResolver`, local-control `context.current`, and app-shell context projection. |
| `IbudoDiagnostics` | Reuse runtime traces and redaction for provider selection, skip reasons, and stale/unavailable diagnostics. |

No new SwiftPM target is required for `.02`. If implementation shows provider
contracts make `IbudoCore` or `IbudoPaneRuntime` incoherent, split later with a
named reason in the implementation plan.

## Snapshot Contract

`ResolvedTerminalContextSnapshot` should carry:

| Field | Meaning |
| --- | --- |
| `workspaceID` | Owning workspace when known. |
| `workspaceTabID` | Owning workspace tab. |
| `paneContentID` | Terminal-like pane that supplied the context. |
| `paneKind` | `.terminal` or `.sshTerminal`. |
| `resolvedAt` | Resolver time for diagnostics and stale reasoning. |
| `localCWD` | Effective local cwd for local terminal panes, if available. |
| `remoteCWD` | Structured remote cwd for SSH panes, if available. |
| `cwdSource` | Provider that supplied the effective cwd. |
| `providerStatuses` | Bounded status for each considered provider. |
| `toolContexts` | Structured tmux, nvim, shell, and SSH context summaries. |
| `capabilities` | Descriptive capabilities exposed by current provider state. |
| `unavailableReasons` | Stable reasons explaining missing or degraded context. |

`cwdSource` should distinguish:

- `nvim_plugin`
- `tmux_active_pane`
- `shell_reported`
- `ssh_remote`
- `requested`
- `none`

Capabilities are descriptive facts for availability and diagnostics. They do not
bypass action descriptors, dispatcher validation, confirmation policy, or local
control allowlists.

Provider statuses should be stable enough for tests and diagnostics:

- `available`
- `unavailable`
- `stale`
- `invalid`
- `not_registered`
- `not_applicable`

Provider details must not include raw terminal output, command history, file
contents, unbounded environment, tokens, or raw helper payloads.

## Provider Model

Providers produce bounded snapshots. They do not mutate panes directly.

Required provider kinds:

| Provider | `.02` production behavior | Later owner |
| --- | --- | --- |
| `nvim` | Provider slot exists, but no external writer is exposed. Resolver can consume a trusted local cwd from tests/internal APIs. | `terminal-context.04` |
| `tmux` | Provider slot exists, but no tmux command execution occurs. Resolver can consume a local active-pane cwd from tests/internal APIs. | `terminal-context.03` |
| `shell` | Reads accepted `reportedCWD` from `TerminalPaneContext`. | `.02` through `terminal.05` data |
| `ssh` | Reads `SSHTerminalPaneContext.effectiveRemoteCWD` and remote capability state. | `.02` through completed SSH contracts |
| `requested` | Reads `TerminalPaneContext.requestedCWD`. | `.02` |

Provider snapshot rules:

- Local cwd candidates must be absolute local paths.
- Invalid cwd candidates are skipped and recorded as unavailable or invalid.
- A stale higher-precedence provider must not block lower-precedence fallback.
- A provider may contribute tool context or capabilities even when it has no
  cwd candidate.
- tmux and nvim provider snapshots are scoped to the owning terminal-like pane.
- Local tmux/nvim cwd is accepted only for local terminal panes in `.02`.
- SSH panes expose remote context through `remoteCWD`; they never populate
  `localCWD`.

## Resolution Rules

For local terminal panes:

1. Use trusted nvim provider cwd when fresh and valid.
2. Otherwise use tmux active-pane cwd when fresh and valid.
3. Otherwise use shell reported cwd when accepted by terminal metadata policy.
4. Otherwise use requested cwd.
5. Otherwise return `cwdSource = none` with an unavailable reason.

For SSH terminal panes:

1. Use `SSHTerminalPaneContext.effectiveRemoteCWD` when present.
2. Otherwise return no cwd with `remote_cwd_unavailable`.
3. Never project SSH remote cwd into `localCWD`.

Focus rules:

- Context-sensitive panels resolve from the last focused terminal-like pane.
- Focused terminal-like panes also expose their resolved snapshot as focused
  pane context.
- Non-terminal focus does not retarget cwd-dependent panels.
- Captured panes, including file preview panes, keep their captured context and
  do not follow later terminal focus changes.

Freshness rules:

- Shell and requested-cwd providers are valid while the pane exists.
- External tool providers carry a provider generation and freshness status.
- Provider writes, pane focus changes, pane removal, and relevant pane context
  mutations must invalidate action/panel context projection.
- Local-control freshness should reuse the completed app boot and context
  generation model where possible instead of inventing a second public token.

## Consumer Routing

Existing `ActionContextSnapshot` should stay source compatible, but its
terminal-like cwd fields should be resolver-derived.

Required projection changes:

- `WorkspaceTabActionContextProjection` must not build terminal-like cwd from
  `terminalContext.effectiveCWD` or `sshTerminalContext.effectiveRemoteCWD`
  directly.
- `LocalControlTargetResolver` must not rebuild focused or last-terminal-like cwd
  from pane records after target resolution.
- `PaneActionContext.localCWD` for focused local terminal panes comes from
  `ResolvedTerminalContextSnapshot.localCWD`.
- `PaneActionContext.remoteCWD` for focused SSH panes comes from
  `ResolvedTerminalContextSnapshot.remoteCWD.path`.
- `TerminalLikeActionContext.localCWD` and `remoteCWD` come from the last
  terminal-like resolved snapshot.
- A resolved snapshot detail is available to capable panel/action consumers.
- `file_preview.choose_local_file` keeps using the last terminal-like local cwd,
  but now receives it through the resolver.
- `context.current` returns resolved cwd source and unavailable reasons for the
  addressed or selected terminal-like context.

Consumers must not reach into:

- `terminalContext.reportedCWD`
- `terminalContext.requestedCWD`
- `sshTerminalContext.effectiveRemoteCWD`
- tmux provider fields
- nvim provider fields

unless they are implementing the resolver, a provider, or provider diagnostics.

`TerminalLaunchCWDResolver` remains launch-time validation only. It is not the
runtime provider resolver and should not become a consumer-facing context source.

## Diagnostics

Runtime traces should include low-volume events:

```text
terminal.context.resolved
terminal.context.provider_selected
terminal.context.provider_skipped
terminal.context.provider_stale
terminal.context.provider_invalid
```

Trace attributes may include:

- workspace ID
- workspace tab ID
- pane content ID
- pane kind
- cwd source
- provider kind
- provider status
- diagnostic code
- whether local or remote cwd was resolved
- bounded capability names

Trace attributes must not include:

- raw terminal buffers
- command text or command output
- file contents
- raw helper payloads
- unbounded environment
- credentials or secret-like values

Diagnostic views can show provider-specific details, but normal panels and
actions should consume the resolved snapshot only.

## Testing

Use the cheapest reliable layer.

SwiftPM coverage:

- Snapshot and provider contracts encode/decode with stable defaults.
- Resolver chooses nvim over tmux over shell over requested cwd.
- Resolver skips stale, unavailable, and invalid higher-precedence providers.
- Shell provider uses `reportedCWD`, not `requestedCWD`, when reported cwd is
  available.
- Requested provider is only the local fallback.
- SSH provider returns structured remote cwd and nil local cwd.
- tmux/nvim provider slots can contribute context and capabilities without
  production helper implementation.
- Unavailable reasons are stable and bounded.

Component/app-runtime coverage:

- `ActionContextSnapshot` focused pane and last-terminal-like cwd values are
  resolver-derived.
- Non-terminal focus does not retarget last-terminal-like resolved context.
- File preview chooser initial directory uses the resolver-derived last local
  terminal cwd and falls back to the default cwd.
- Local-control `context.current` includes resolved cwd source and unavailable
  reasons for terminal-like contexts.
- Provider/context mutations invalidate command palette and local-control
  freshness through the existing generation model.
- Diagnostics record provider selection and skip reasons without raw terminal
  output or file contents.

Runtime/manual acceptance:

- In a running app, change a local terminal cwd and verify diagnostics show
  `cwdSource = shell_reported`.
- Open context from a terminal without reported cwd and verify requested cwd is
  the fallback.
- Focus an SSH pane and verify local cwd consumers see no local path while
  diagnostics show remote context as remote.
- Focus a file preview pane after a terminal and verify cwd-dependent context
  still follows the last terminal-like pane, not the preview pane.

Run focused SwiftPM tests first. Use Xcode/component tests only for app-runtime
projection, local-control, and context invalidation paths touched by the
implementation, through the repo `just` recipes with code coverage disabled.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Resolved snapshots include effective cwd, cwd source, tool contexts, capabilities, and unavailable reasons. | `ResolvedTerminalContextSnapshot` carries local/remote cwd, `cwdSource`, provider statuses, tool contexts, capabilities, and unavailable reasons. |
| Cwd precedence is nvim plugin context, tmux active pane, shell context, then requested cwd. | Resolver owns that exact local-terminal order and tests stale/invalid fallback. |
| Context-aware panels read the resolved snapshot instead of provider-specific details. | Action and panel context projection route through the resolver; consumers are barred from direct provider reads. |
| Unavailable or stale provider data degrades without breaking terminal usage. | Provider statuses are explicit; stale/invalid providers are skipped and lower-precedence providers can supply cwd. |
| Diagnostics can show which provider supplied the current cwd. | `terminal.context.provider_selected` and resolved snapshots expose cwd source and skip reasons. |

## Completion Evidence

`terminal-context.02` is complete when implementation evidence shows:

```text
ResolvedTerminalContextSnapshot contracts exist and are covered by focused tests.
The resolver produces local terminal snapshots with nvim, tmux, shell, requested precedence.
The resolver produces SSH snapshots with structured remote cwd and no local cwd.
Shell and requested-cwd providers work from completed terminal metadata contracts.
tmux and nvim provider slots exist without implementing .03 or .04 behavior.
ActionContextSnapshot and panel context read resolver-derived terminal-like cwd.
Local-control context.current exposes resolved cwd source and unavailable reasons.
Stale, unavailable, and invalid provider data degrades to lower-precedence providers.
Diagnostics show provider selection and skip reasons without raw terminal data.
Focused SwiftPM and relevant component/app-runtime checks pass.
The implementation plan and completion evidence link back to this design.
The completion tracker links the design, plan, and completion evidence.
```
