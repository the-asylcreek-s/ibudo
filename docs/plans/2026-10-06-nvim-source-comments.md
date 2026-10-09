# Neovim source comments implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add Ibudo composer comments from local and remote Neovim, using current lines, visual selections, and normal-mode motions.

**Architecture:** Neovim's native `g@` operator determines the selected line range. Capture the named buffer's path and lines before `vim.ui.input`, then submit to the originating Ibudo tab through its authenticated local or remote tool connection. Reuse the existing composer comment model and remote preview identity.

**Tech stack:** Lua, Swift, Go, Neovim, SwiftPM, Xcode.

**Source spec:** User request in this chat, including Neovim comment entry through `vim.ui.input`.

**Neovim references:** [Operator mappings](https://neovim.io/doc/user/map/#:map-operator), [motions and text objects](https://neovim.io/doc/user/motion/), [Lua keymaps](https://neovim.io/doc/user/lua/#vim.keymap.set()). Research exercised the requested motions in installed Neovim 0.12.5.

## Contract

- Normal prefix plus `2j`, `gg`, `G`, `ip`, and counts uses native operator semantics. Visual character, line, and block selections produce the inclusive span of affected lines.
- The plugin installs no keymaps, including `<Plug>` mappings. Expose Lua functions suitable for user-owned expression mappings and `:IbudoComment` with an optional Ex range. README examples use `<leader>ic` for normal/visual operator input and `<leader>icc` for the current line, including native-style counts. Users choose and install their own keys.
- Snapshot path, lines, and submission owner before opening the prompt. Include unsaved edits from named ordinary buffers; reject unnamed and special buffers. Never change source text or write the file.
- Cancelled or whitespace-only input creates no comment. Dot repeat opens a new prompt. Report submission failures and retain the captured request/text for explicit retry, without automatic duplicate mutations after uncertain delivery.
- Success means the app added the comment to the originating tab. Never fall back to local submission from a remote session. Reject stale/mismatched owners and preserve remote host identity even when paths coincide. Local comments require the captured destination and current app boot, but not the global context revision. Popup, cursor, buffer, tab, and source edits after capture leave the original snapshot unchanged.
- Bound payloads and keep the existing 65,536-byte selected-text truncation semantics. Reject oversized comment text with a useful error; preserve input on failure.

## Task 1: Local submission and shared Neovim interaction

**Ownership:** Modify `IbudoCommands/Nvim/`, local-control allowlist/decoding/endpoint, command bootstrap, and `TerminalToolRuntimeCoordinator` comment handling. Create a cohesive Lua comment module under `ibudo.nvim/lua/ibudo/`, wire setup/unload in `init.lua`, update its README. Add focused SwiftPM action tests, hosted runtime tests, and a headless Neovim comment smoke script.

**Behavior:** Add a narrow `tool.nvim.add_comment` action using the existing local source identity validation and trusted-file policy. Append a `ComposerSourceComment` to the resolved source tab, preserving current focus. The shared Lua interaction must accept a transport callback so remote wiring can follow independently. In the first slice remote calls clearly report unavailable.

**Evidence:** Exercise real Neovim operator/visual keys through user-installed README mappings, counts, cancellation, asynchronous prompt capture, source preservation, and error retention. Verify plugin setup/unload never installs or removes keymaps. Run focused Nvim action SwiftPM coverage and hosted local-control/runtime coverage with IbudoDebug. Verify origin-tab targeting and reject malformed/stale requests.

**Constraints:** No changes to user dotfiles, unrelated actions, comment UI, commits, or shipping app installation. Existing command behavior and user mappings remain intact. Use cohesive files when needed for SwiftLint limits.

## Task 2: Remote submission and app acknowledgement

**Ownership:** Modify `remote.lua`, Go `internal/remotetool` and server transport, Swift remote-tool contracts/transport/store/registry, and app coordinator wiring. Add focused Go, SwiftPM, hosted remote runtime, and remote Neovim smoke coverage. Update the README for completed remote support.

**Behavior:** Carry comment submissions over the existing authenticated remote helper route with a distinct non-coalesced message and app acknowledgement. Bind to live registration/session/pane identity, enforce bounded payloads and deadlines, and return rejection or delivery uncertainty accurately. Keep lifecycle sequencing serialized. Reuse Go `RegisterRemoteToolRequest` and Swift's existing incoming remote-tool request validation, replacing its unsupported-method response for this method. Keep the reader free while awaiting the app, and release service/registry locks before callbacks. Do not re-enable raw ingress or add a second connection.

Bound comments to 8,192 UTF-8 bytes and selected text to the model's 65,536-byte capture limit, with a sufficient bounded encoded request size. The wire may carry one additional complete Unicode scalar, up to 65,540 bytes, to preserve the model's truncation flag. Preserve stricter lifecycle message limits. Use stable comment IDs for explicit retry deduplication, reject collisions with different content, and never automatically replay uncertain mutations. A five-second app deadline and slightly longer local helper socket deadline are acceptable. Clear pending waiters on disconnect and handle late acknowledgements through existing abandoned-request tracking.

Create the remote `ComposerSourceComment` with its SSH launch identity and captured target. Register its remote preview binding so existing composer availability/reopen behavior works. Preserve lifecycle snapshots, reconnect behavior, and existing remote commands. Do not retry ambiguous mutations automatically.

**Evidence:** Go checks must cover registration validation, delivery/ack, malformed/oversized requests, stale remote registration generation, unavailable app, and timeout. Swift checks must cover event identity, app result, source binding, origin tab, and same-path local/remote separation. Headless Neovim exercises the shared operator through the remote helper. Run relevant existing transport/bridge regressions and build current helper bundles.

**Replan if:** Existing transport cannot return application acknowledgement without blocking its reader, or source identity cannot be captured through the current preview runtime. Resolve this before adding a new transport architecture.

## Execution and final verification

- Work on `feat/nvim-source-comments`; no commits or PRs.
- Use a fresh named implementation worker per task, followed by spec compliance review and then quality review. Resolve findings before advancing.
- Read `justfile` for shared DerivedData. Run Xcode tests serially with `-enableCodeCoverage NO`, using `just focused-test`. Pure tests belong in SwiftPM. Commands run outside sandbox in this unrestricted session.
- Run `just generate` after adding Swift files; update `project.yml` only where membership requires it.
- Run `swiftlint lint --no-cache --only-rule file_length` repository-wide. Do not suppress errors or edit unrelated tests to clear them.
- Run local and remote Neovim smoke tests, focused SwiftPM and Go suites, IbudoDebug hosted comment tests, and build IbudoDebug with current helper resources.
- Inspect live IbudoDebug local/remote behavior where available. Distinguish real runtime evidence from mocks and manual user acceptance.
- Review the complete uncommitted diff after both task reviews. Remove disposable test artifacts; leave reusable build state in existing stable caches.

## App-observed comment diagnostics

Reuse `local_control.request` and remote-tool operation traces for accepted and
rejected attempts. Acceptance also covers idempotent retry; it does not count new
additions. The local endpoint failure callback covers stale boot, destination,
provider, and action rejection. Remote completion passes through the existing
diagnostic sink after acknowledgement write, including malformed requests and
uncertain write/cancellation/connection-close outcomes. Only failures enter Activity.
Payload text, source paths, and freeform errors are excluded. IDs are bounded;
originating pane/tab context is included when available.

Local socket write failures emit `response_write_failed` with request correlation;
they do not create a second comment Activity event. Undecodable local envelopes
retain generic request traces. Failures wholly inside Neovim when the app is
unreachable cannot be recorded by the app. Do not add replay or a telemetry network.
