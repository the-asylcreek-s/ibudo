# Ibudo Input Send Key Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add a generic `input.send_key` keymap action and v1 terminal-only delivery so bindings such as `cmd-k -> ctrl-l`, `ctrl-k -> up`, and `ctrl-j -> down` deliver true key input to focused local and SSH terminal panes. All non-terminal contexts must report unavailable in this phase.

**Architecture:** Reuse Ibudo's existing keymap, shortcut router, action registry, and dispatcher. Add a separate destination key model for the key to send, an `input.send_key` action descriptor with a required `key` payload, and an app-owned delivery service that only routes to focused terminal-like panes in v1. Terminal runtime adapters perform the actual key delivery. The design must not synthesize app-wide platform events or use paste/clipboard as key input.

**Tech Stack:** Swift 6, Foundation, AppKit, Swift Testing, XCTest, IbudoCore, IbudoCommands, IbudoTerminalRuntime, IbudoAppShell, Ibudo, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-input-send-key-design.md`

---

## Constraints

- Do not commit unless the user explicitly asks.
- V1 delivery is limited to focused `TerminalPane` and `SshPane`.
- Composer/editor, file preview, panels, settings, workspace chrome, command palette, and future non-terminal contexts must return unavailable until they get explicit adapters in later work.
- Keep the action contract generic enough for future contexts without wiring those contexts now.
- Do not use synthetic `NSEvent`, synthetic `CGEvent`, Accessibility, Input Monitoring, or global event posting for this feature.
- Do not use pasteboard, paste actions, or text paste as key delivery.
- Do not add keybinding editor UI, global remaps, recursive remaps, target pane payloads, multi-stroke destination sequences, or generic non-terminal delivery.
- Preserve existing shortcut routing, active context precedence, leader sequence source dispatch, and terminal passthrough for unbound shortcuts.
- Keep `input.send_key` out of root search as a bare command by requiring the `key` payload.
- Add focused tests only. Do not add broad UI or slow hosted tests unless the behavior cannot be covered lower.
- Add pure tests under `SwiftPMTests/<TargetName>SwiftPMTests/`.
- Use existing `just` recipes for Xcode checks and keep `-enableCodeCoverage NO`.
- Update `project.yml` and run `just generate` only if new Xcode target membership requires it.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- `KeymapBinding` already maps `context + shortcut` to `KeymapBindingValue.action(ActionID, payload:)`.
- `KeymapContext` already contains terminal and non-terminal contexts, including `.terminalPane`, `.sshPane`, `.composer`, `.filePreviewPane`, panels, settings, command palette, workspace tab, and workspace.
- `Shortcut` already models physical source shortcuts and should remain the source shortcut type.
- `ShortcutResolution` already validates action IDs and payloads against `ActionRegistry`.
- `ShortcutKeymapEligibility` currently excludes only actions that opt out, so `input.send_key` is eligible by default unless explicitly excluded.
- `ShortcutRouter` already dispatches resolved keymap actions and falls through to terminal passthrough for unclaimed terminal shortcuts.
- `ActionRegistry`, `ActionDescriptor`, and `ActionDispatcher` already support payload validation, availability checks, confirmation, and handler invocation.
- `ActionContextDeriver` and app shell route context already mark SSH panes as terminal-like by including both `.sshPane` and `.terminalPane`.
- `ActionRootSearchSource` skips actions with required payload fields, which fits `input.send_key`.
- `IbudoTerminalRuntime` currently has paste delivery but no key delivery seam.
- The new spec file is untracked until the user asks for a commit.

## File And Ownership Map

- `IbudoCore/Keymaps/InputKeyStroke.swift`
  - New destination key model and parser.
  - Keep separate from `Shortcut` so source chords and sent keys can evolve independently.
- `SwiftPMTests/IbudoCoreSwiftPMTests/InputKeyStrokeSwiftPMTests.swift`
  - Parser, normalization, equality, and invalid-input coverage.
- `IbudoCommands/BuiltInActions.swift`
  - Register `input.send_key` with required string payload `key`.
  - Prefer the existing action category vocabulary unless a new category is already justified locally.
- `IbudoCommands/Input/InputSendKeyActionHandler.swift`
  - New command-layer handler contract that validates payload and delegates to an injected runtime closure.
  - Do not import terminal runtime modules into `IbudoCommands`.
- `SwiftPMTests/IbudoCommandsSwiftPMTests/InputSendKeyActionSwiftPMTests.swift`
  - Descriptor, payload validation, dispatcher behavior, root-search filtering, and unavailable-context behavior with fakes.
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
  - Add terminal key delivery contracts and result/error types.
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
  - Add `sendKey(_:to:)` alongside existing paste operations.
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  - Implement v1 delivery for local and SSH Ghostty-backed terminal panes.
  - Resolve normalized destination keys into terminal hardware-key events and deliver through Ghostty's in-process key API. Return unsupported when no terminal keycode can be resolved.
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
  - Add a fake delivery path for tests.
- `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalKeyDeliverySwiftPMTests.swift`
  - Registry and adapter coverage.
- `Ibudo/RuntimeLaunchBootstrap.swift` and/or `Ibudo/CommandRoutingLaunchBootstrap.swift`
  - Wire the new handler to the app runtime delivery service.
  - Adapt exact placement to the existing command bootstrap ownership.
- `Ibudo/Input/InputKeyDeliveryService.swift`
  - App-owned resolver from action context to terminal runtime call.
  - V1 must require the currently focused pane to be local terminal or SSH terminal.
- Existing Xcode test files near command routing/runtime bootstrap
  - Prefer adding focused cases to existing test files to avoid unnecessary `project.yml` churn.
  - Add new Xcode test files only if existing files are poor ownership matches.

## Task 1 - Baseline And Test Placement

**Goal:** Confirm the current repo shape and choose exact file placement before code changes.

**Files:** No production edits.

**Contract Delta:** None.

**Required Evidence:**
- `git status --short`
- Search output showing no existing `input.send_key`, destination key model, or terminal key delivery seam.
- Short note in the work log naming the exact test files to create or extend.

**Implementation Guidance:**
- Use `rg` for source search.
- Check target membership conventions before adding new Xcode test files.
- If an existing file already owns a behavior, extend it instead of creating a new one.

**Allowed Freedom:**
- Rename proposed files to match local naming conventions.

**Do Not Change:**
- Do not edit source in this task.
- Do not stage or commit anything.

**Replan If:**
- A hidden key delivery API already exists and materially changes the integration point.
- Xcode project membership rules make the proposed test placement invalid.

## Task 2 - Add The Destination Key Model

**Goal:** Introduce a typed destination key representation for keys that actions send.

**Files:**
- `IbudoCore/Keymaps/InputKeyStroke.swift`
- `SwiftPMTests/IbudoCoreSwiftPMTests/InputKeyStrokeSwiftPMTests.swift`
- `Package.swift` only if SwiftPM target membership requires explicit updates.

**Contract Delta:**
- Add `InputKeyStroke` or equivalent.
- Accept normalized single-chord destination keys such as `ctrl-l`, `up`, `down`, `escape`, `tab`, and printable base keys.
- Reject empty values, unknown modifiers, unknown named keys, malformed chords, and multi-stroke sequences.

**Required Evidence:**
- Failing parser tests before implementation where practical.
- Passing focused core tests:
  - `swift test --filter IbudoCoreSwiftPMTests`

**Implementation Guidance:**
- Keep source `Shortcut` and destination `InputKeyStroke` separate.
- Reuse parser ideas from `Shortcut` only where that keeps behavior consistent.
- Normalize aliases conservatively. Avoid accepting ambiguous names that are not needed by the spec.

**Allowed Freedom:**
- Use an enum or small value struct depending on current core style.
- Add a stable string form if it simplifies diagnostics and equality tests.

**Do Not Change:**
- Do not change `Shortcut` semantics.
- Do not add sequence support.

**Replan If:**
- Existing keymap parsing already has a destination-key-ready type that should be reused.

## Task 3 - Register `input.send_key`

**Goal:** Add the action contract without binding it to terminal runtime directly.

**Files:**
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/Input/InputSendKeyActionHandler.swift`
- `SwiftPMTests/IbudoCommandsSwiftPMTests/InputSendKeyActionSwiftPMTests.swift`
- Existing root-search or shortcut resolution tests if ownership fits better.

**Contract Delta:**
- Register canonical action ID `input.send_key`.
- Require payload field `key: string`.
- Validate `key` through the destination key parser before delivery.
- Return unavailable when the injected delivery closure reports no supported context.
- Keep required payload filtering so root search does not expose a bare `input.send_key` row.

**Required Evidence:**
- Descriptor validation rejects missing, non-string, and invalid `key`.
- Dispatcher invokes the injected handler for valid payloads.
- Root-search source excludes the action because the required payload is absent.
- Focused command tests pass:
  - `swift test --filter IbudoCommandsSwiftPMTests`

**Implementation Guidance:**
- Follow existing built-in action descriptor patterns.
- Keep command module dependencies inward-facing. The command layer should know about action contracts, not terminal runtime internals.
- Prefer a small injected protocol or closure over a global service lookup.

**Allowed Freedom:**
- Place tests in existing command test files if they already cover action descriptor and dispatcher behavior.

**Do Not Change:**
- Do not alter keymap eligibility rules unless tests prove this action needs explicit handling.
- Do not add UI command palette affordances.

**Replan If:**
- Existing action registration requires a broader built-in action factory change than a local handler injection.

## Task 4 - Add Terminal Runtime Key Delivery

**Goal:** Provide a terminal runtime seam that can send a key to local and SSH terminal panes.

**Files:**
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalKeyDeliverySwiftPMTests.swift`

**Contract Delta:**
- Add terminal key delivery result values for delivered, unavailable pane, unsupported key, and backend failure.
- Add registry API to deliver an `InputKeyStroke` to a terminal pane handle.
- Local and SSH panes must use the same terminal runtime delivery path.

**Required Evidence:**
- Registry tests prove delivery reaches the adapter for local terminal and SSH terminal handles.
- Unsupported destination keys return unsupported without falling back to paste.
- Terminal runtime tests pass:
  - `swift test --filter IbudoTerminalRuntimeSwiftPMTests`

**Implementation Guidance:**
- Use the shared keymap key-name tables to resolve destination keys into terminal hardware-key events.
- Keep resolver behavior explicit and tested for control chords, printable base keys, arrows, and page keys.
- Make unsupported keys visible through typed results and diagnostics instead of silently dropping them.

**Allowed Freedom:**
- Name protocol/result types to match existing terminal runtime vocabulary.
- Add terminal-only key metadata when Ghostty needs it to match its native key path.

**Do Not Change:**
- Do not modify paste behavior.
- Do not route through pasteboard.
- Do not use synthetic app/global events.
- Do not change SSH command construction or session lifecycle.

**Replan If:**
- Ghostty provides no reliable in-process hardware-key delivery path for the existing terminal handle.

## Task 5 - Wire App Runtime Delivery

**Goal:** Resolve `input.send_key` from the active action context to a terminal runtime call.

**Files:**
- `Ibudo/Input/InputKeyDeliveryService.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Existing runtime bootstrap/component test files.
- `project.yml` only if a new Xcode source/test file needs explicit target membership.

**Contract Delta:**
- Add an app-level delivery service that accepts an action context snapshot and destination key.
- Deliver only when the currently focused pane is a local terminal or SSH terminal.
- Return unavailable for every non-terminal focused context.
- Do not use `lastTerminalLikePane` as a fallback for this action.

**Required Evidence:**
- Focused terminal pane dispatch calls terminal runtime `sendKey`.
- Focused SSH pane dispatch calls the same terminal runtime path.
- Focused composer, file preview, panel, settings, command palette, workspace, and no-focus states return unavailable.
- Focused Xcode/component tests pass through existing `just` recipes.

**Implementation Guidance:**
- Use existing focused pane and pane kind values from `ActionContextSnapshot`.
- Keep app wiring narrow. The action handler should receive one dependency that performs delivery.
- If adding new Xcode files, update `project.yml` and run `just generate` before tests.

**Allowed Freedom:**
- Place the service under the app target path that best matches existing bootstrap services.

**Do Not Change:**
- Do not widen active context derivation.
- Do not add non-terminal adapter placeholders beyond unavailable responses.
- Do not route to the most recent terminal when another context is focused.

**Replan If:**
- Existing action context snapshots cannot identify focused pane kind without changing shared action context contracts.

## Task 6 - Prove Keymap Routing

**Goal:** Confirm physical source shortcuts can remap to destination keys through existing keymap routing.

**Files:**
- Existing `IbudoCommands` shortcut resolution/router tests.
- Existing `IbudoAppShell` command routing tests if needed.
- Default keymap files only if the user asks for default remaps.

**Contract Delta:**
- A binding such as `ctrl-k -> input.send_key {"key":"up"}` dispatches the action instead of terminal passthrough.
- A binding such as `ctrl-j -> input.send_key {"key":"down"}` dispatches the action instead of terminal passthrough.
- Existing `cmd-k -> terminal.clear` remains unchanged unless the user changes their keymap.
- Unbound terminal shortcuts still passthrough.

**Required Evidence:**
- Tests prove keymap action payload survives resolution and dispatch.
- Tests prove unbound terminal keys still fall through to terminal passthrough.
- Focused command/app-shell tests pass.

**Implementation Guidance:**
- Add sample bindings only in tests unless the user explicitly asks for default keymap changes.
- Include at least one terminal context case and one SSH context case.

**Allowed Freedom:**
- Cover leader source dispatch if an existing leader test can be extended cheaply.

**Do Not Change:**
- Do not change default keymap semantics without explicit user request.
- Do not introduce recursive remap behavior.

**Replan If:**
- Existing keymap payload serialization cannot express the required payload without schema migration work.

## Task 7 - Add Diagnostics

**Goal:** Make failures understandable without leaking terminal content.

**Files:**
- Existing diagnostics/logging files near action dispatch and terminal runtime.
- Existing diagnostics tests if present.

**Contract Delta:**
- Emit stable failure reasons for:
  - invalid destination key
  - unsupported context
  - unavailable focused pane
  - unsupported destination key for terminal backend
  - terminal backend delivery failure
- Include normalized destination key and context summary.
- Do not log arbitrary terminal text or pane buffer content.

**Required Evidence:**
- Tests or log assertions cover at least invalid key, unsupported context, and unsupported key.
- Manual inspection confirms diagnostic strings are stable and not content-bearing.

**Implementation Guidance:**
- Prefer existing diagnostics/event mechanisms over a new logging subsystem.
- Keep names compact and action-specific, for example `input_key_context_unavailable`.

**Allowed Freedom:**
- If the repo has no suitable structured diagnostics seam for one layer, rely on typed error propagation there and log at the app boundary.

**Do Not Change:**
- Do not add broad telemetry.
- Do not log raw keymap files or terminal content.

**Replan If:**
- Existing diagnostics architecture requires a separate tracked design decision.

## Task 8 - Final Verification

**Goal:** Verify the feature, scope fence, and docs before handoff.

**Files:** All touched files.

**Contract Delta:** None.

**Required Evidence:**
- `swift test --filter IbudoCoreSwiftPMTests`
- `swift test --filter IbudoCommandsSwiftPMTests`
- `swift test --filter IbudoTerminalRuntimeSwiftPMTests`
- Focused Xcode/component tests through `just focused-test ...` for runtime bootstrap and shortcut routing cases.
- `git diff --check`
- Source scan of production/test paths proving no synthetic event delivery or paste-as-key fallback was added.
- `git status --short`

**Implementation Guidance:**
- Use focused tests while iterating.
- If Xcode test files or target membership changed, run `just build-for-testing` after `just generate`.
- Keep verification commands and notable output in the final implementation report.

**Allowed Freedom:**
- Add one focused integration test if lower-level coverage cannot prove end-to-end dispatch.

**Do Not Change:**
- Do not mark non-terminal contexts implemented.
- Do not claim manual UX acceptance unless the user has actually verified it.

**Replan If:**
- Terminal delivery works in local panes but not SSH panes through the shared runtime path.
- Any verification requires broad unrelated refactors.

## Acceptance Checklist

- `input.send_key` exists as a registered action with required `key` payload.
- Destination keys are parsed and normalized by a typed model separate from source `Shortcut`.
- Keymap bindings can map one physical shortcut to one destination key.
- Focused local terminal panes receive `ctrl-l`, `up`, and `down` as true terminal input.
- Focused SSH terminal panes receive the same keys through the same runtime delivery path.
- Non-terminal contexts return unavailable.
- Root search does not expose `input.send_key` as a bare action.
- Unbound terminal shortcuts still passthrough.
- Existing `terminal.clear` behavior is unchanged.
- No synthetic platform events, global event posting, accessibility event injection, or pasteboard fallback is used.
- Focused core, command, terminal runtime, and app routing tests pass.
