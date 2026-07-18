# Cohesive File-Length Splits Design

## Goal

Remove all nine error-level SwiftLint `file_length` violations without changing production behavior, public APIs, test assertions, or lint policy.

## Boundaries

Production types remain the sole owners of their existing state. Oversized declarations move into same-module extension files grouped by responsibility. Any access widened for cross-file extensions remains module-internal.

- `WorkspaceTabStore`: core tab/composer state, pane creation/context, pane lifecycle/focus, and layout mutation support.
- `TerminalRuntimeRegistry`: preparation/input, focus/metadata, close/process lifecycle, tracing, and support types.
- `GhosttyTerminalRuntimeAdapter`: preparation, configuration, terminal lifecycle, SSH lifecycle, and Ghostty view/delegate support.

The six oversized test files follow the repository's existing `TypeTests+Concern.swift` convention. Shared fixtures move to support files without changing test bodies or expectations.

## Sequence

1. Split the three production files.
2. Regenerate the Xcode project and run focused tests for those production types.
3. Split the six test files by behavior.
4. Run affected suites, all SwiftPM tests, the required file-length gate, and merged-result checks.
5. Push `main` only after all required checks pass.

## Non-Goals

- No runtime behavior, algorithms, control flow, persistence, protocol, or user-visible changes.
- No assertion or fixture-data changes.
- No lint suppression, exclusion, or threshold changes.
- No unrelated cleanup.
