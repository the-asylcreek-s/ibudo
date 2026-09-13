# Ibudo terminal-context.06 completion

Date: 2026-09-13

Task: `terminal-context.06`, Remote Tmux And Nvim Context Bridge

Contract: `docs/specs/2026-06-02-ibudo-task-catalog.md`, terminal-context.06;
`docs/architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md`;
`docs/architecture-decisions/34-openssh-owns-interactive-ssh-protocol-behavior.md`

Plan: `docs/plans/2026-09-06-terminal-context-06.md`

## Completion decision

`terminal-context.06` is complete within its remote context and explicit tool-action
scope. The user authorized this closeout following task-specific automated checks,
live IbudoDebug verification against Book, and trace/privacy inspection. This does
not recertify every repository test or complete downstream remote file routing.

ADR 34 supersedes ADR 33's trust-mutation observation requirement. OpenSSH owns
interactive trust and authentication. The bridge invalidates on observable owning
pane, launch identity, helper session, connection and tool generation boundaries;
it does not infer trust changes from terminal output.

## Contract and evidence

| Contract | Evidence |
| --- | --- |
| Private remote ingress and bounded typed helper transport, without forwarding the local app socket | Helper ingress/protocol/remote-tool tests and Swift capability protocol, transport and bridge suites. |
| Session, pane, connection, registration and tool identity enforcement | Registry, bridge, capability state and action tests cover stale identities, replay and cross-owner rejection. |
| Remote precedence: nvim, tmux, trusted SSH shell, requested cwd | Resolver and palette-context tests; live sanitized resolver events show nvim, tmux and SSH sources resolving remotely, never locally. |
| Explicit remote tmux selection and Neovim open actions | Live session/window/pane selection and current/vertical/horizontal Neovim opens; action, response and root-search suites. Remote identities stay on the helper route. |
| Fresh palette rows within the captured connection | Palette held open beyond 15 seconds acquired and dispatched a newly created tmux window without reopening. |
| Lifecycle invalidation and fresh registration | Automated capability/registry/transport tests plus live helper loss, retry, detach/attach, pane closure and fresh-connection verification. |
| Native terminal and tool navigation survive bridge loss | After helper termination, bridge actions disappeared while native Neovim movement and editor input still worked. Directional movement has no bridge capability. |
| No generic action, command or local-resource escalation; bounded diagnostics | Helper allowlist tests, remote action/diagnostic suites and the trace audit below. |

## Live IbudoDebug verification

The rebuilt app contains the production code recorded in `112ba48`. The only subsequent code edit was a test-fixture
synchronization wait; production behavior was unchanged. Computer use exercised an
Ibudo-managed SSH pane through the Book NetBird profile and explicit remote helper
adapters. Shell inspection corroborated remote state and cleanup.

- Selected tmux sessions, windows and panes through the palette and verified the
  selected remote targets.
- Started `ibudo-nvim --clean 1.md 2.md` and verified current-window, vertical-split
  and horizontal-split opens.
- Kept the palette open for more than 15 seconds, created the `tc06-fresh` tmux
  window, and selected its newly appearing row without reopening the palette.
- Terminated the owning helper processes. Remote tool rows disappeared and Retry
  Remote Helper became available. Native Ctrl-W l and Neovim `:echo` still worked.
- Retried the helper and detached/reattached tmux. Tmux registered in the new helper
  session; the old editor's channel remained invalid, as required by generation
  ownership. A fresh SSH connection and `ibudo-nvim` launch reacquired Neovim and
  successfully opened `2.md`.
- Closed the owning pane and observed remote tools clear. After the final editor
  exit, the palette had no remote tool rows and resolver evidence returned to
  trusted `ssh_remote` context.

Book's hostname did not resolve to the intended destination in this environment.
Verification used its known NetBird address and configured key. The test shell used
`TERM=xterm-256color` and the explicit remote adapters; an older local wrapper was
not treated as the remote adapter. These were setup corrections, not production
bridge defects.

No Book project data was edited; its Git tree remained clean. Cleanup removed only
the owned `tc06-closeout` tmux session and preserved preexisting sessions, including
sessions restored by the user's tmux configuration. The named verification SSH
profile is retained for reproduction. The test SSH shell was exited and the
original local pane reselected.

## Trace verification

The final sanitized capture contains 58 bridge records. These include three tmux
selection successes at 48, 64 and 67 ms, and four Neovim open successes at 14, 10,
15 and 36 ms. Configuration start/success, registration/context/snapshot updates,
and invalidations with `transport_lost`, `owning_ended` and `heartbeat_expired` are
present. Timings describe this run, not a latency guarantee.

Bridge records contain only these six permitted attribute keys, where applicable:

- `remote_tool_operation`
- `remote_tool_result`
- `remote_tool_kind`
- `remote_tool_count`
- `remote_tool_duration_ms`
- `diagnostic.code`

The capture excludes hosts, users, paths, sockets, tokens, instance/pane/session
identities, payloads and terminal content. The separately sanitized resolver capture
contains 14,310 events; all 2,108 remote resolver events have remote resolution true
and local resolution false. Outer pane/workspace attributes were removed from this
retained resolver extract. That extract's redaction does not claim the original
outer resolver event has the bridge's six-key schema.

## Automated verification

| Check | Result |
| --- | --- |
| Focused SwiftPM bridge, registry, resolver, action, palette, diagnostics and SSH capability suites | 117 tests in 13 suites passed. |
| Fresh Go helper race suite, `GOTOOLCHAIN=go1.26.5 go test -race -count=1 -v ./...` | Six packages passed: 115 top-level tests and 41 subtests; zero failures or skips. |
| `just remote-helper-verify` | Passed bundle manifest, platform, integrity and permission checks. |
| `just remote-helper-verify-fresh` | All three bundled platform artifacts match source under Go 1.26.5. |
| Repository SwiftLint `file_length` | Exit 0; zero serious findings, 71 warnings. |
| IbudoDebug build and live interaction | Built successfully; task scenarios above verified through computer use. |

An earlier Go new-session adapter test failure did not reproduce in the fresh full
race run. The existing-server adapter and rapid-reattach tests both passed.

The Swift deadline test asserted cancellation before its asynchronous fixture
recorded the callback. Production cancellation is synchronous. Closeout adds
`await io.waitUntilCancelled()` before that assertion, without changing production
code. The unchanged focused test passed 21 diagnostic reruns; after the wait was added,
the complete 117-test focused run passed. No production defect was found during this closeout.

Evidence is under `.build/verification/terminal-context-06-closeout/`, including
`swift-focused-synchronized.log`, `helper-race.log`, `helper-bundle-verify.log`,
`helper-source-fresh.log`, `file-length.log`, `live-traces.ndjson` and
`resolver-events.ndjson`. This ignored local directory is supporting evidence; the
counts, contract and limits above are the durable closeout record.

## Limits and deferrals

The earlier full SwiftPM run passed 2,848 tests against the same production code;
it was not rerun for this closeout. Full Xcode suites were not rerun here. Previously
disclosed unrelated Xcode baseline failures remain open as recorded in
`docs/specs/2026-09-13-ibudo-git-changes-10-completion.md`; this task's completion does
not reclassify them as passing.

Remote Neovim-to-Ibudo file panes, file/diff composer attachments, remote Git/ports,
full tmux output streaming, configuration synchronization, and directional movement
or edge delegation remain outside terminal-context.06. Retry invalidates old tool
channels; an editor bound to the old helper session must establish a fresh valid
registration rather than silently inheriting the replacement channel.
