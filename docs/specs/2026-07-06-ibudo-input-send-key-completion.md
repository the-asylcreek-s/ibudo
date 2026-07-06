# Ibudo Input Send Key Completion Evidence

Date: 2026-07-06

Task: `input.send_key` Generic Input Key Remap Delivery

Design: `docs/specs/2026-07-06-ibudo-input-send-key-design.md`

Plan: `docs/plans/2026-07-06-ibudo-input-send-key.md`

## Completed Scope

- Added `InputKeyStroke` as a typed destination-key model separate from source
  `Shortcut` routing.
- Added parsing and normalization for single-chord destination keys, including
  named keys, printable keys, and modifier chords such as `ctrl-l`.
- Registered the generic `input.send_key` action with required `key` payload
  validation.
- Kept `input.send_key` hidden from root search as a bare command because the
  action requires payload.
- Added a command-layer `InputSendKeyActionHandler` that validates payload and
  delegates to an injected delivery closure without importing terminal runtime
  modules into `IbudoCommands`.
- Added app-owned `InputKeyDeliveryService` resolution from
  `ActionContextSnapshot` to the currently focused local terminal or SSH
  terminal pane.
- Preserved v1 unavailable behavior for non-terminal contexts, including
  composer, file preview, panels, settings, command palette, workspace, and
  no-focus states.
- Added terminal runtime key-delivery contracts, registry forwarding, headless
  test delivery records, and typed unavailable, unsupported-key, and failure
  results.
- Added Ghostty-backed terminal delivery through the runtime hardware-key path
  instead of paste, pasteboard, synthetic `NSEvent`, synthetic `CGEvent`,
  Accessibility, Input Monitoring, or global event posting.
- Added public Ghostty terminal hardware-key delivery so arrows and page keys
  can use Ghostty key-event handling instead of fixed escape-byte fallbacks.
- Preserved existing terminal passthrough behavior for unbound source
  shortcuts and existing `terminal.clear` behavior.
- Added focused SwiftPM, component, and vendor tests for parser, action,
  keymap routing, terminal registry, app runtime routing, and Ghostty key
  routing behavior.

## Implemented Files

- `IbudoCore/Keymaps/InputKeyStroke.swift`
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/Input/InputSendKeyActionHandler.swift`
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- `Ibudo/Input/InputKeyDeliveryService.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `vendor/libghostty-spm/Sources/GhosttyTerminal/Platform/AppKit/AppTerminalView+PublicInput.swift`
- `vendor/libghostty-spm/Sources/GhosttyTerminal/Platform/Shared/TerminalHardwareKeyRouter.swift`
- Focused SwiftPM and vendor tests under `SwiftPMTests/` and
  `vendor/libghostty-spm/Tests/`.

## Verification Commands

Destination key parser and command routing:

```sh
swift test --filter InputKeyStrokeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
```

Results recorded during implementation and review:

- `swift test --filter InputKeyStrokeSwiftPMTests`: 4 tests passed with 0
  failures.
- `swift test --filter IbudoCommandsSwiftPMTests`: 314 tests passed with 0
  failures.
- Focused command tests covered descriptor registration, payload validation,
  root-search filtering, keymap payload routing, and terminal passthrough for
  unbound keys.

Terminal key delivery:

```sh
swift test --filter TerminalKeyDeliverySwiftPMTests
swift test --filter TerminalHardwareKeyRouterTests
```

Results recorded during implementation and final review:

- `swift test --filter TerminalKeyDeliverySwiftPMTests`: 7 tests passed with 0
  failures.
- `swift test --filter TerminalHardwareKeyRouterTests`: 23 tests passed with 0
  failures.
- Coverage proves registry delivery to local and SSH terminal handles,
  unsupported-key reporting, no paste fallback, and public AppKit hardware-key
  routing through Ghostty key events for in-memory backends.

App runtime routing:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
```

Result recorded during final review: 113 tests passed with 0 failures and
`** TEST SUCCEEDED **`.

Diff hygiene:

```sh
git diff --check
```

Result recorded during final review: clean, with no whitespace diagnostics.

The final review also ran a no-index whitespace check over untracked files, and
that check produced no diagnostics.

## Review Evidence

Five blind reviewer subagents reviewed the implementation against the design
and plan.

First pass: all five reviewers identified the same shipping blocker. Public
terminal hardware-key delivery could still fall back to fixed `.data` byte
sequences for in-memory/SSH-style panes.

Fix pass: an implementer changed public hardware-key delivery to use Ghostty
key events and return `false` for the `.data` branch, preserving the normal UI
direct-input fallback separately.

Second pass: five fresh blind reviewers reviewed the full implementation and
all returned `ACTIONABLE_FINDINGS: NONE`.

## User-Owned Acceptance

Manual UI verification was performed by the user on 2026-07-06.

Recorded user results:

- `cmd-k -> input.send_key {"key":"ctrl-l"}` worked correctly in both local
  and SSH terminal panes.
- `cmd-k -> input.send_key {"key":"ctrl-a"}` worked correctly in both local
  and SSH terminal panes.
- `ctrl-k -> input.send_key {"key":"up"}` worked correctly.
- `ctrl-j -> input.send_key {"key":"down"}` worked correctly.

This completion evidence does not claim UI verification beyond those
user-reported checks.

## Tracker Status

`docs/specs/2026-06-02-ibudo-task-catalog.md` and
`docs/specs/2026-06-02-ibudo-task-completion.md` do not currently contain an
`input.send_key` or input-remap task row. This completion note does not invent a
new catalog task or tracker row.

## Deferred Scope

- Keybinding editor UI.
- Default keymap remaps.
- Recursive remaps.
- Multi-stroke destination sequences.
- Explicit target pane payloads.
- Global macOS remapping outside Ibudo.
- Synthetic platform-event delivery.
- Paste or pasteboard fallback for key delivery.
- Composer/editor, file preview, panels, settings, workspace chrome, command
  palette, and future non-terminal delivery adapters.
