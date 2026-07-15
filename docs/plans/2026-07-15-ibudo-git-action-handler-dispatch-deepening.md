# Ibudo Git Action Handler Dispatch Deepening Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Remove the `function_body_length` and `cyclomatic_complexity` violations from `GitActionHandlers.init` by centralizing repeated dispatch policy without changing Git action behavior, public interfaces, or tests.

**Architecture:** Keep `GitActionHandlers` as the typed Git binding used by the central action registry. Replace its inline closure implementations with private builders for repository-only, required-path, optional-path, and optional-trimmed-message actions; share only the availability, repository, main-thread, actor-hop, and result-mapping policy that is identical across those shapes.

**Tech Stack:** Swift 6, Swift Testing, SwiftPM, SwiftLint, XcodeGen, Xcode, `just`.

**Source Spec:** `docs/specs/2026-07-15-ibudo-git-action-handler-dispatch-deepening-design.md`

---

## Execution Rules

- Stay on the current branch and workspace.
- Do not commit, stage, amend, merge, push, create a pull request, or create a worktree.
- Modify only `IbudoCommands/Git/GitActionHandlers.swift` and this plan artifact.
- Do not edit `IbudoTests/**` or `SwiftPMTests/**`; existing tests are the immutable behavioral oracle.
- Do not change `.swiftlint.yml`, `project.yml`, public APIs, action registrations, diagnostics, payload keys, or runtime behavior.
- Do not add lint suppressions, compatibility layers, test-only seams, comments, or unrelated cleanup.
- Use a fresh implementation worker, specification reviewer, and quality reviewer for this task; do not reuse agents from earlier tasks.
- Run all Swift, SwiftLint, Xcode, and `just` commands through the repository environment and shared DerivedData configuration.
- Keep Xcode test execution serial and code coverage disabled through the existing recipes.
- UI inspection is not required: this task has no visual contract, and dispatch behavior is covered by automated tests.
- Replan instead of editing tests if the refactor cannot preserve their current expectations.

## Baseline

Verified before implementation:

```text
GitActionHandlers.swift:26 cyclomatic_complexity 27, allowed 15
GitActionHandlers.swift:26 function_body_length 134, allowed 120
```

Before editing, record:

```sh
git branch --show-current
git rev-parse HEAD
git status --short
git diff --exit-code -- IbudoTests SwiftPMTests .swiftlint.yml project.yml
```

Expected: the protected paths have no diff. Existing spec and plan documents may be untracked and are not implementation drift.

## File and Ownership Map

- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
  Owns the public Git action-handler surface, action-specific closure construction, shared dispatch policy, availability checks, payload decoding, main-thread enforcement, actor invocation, and result mapping.
- Test oracle only: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
  Proves availability ordering, repo requirements, payload validation and preservation, runtime invocation, result mapping, and excluded workflows. It must remain unchanged.
- Protected: `IbudoTests/**`, `SwiftPMTests/**`, `.swiftlint.yml`, `project.yml`
  Must have no diff.

## Task 1: Deepen Git Handler Construction

**Goal:** Make the initializer a short composition surface while keeping every existing dispatch decision behind private, action-shaped builders.

**Files / Ownership:**

- Modify: `IbudoCommands/Git/GitActionHandlers.swift`.
- Test only: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`.

**Contract Delta:**

- Private implementation structure changes.
- Public stored properties, the complete public initializer signature, defaults, and behavior remain exact.
- Availability is evaluated before runtime invocation.
- A resolved repository remains mandatory for every runnable Git action.
- Main-thread enforcement, `MainActor` invocation, action receipts, failures, unavailability results, messages, and diagnostic codes remain exact.
- Required path actions reject only missing or empty strings and preserve non-empty path whitespace literally.
- Open changes accepts a missing path, rejects an invalid supplied path, and preserves a valid supplied path literally.
- Commit accepts a missing message, trims a supplied message, and rejects a supplied message that trims to empty.
- No new Git action becomes registered or runnable.

**Required Evidence:**

Before implementation:

```sh
swift test --filter GitActionSwiftPMTests
```

Expected: the focused behavioral oracle passes.

After implementation:

```sh
swift-format lint IbudoCommands/Git/GitActionHandlers.swift
swiftlint lint --no-cache IbudoCommands/Git/GitActionHandlers.swift
swift test --filter GitActionSwiftPMTests
git diff --exit-code -- IbudoTests SwiftPMTests .swiftlint.yml project.yml
git diff --check
```

Expected: formatting passes; the file has zero SwiftLint violations; focused tests pass; protected paths and whitespace checks are clean.

**Implementation Guidance:**

- Construct repository-only handlers through one private builder.
- Construct required-path handlers through one private builder.
- Give open changes and commit private builders that own their distinct optional-payload semantics.
- A smaller private dispatch primitive may centralize the common availability, repository, main-thread, `MainActor`, and result-mapping sequence.
- Keep payload decoding outside the common primitive when its semantics differ.
- Prefer private type aliases only when they make closure signatures easier to read without obscuring public types.

**Allowed Freedom:**

- Private helper names, ordering, type aliases, and whether the common primitive accepts a typed operation or a prepared payload may adapt to the compiler and Swift concurrency constraints.
- The exact number of private helpers may vary if every helper owns a coherent action shape and remains within lint thresholds.

**Do Not Change:**

- Any test file.
- Public API or access level.
- Availability evaluators or their ordering.
- Payload semantics, diagnostics, threading, actor isolation, result mapping, or action registration.
- Composer or other lint violations.

**Replan If:**

- Preserving the public initializer requires a source-breaking signature or access change.
- Swift concurrency prevents safe centralization without changing actor or thread semantics.
- A current focused test fails before implementation.
- Passing the focused tests requires editing a test or weakening an assertion.

## Review Gates

After the implementation worker self-reviews and reports completion:

1. A fresh specification reviewer checks the diff against every preserved-contract and non-goal requirement. Any confirmed gap returns to the same implementation worker, followed by re-review.
2. Only after specification approval, a fresh quality reviewer checks clarity, duplication, concurrency safety, lint-driven indirection, and unrelated scope. Any confirmed issue returns to the same implementation worker, followed by re-review.
3. A fresh final reviewer checks the complete implementation after all automated verification passes.

No review finding may expand the approved scope.

## Final Verification

Run from a clean command session after both task-level reviews pass:

```sh
swift-format lint IbudoCommands/Git/GitActionHandlers.swift
swiftlint lint --no-cache IbudoCommands/Git/GitActionHandlers.swift
swift test --filter GitActionSwiftPMTests
just swiftpm-test
just lint
just build-debug-app
git diff --exit-code -- IbudoTests SwiftPMTests .swiftlint.yml project.yml
git diff --check
git status --short
```

Completion requires:

- zero lint findings in `GitActionHandlers.swift`;
- the two baseline violations absent from the full lint output with no new findings attributable to this task;
- focused and full SwiftPM tests passing;
- `IbudoDebug.app` rebuilding successfully;
- protected paths unchanged;
- only the approved spec, plan, and production file present in the task diff;
- all specification, quality, and final-review findings resolved.
