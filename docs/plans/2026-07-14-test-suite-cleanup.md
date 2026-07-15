# Test Suite Cleanup Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Reduce duplicated and unreliable tests while preserving every distinct behavioral contract and enforcing the repository's test-tier boundaries.

**Architecture:** Mechanical deduplication and parameterization stay within their current test modules. Timing-dependent tests gain narrow deterministic test seams, while project membership moves environment-dependent checks to component, hosted integration, or explicit opt-in recipes.

**Tech Stack:** Swift Testing, XCTest, Swift Concurrency, AppKit/SwiftUI/WebKit, SwiftPM, XcodeGen, Just.

**Source Spec:** `docs/specs/2026-07-14-test-suite-cleanup-design.md`

---

## File / Ownership Map

- Modify: `SwiftPMTests/`
  Owns pure-module deduplication, parameterized matrices, and deterministic service synchronization.
- Modify: `IbudoTests/`
  Owns Xcode duplicate removal, table-driven runtime tests, deterministic async/UI checks, and opt-in environment tests.
- Modify: the smallest relevant production test seams under `Ibudo/`, `IbudoAppShell/`, or service modules only when existing public behavior cannot be observed deterministically.
- Modify: `project.yml`, `Package.swift`, and `justfile`
  Own test membership, generated Xcode topology, and explicit smoke/inspection recipes.
- Regenerate: `Ibudo.xcodeproj`
  Must be produced from `project.yml`; generated files are not edited directly.

### Task 1: Clean up SwiftPM coverage

**Goal:** Remove duplicate Git declarations, consolidate repetitive matrices, and eliminate scheduler-dependent SwiftPM service tests.

**Files / Ownership:**

- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetActionSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCoreSwiftPMTests/FileWatchRoutingPolicySwiftPMTests.swift`
- Modify: configuration/keymap loader tests, Git operation queue tests, Git mutation tests, Git process executor tests, and local-port scanner tests identified by the approved audit.
- Modify or create: Xcode component test files for live process/socket contracts if moving them requires a new owner.

**Contract Delta:**

- Delete the seven broad-catalog Git cases already covered by `GitActionSwiftPMTests`.
- Convert the three sidebar registration, unavailable-runtime, and injected-dispatch trios into three parameterized tests.
- Convert the seven file-watch routing examples and fragmented invalid config/keymap examples into named argument tables.
- Merge the two FIFO queue variants without losing optional-store behavior.
- Replace queue/mutation sleep-poll helpers with continuation-backed readiness that fails explicitly.
- Move live `/bin/sh` lifecycle and live socket/`lsof` behavior out of the pure SwiftPM tier while retaining equivalent coverage.

**Required Evidence:**

- `just swiftpm-test`
- Focused component selectors for any moved process/socket tests.
- Source scan confirms removed sleeps/poll helpers in the touched SwiftPM files.

**Do Not Change:** Product Git, configuration, file-watch, or port behavior.

**Replan If:** A supposedly duplicate Git assertion covers a diagnostic or handler-execution invariant absent from the focused suite.

### Task 2: Remove and consolidate Xcode test declarations

**Goal:** Delete confirmed runtime/persistence/projection duplicates and consolidate repetitive persistence and Git matrices.

**Files / Ownership:**

- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Modify: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
- Modify: SQLite inspection test owners and supporting recipes.

**Contract Delta:**

- Remove the duplicate composed observer test and two subsumed projection tests.
- Consolidate the snippets/files/Git sidebar persistence trio into one data-driven contract.
- Consolidate pending stage/unstage and failure/activity Git pairs while retaining operation-specific diagnostics.
- Remove SQLite inspection tests from routine component discovery while preserving explicit inspection recipes and artifact behavior.

**Required Evidence:**

- Focused Xcode tests for every modified test class through `just focused-test`.
- Inspection recipes still select the relocated inspection tests by exact selector.

**Do Not Change:** Session persistence or Git runtime production behavior.

**Replan If:** XCTest discovery prevents a data-driven helper from reporting useful per-case failures; prefer one test with explicit subcase labels rather than restoring duplicate setup.

### Task 3: Make async and UI contracts deterministic

**Goal:** Remove the identified wall-clock and fake-UI dependencies while preserving the original concurrency, debounce, focus, and rendering contracts.

**Files / Ownership:**

- Modify: file-search runtime tests and their test doubles.
- Modify: command-palette, tmux, navigation, Bonsplit, browser focus, pane renderer, file-preview rendering tests, and the narrow production seams they require.

**Contract Delta:**

- File-search waiters and drains use explicit async signals and fail on unmet transitions.
- Usage-score tests use start/release/completion gates; nonblocking behavior is return-before-release.
- Tmux/navigation tests use runner barriers, tracked quiescence, and injected staleness/timeout control instead of elapsed thresholds or fixed sleeps.
- Bonsplit debounce tests use controllable suppression expiry.
- Browser retry behavior uses a manually advanced scheduler; any real focus claim is hosted against an actual responder chain.
- Pane renderer tests assert explicit route/request data rather than `String(reflecting: AnyView)`.
- Bitmap clipping coverage moves to a UI-capable tier or a deterministic layout seam.

**Required Evidence:**

- Focused component/unit selectors for each modified class.
- Source scans find no targeted elapsed-time thresholds, fixed settling sleeps, `RunLoop.main.run(until:)`, or `String(reflecting: content)`.

**Do Not Change:** User-visible focus, debounce, tmux, navigation, search, palette, or rendering behavior.

**Replan If:** Determinism requires changing a public product API rather than adding an internal dependency seam.

### Task 4: Correct test topology and opt-in recipes

**Goal:** Ensure each test executes in exactly one appropriate routine tier and environment-dependent checks are explicit.

**Files / Ownership:**

- Modify: `project.yml`
- Modify: `justfile`
- Modify or split: files currently mixing hosted and non-hosted tests.
- Regenerate: `Ibudo.xcodeproj`

**Contract Delta:**

- Keep `AppShellSSHPickerTests` in unit only and `FileTreePanelViewTests` in component only.
- Move pure window-appearance planning, terminal metadata, shortcut, process, and socket tests to component ownership.
- Keep tests that construct `NSWindow`/`NSHostingView` in integration after unhosted component execution demonstrated AppKit process termination; split pure appearance assertions into a component-owned file.
- Move real FSEvents smoke checks out of routine component execution into an explicit smoke recipe.
- Preserve explicit SQLite inspection recipes after relocating their test owners.
- Ensure moved process/socket tests are component-owned and not SwiftPM-owned.

**Required Evidence:**

- `just generate`
- Test-membership source scan shows no unintended duplicate test file membership.
- Exact opt-in smoke and inspection selectors are discoverable.

**Do Not Change:** App product target membership or routine test serial execution flags.

**Replan If:** A moved integration test resolves resources through `Bundle.main`, constructs global AppKit hosting state that is unsafe without the app host, or otherwise demonstrates a real hosted dependency.

### Task 5: Review and full verification

**Goal:** Confirm scope compliance, code quality, generated-project consistency, and complete suite health.

**Required Evidence:**

- Independent spec-compliance review against this plan.
- Independent code-quality review after spec compliance passes.
- `just format`
- `just generate`
- `just lint`
- `just swiftpm-test`
- `just unit-test`
- `just component-test`
- `just integration-test`
- `just environment-test`
- `just file-watch-smoke-test`
- `just session-restore-sqlite-inspection-test <database-path>`
- `just session-persistence-sqlite-inspection-test <database-path>`
- `git diff --check`
- `git status --short`

**Replan If:** A full-suite failure reveals a product regression, test-order dependency, or missing hosted resource rather than a mechanical test refactor issue.
