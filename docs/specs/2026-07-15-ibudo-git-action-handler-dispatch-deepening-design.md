# Git Action Handler Dispatch Deepening

## Goal

Make `GitActionHandlers` easier to maintain by expressing its repeated dispatch policy once while preserving the existing Git action contract and behavior.

This is a focused production refactor. It should resolve the `function_body_length` and `cyclomatic_complexity` violations on `GitActionHandlers.init` through clearer ownership, not by weakening lint thresholds or removing necessary decisions.

## Current Problem

`GitActionHandlers.init` constructs seven action closures inline. Each closure repeats some or all of the same dispatch sequence:

1. Evaluate action availability.
2. Require a resolved repository context.
3. Decode and validate action-specific payload, when applicable.
4. Require execution on the main thread.
5. invoke the supplied `@MainActor` Git operation.
6. Map `GitActionResult` into `ActionDispatchResult`.

The guards are meaningful. The maintenance problem is that the shared policy and action-specific payload rules are interleaved and duplicated across a single initializer.

## Design

Keep `GitActionHandlers` as the typed binding between the central `ActionRegistry` contract and Git runtime operations. Keep its public stored properties and public initializer signature unchanged.

Move closure construction into private helpers within `GitActionHandlers`. The helpers should reflect the real action shapes:

- repository-only actions: refresh, stage all, and unstage all;
- required-path actions: stage file and unstage file;
- optional-path action: open changes;
- optional, trimmed-message action: commit.

The helpers may share a smaller private dispatch primitive for policy that is genuinely common: availability evaluation, resolved-repository validation, main-thread enforcement, `MainActor` invocation, and result mapping. Payload decoding remains owned by the helper whose action shape requires it.

The initializer should then assign availability evaluators and construct each public handler through the corresponding private helper. It should describe the composition of the handlers instead of implementing every dispatch branch inline.

## Preserved Contract

The refactor must preserve:

- every public property and the complete public initializer signature;
- all default availability evaluators and default runtime handlers;
- availability evaluation before runtime invocation;
- resolved-repository requirements;
- existing payload keys, validation, and diagnostic messages and codes;
- literal path preservation, including whitespace in non-empty paths;
- optional path behavior for `git.open_changes`;
- optional commit messages and trimming of supplied commit messages;
- rejection of empty supplied commit messages;
- main-thread enforcement and `git_off_main_thread` failures;
- `MainActor` runtime invocation;
- `GitActionResult` mapping and action receipts;
- the existing set of registered and excluded Git workflows.

## Test Boundary

Existing test files remain unchanged. `GitActionSwiftPMTests` is the behavioral oracle for the refactor, including availability, payload validation, payload preservation, invocation, result mapping, and excluded workflows.

No production signature or behavior is intended to change, so no test signature update is expected. If implementation would require changing a test, that is evidence that the implementation has crossed this specification boundary and should be reconsidered.

## Scope

Expected production file:

- `IbudoCommands/Git/GitActionHandlers.swift`

Expected test-file changes:

- none.

## Non-Goals

- Changing lint configuration or thresholds.
- Refactoring `ComposerActionHandlers` or other lint violations.
- Adding, removing, or renaming Git actions.
- Changing `ActionRegistry`, action descriptors, payload schemas, or user-facing diagnostics.
- Changing Git runtime, panel, repository, mutation, or snapshot behavior.
- Introducing new public abstractions or compatibility layers.
- Adding tests solely to validate private helper structure.

## Acceptance Criteria

- `GitActionHandlers.init` no longer violates `function_body_length` or `cyclomatic_complexity`.
- Extracted helpers remain within the same lint thresholds and do not introduce new violations.
- The public API and dispatch behavior remain unchanged.
- No test file changes.
- Focused Git action tests pass.
- The relevant SwiftPM suite passes.
- The lint recipe confirms the two targeted violations are gone without new findings.
- The diff contains no unrelated cleanup.
