# Ibudo Input Send Key Design

Date: 2026-07-06

## Purpose

This document defines a generic key-remap delivery model for Ibudo.

The feature lets a context-scoped keymap binding dispatch a destination key to
the currently active Ibudo context. Example:

```jsonc
[
  {
    "context": "TerminalPane",
    "bindings": {
      "cmd-k": ["input.send_key", { "key": "ctrl-l" }],
      "ctrl-k": ["input.send_key", { "key": "up" }],
      "ctrl-j": ["input.send_key", { "key": "down" }]
    }
  }
]
```

The destination key is handled by the active context through its native input
surface. Ibudo must not use synthetic `NSEvent` or `CGEvent` delivery as the
default mechanism.

## Inputs Reviewed

- Current keymap contracts in `IbudoCore/Keymaps/KeymapContracts.swift`.
- Current shortcut resolution and router behavior in `IbudoCommands`.
- Current action registry and dispatcher behavior in `IbudoCommands`.
- Current action-context derivation from focused pane and active panel.
- Current terminal paste delivery in `IbudoTerminalRuntime`.
- Apple AppKit key-event routing documentation.
- Apple SwiftUI keyboard shortcut and key-press APIs.
- Apple UIKit hardware-keyboard APIs.
- Apple Quartz event-posting and TCC guidance.

## Decision

Add one generic action, `input.send_key`, backed by a typed destination-key
model and per-context input adapters.

```text
physical shortcut
  -> existing ShortcutRouter
  -> existing ActionDispatcher
  -> input.send_key
  -> InputKeyDeliveryService
  -> active InputKeyDelivering adapter
  -> context-native delivery
```

The keymap continues to bind physical source shortcuts to action requests.
`input.send_key` owns the destination key payload. Context adapters own the
meaning and delivery of that destination key.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Generic action plus per-context adapters | Selected | Reuses current routing and lets each context use its native input behavior. |
| Synthetic `NSEvent` redelivery | Rejected as default | AppKit can synthesize events, but redelivery is fragile and tied to responder, text-input, key-equivalent, focus, and layout details. |
| `CGEvent` posting | Rejected as default | It targets the system input stream, brings TCC permission and focus risk, and is the wrong boundary for in-app remaps. |
| Terminal-only `terminal.send_key` | Rejected | The action contract must be reusable by future contexts. V1 delivery still wires terminal and SSH terminal only. |
| Semantic action for every possible key | Rejected | Too much action catalog churn and does not scale to arbitrary remaps. |

## Existing Foundation

Already present:

- Context-scoped keymap bindings.
- Action payloads in keymap values.
- Regular and leader keymap entries.
- Effective shortcut map and conflict diagnostics.
- Shortcut router that dispatches `ActionRequest`s.
- Action registry payload validation.
- Action dispatcher availability and handler execution.
- `ActionContextSnapshot` with focused pane, active panel, selected item, and
  workspace/tab context.
- Active-context derivation from focused pane and active panel.
- Terminal runtime focus and paste delivery seams.

Missing:

- Destination-key value type and parser.
- `input.send_key` action descriptor and handler wiring.
- A runtime service that resolves the active input target.
- Per-context input-delivery protocol.
- Terminal/SSH true key delivery.
- Explicit unavailable behavior for composer/editor, preview, panel, settings,
  and other non-terminal contexts in the initial phase.
- Diagnostics for unsupported destination keys and unsupported contexts.

## Scope

Included:

- Add a typed destination key model.
- Add `input.send_key` with payload `{ "key": string }`.
- Validate destination-key payloads during dispatch.
- Resolve the active delivery target from `ActionContextSnapshot`.
- Add an input-delivery adapter protocol.
- Implement terminal and SSH terminal delivery for v1.
- Return explicit unavailable results for every non-terminal context in v1.
- Return explicit unavailable results for unsupported contexts or keys.
- Support single-chord remaps such as `ctrl-k -> up`.
- Support terminal control-character remaps such as `cmd-k -> ctrl-l`.
- Support source bindings from regular shortcuts and existing leader sequences.

Excluded:

- Arbitrary multi-stroke destination sequences.
- Recursive remaps.
- Global macOS remapping outside Ibudo.
- Synthetic `NSEvent` or `CGEvent` as normal delivery.
- User-facing keybinding editor changes.
- New UI for showing remap availability.
- Terminal clear-screen semantics beyond sending the configured destination key.
- Composer/editor, preview, panel, settings, and workspace delivery adapters.
  These remain future context adapters and return unavailable in v1.

## Destination Key Model

Add a new model separate from source `Shortcut`.

```text
InputKeyStroke
  key: InputKey
  modifiers: InputKeyModifiers
```

`InputKeyStroke` should parse and normalize strings such as:

- `up`
- `down`
- `left`
- `right`
- `escape`
- `return`
- `tab`
- `backspace`
- `delete`
- `home`
- `end`
- `page-up`
- `page-down`
- `l`
- `ctrl-l`
- `cmd-shift-p`

The model may reuse the existing `Shortcut` parser internally, but it must stay
separate in the public contract. Source shortcuts route actions. Destination
keys are delivered to contexts.

Validation rules:

- Unknown key names are invalid.
- Unknown modifiers are invalid.
- Empty strings are invalid.
- Destination keys are one chord only.
- Case is normalized through the existing shortcut key-name rules.

## Action Contract

Register:

```text
id: input.send_key
title: Send Key
category: system
context: workspace
payload:
  key: string, required
side effects: none by default
confirmation: none
```

The descriptor context is `workspace` so the action can be bound from any
keymap context. Availability is context-dependent and is delegated to the input
delivery service.

The action is parameterized and should not appear as a bare command-palette row.
The existing root-search behavior already skips actions with required payload
fields; keep that behavior.

The handler:

1. Reads the `key` payload.
2. Parses it into `InputKeyStroke`.
3. Resolves the active delivery adapter from `ActionContextSnapshot`.
4. Sends the key through the adapter.
5. Converts the adapter result into `ActionDispatchResult`.

## Delivery Protocol

Add an app-owned protocol:

```swift
protocol InputKeyDelivering {
  func availability(for key: InputKeyStroke) -> InputKeyAvailability
  func sendKey(_ key: InputKeyStroke) -> InputKeyDeliveryResult
}
```

Result shape:

```text
InputKeyDeliveryResult
  delivered
  unavailable(reason, diagnosticCode)
  failed(message, diagnosticCode)
```

Adapters must be narrow. They do not parse keymap JSON, dispatch actions, or
choose another context. They only report whether they can handle a normalized
destination key and then deliver it.

## Target Resolution

`InputKeyDeliveryService` resolves one active adapter from the action context.

V1 resolution order:

1. Modal/command-palette ownership blocks delivery unless a future adapter is
   explicitly installed for that context.
2. Focused terminal pane adapter.
3. Focused SSH terminal pane adapter.
4. Unavailable.

Future resolution can add composer/editor, file preview, panel, settings, and
workspace adapters without changing the keymap or action contract.

The service must not infer terminal delivery from `lastTerminalLikePane` unless
the binding or action later gains an explicit target payload. V1 sends to the
active context, not to the last terminal-like pane.

## Context Adapters

### Terminal And SSH

Terminal panes must use terminal-native input delivery.

Rules:

- Local terminal panes send through the terminal runtime input path.
- SSH panes send through the SSH terminal runtime input path.
- `ctrl-l` sends the terminal input equivalent of Control-L.
- Arrow keys use the terminal hardware-key path or runtime binding API, not
  fixed bytes, because cursor/application mode can affect the sequence.
- Paste must not be used as a key-delivery substitute.
- If the terminal runtime cannot resolve a destination key into a hardware-key
  event, return unavailable.

Implementation should add a new terminal input-delivery seam instead of
expanding clipboard paste:

```swift
protocol TerminalKeyInputDeliveringAdapter: AnyObject {
  func sendKey(_ key: TerminalInputKey, to paneContentID: PaneContentID)
    -> TerminalKeyDeliveryResult
}
```

The terminal adapter resolves supported destination keys to keycode, modifiers,
and terminal text metadata before handing them to the runtime key path.

### Composer And Text Editing

Composer/editor contexts are unavailable in v1.

Future composer/editor adapters should use text and responder behavior, not
terminal encoding.

Examples:

- `up` and `down` move through text or history according to composer policy.
- `left` and `right` move caret or selection.
- Printable text can insert text only if the context explicitly supports it.
- App command shortcuts remain semantic actions, not `input.send_key`.

### File Preview

File preview is unavailable in v1.

Future file-preview adapters can support navigation-like keys:

- `up` / `down`: scroll or move line focus.
- `page-up` / `page-down`: page scroll.
- `home` / `end`: jump to start/end.

Unsupported text-editing keys return unavailable.

### Panels And Lists

Panels and lists are unavailable in v1.

Future panels with selection models can support:

- `up` / `down`: move selection.
- `return`: activate selected item.
- `escape`: close/cancel only if that is already native panel behavior.

Each panel owns its adapter because selection and activation semantics differ.

### Settings

Settings is unavailable in v1.

Future settings adapters should support only native focus/navigation keys that
are meaningful and safe. Unsupported keys return unavailable.

## Diagnostics

Add stable diagnostics:

- `input_key_invalid`
- `input_key_context_unavailable`
- `input_key_unsupported_context`
- `input_key_unsupported_key`
- `input_key_delivery_failed`
- `terminal_key_delivery_unavailable`
- `terminal_key_encoding_failed`

Runtime traces should record:

- action id
- destination key
- active context snapshot summary
- resolved delivery context
- result diagnostic code

Diagnostics must not record typed text beyond the normalized destination key.

## Conflict And Routing Rules

The existing keymap conflict model remains unchanged. A remap is just an action
binding with payload.

Examples:

- `TerminalPane ctrl-k -> input.send_key(up)` and
  `GitPanel ctrl-k -> input.send_key(up)` are valid if contexts do not overlap.
- `Workspace ctrl-k -> input.send_key(up)` conflicts with a terminal/panel
  binding for `ctrl-k` because workspace overlaps those contexts.
- Disabled bindings still block fallback as they do today.
- Leader source bindings can dispatch `input.send_key`.

The router must continue to let terminal and SSH receive unclaimed keys.

## Safety Rules

- Do not post `CGEvent` for in-app remaps.
- Do not depend on accessibility or input-monitoring privileges.
- Do not synthesize `NSEvent` as the default delivery path.
- Do not use paste to simulate keys.
- Do not make destination key parsing depend on the active keyboard layout for
  v1.
- Do not replay source keys after an adapter reports unavailable.

## Test Plan

SwiftPM-level tests:

- Destination key parser accepts supported names and modifiers.
- Destination key parser rejects invalid keys and multi-stroke strings.
- `input.send_key` payload validation rejects missing or non-string keys.
- Effective shortcut map resolves `input.send_key` bindings with payload.
- Conflict diagnostics for remapped shortcuts match existing overlap rules.

Command/action tests:

- Dispatch returns unavailable when no adapter is active.
- Dispatch returns unavailable for unsupported key in supported context.
- Dispatch succeeds when the active adapter delivers.
- Dispatch records stable diagnostics for invalid and unavailable cases.

Runtime/component tests:

- Terminal local adapter sends Control-L as terminal input.
- Terminal arrow keys use the terminal key path, not paste.
- SSH adapter uses the same normalized key contract through SSH terminal input.
- File preview, panels, composer/editor, settings, and workspace contexts
  return unavailable in v1.
- Existing terminal passthrough behavior is unchanged for unbound keys.

Manual acceptance:

- In a terminal pane, `cmd-k -> ctrl-l` behaves like pressing `ctrl-l`.
- In a terminal pane, `ctrl-k -> up` recalls previous shell history entry when
  the shell owns arrow keys.
- In a list-like panel, `ctrl-k -> up` returns unavailable in v1.
- In unsupported contexts, the shortcut does not produce text, fake events, or
  terminal input.

## V1 Decisions

- `input.send_key` stays hidden from bare command-palette rows because it has a
  required `key` payload.
- Printable text insertion is supported only by contexts that explicitly expose
  it through their adapter. The initial phase has no non-terminal adapters, so
  printable text insertion outside terminal panes is unavailable.
- V1 targets the active context only. Explicit target payloads such as pane id
  are deferred.
- Terminal delivery uses the runtime's hardware-key path. V1 returns unavailable
  when a parsed destination key has no supported terminal keycode.
- Composer/editor, file preview, panels, settings, and workspace adapters are
  future work. The initial phase only proves the generic action and delivery
  contract through terminal and SSH terminal contexts.
