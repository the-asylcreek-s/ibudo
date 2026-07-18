# Cohesive File-Length Splits Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Remove all nine error-level `file_length` violations through behavior-preserving cohesive file splits.

**Architecture:** Preserve each existing type and state owner. Move methods into same-module extensions and tests into concern-specific extensions, widening access only to module-internal where cross-file compilation requires it.

**Tech Stack:** Swift 6, SwiftPM, XcodeGen, Swift Testing, SwiftLint

**Source Spec:** `docs/specs/2026-07-18-ibudo-file-length-cohesive-splits-design.md`

---

## File and Ownership Map

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  - Retains initialization, tab/sidebar/composer operations, and shared state.
- Create: cohesive `WorkspaceTabStore+*.swift` files under the same directory.
  - Own pane creation/context, pane lifecycle/focus, and layout mutation groups.
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
  - Retains initialization, preparation, input, and configuration routing.
- Create: cohesive `TerminalRuntimeRegistry+*.swift` and support files.
  - Own focus/metadata, close/process lifecycle, tracing, and internal support types.
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  - Retains adapter initialization and terminal preparation/input.
- Create: cohesive Ghostty adapter configuration, lifecycle, SSH, and view/support files.
- Modify: the six erroring SwiftPM test files.
- Create: concern-specific test extensions and shared support files in their existing targets.
- Generated: `Ibudo.xcodeproj` through `just generate` after production files move.

## Task 1: Split Production Files

**Goal:** All three production files fall below the error threshold with behavior and public APIs unchanged.

**Contract Delta:** File ownership changes only. State, method bodies, call order, actor isolation, protocol conformances, and returned values remain unchanged.

**Required Evidence:**

- `just generate` exits successfully.
- `swift test --no-parallel --filter '(WorkspaceTabStoreSwiftPMTests|TerminalRuntimeRegistryTests|GhosttyTerminalRuntimeSPMTests)'` passes.
- `git diff --check` passes.

**Do Not Change:** Tests, lint configuration, public signatures, algorithms, or runtime behavior.

**Replan If:** A cohesive extension requires public access, changes dependency direction, or cannot compile without altering behavior.

## Task 2: Split Test Files

**Goal:** The six test files fall below the error threshold using behavior-based suites and shared support files.

**Contract Delta:** Test file ownership changes only. Test names, bodies, assertions, inputs, fixtures, and production code remain unchanged.

**Required Evidence:**

- Run affected SwiftPM suites for Ghostty, terminal registry, terminal context resolution, workspace store, shortcut router, and local-control envelopes.
- `just swiftpm-test` passes.
- `git diff --check` passes.

**Do Not Change:** Production sources, assertions, fixture values, or lint configuration.

**Replan If:** A split exposes hidden test ordering or requires changing an assertion.

## Final Verification

- `swiftlint lint --no-cache --only-rule file_length` exits successfully with zero errors.
- `just swiftpm-test` passes.
- Relevant Xcode-hosted tests or a build check pass after `just generate`.
- `git diff --check` passes.
- Production diff inspection confirms declaration movement and access-only changes, with no method-body edits.
- Push `main` only after every required check succeeds.
