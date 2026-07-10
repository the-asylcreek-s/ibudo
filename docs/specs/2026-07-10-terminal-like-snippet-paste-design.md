# Terminal-Like Snippet Paste Design

## Decision

Snippet paste from the command palette and snippets panel continues to use the
existing `commandDeliveryTargetPane`. The action accepts that target when its
pane kind is terminal-like, covering both local and SSH terminals.

Delivery continues through `TerminalRuntimeRegistry.pasteText(_:to:)`. Focus
routing, target memory, composer behavior, pasteboard preservation, and
non-terminal targets do not change.

## Acceptance Criteria

- Local terminal targets remain available.
- SSH terminal targets become available and receive the authored snippet body.
- Missing and non-terminal targets remain unavailable.
- Unavailability describes the missing terminal-like target without claiming
  that only local terminals are supported.
