# Ibudo Terminal 02 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement `terminal.02: Local Terminal Pane Lifecycle` so local terminal pane records own real Ghostty-backed shell runtime handles keyed by `PaneContentID`, with a stub/fake kept only for deterministic tests and explicit unavailable-runtime diagnostics.

**Architecture:** Add a dedicated `IbudoTerminalRuntime` static-library target. `IbudoPaneRuntime` owns pane identity and terminal cwd context. `IbudoTerminalRuntime` owns handle registry, adapter boundary, host views, shell lifecycle, close policy, process-exit routing, and runtime diagnostics. `IbudoAppShell` renders injected content hosts but never imports GhosttyKit or GhosttyTerminal and never owns terminal processes. `Ibudo` wires storage, pane runtime, terminal runtime, actions, diagnostics, and app-shell rendering.

**Tech Stack:** Swift, XCTest, AppKit, SwiftUI, Bonsplit, hand-maintained Xcode project, `libghostty-spm` (`GhosttyKit` and `GhosttyTerminal`), Ibudo Activity Events, Ibudo runtime traces.

---

## Ground Rules

- Do not commit unless the user explicitly asks.
- Every test command must include `-enableCodeCoverage NO`.
- Product terminal panes must be Ghostty-backed through `libghostty-spm`.
- Stub/fake runtime support is required for deterministic tests and explicit unavailable-runtime diagnostics only.
- `terminal.02` is not complete until the `libghostty-spm` backed runtime acceptance passes.
- Do not implement terminal config sandwich, key/clipboard handling, SSH, metadata signals, restore, composer sends, or file/Git panel integration.

## File Map

Create:

- `IbudoCore/Terminal/TerminalPaneContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`
- `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- `IbudoTests/Core/TerminalPaneContractsTests.swift`
- `IbudoTests/Configuration/TerminalExitPolicyConfigTests.swift`
- `IbudoTests/PaneRuntime/WorkspaceTabTerminalContextTests.swift`
- `IbudoTests/TerminalRuntime/TerminalRuntimeRegistryTests.swift`
- `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- `IbudoTests/PaneContentRendererTests.swift`
- `IbudoTests/TerminalRuntimeBootstrapTests.swift`
- `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- `Ibudo/TerminalRuntimeBootstrap.swift`
- `Ibudo/TerminalExitRouter.swift`
- `docs/specs/2026-06-13-ibudo-terminal-02-completion.md`

Modify:

- `Ibudo.xcodeproj/project.pbxproj`
- `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`
- `IbudoStorage/Configuration/IbudoConfig.swift`
- `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- `IbudoCommands/ActionDescriptor.swift`
- `IbudoCommands/ActionDispatcher.swift`
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/PaneActionHandlers.swift`
- `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+LayoutSync.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/WorkspaceTabActionContextProjection.swift`
- `Ibudo/PaneActionRuntimeDispatch.swift`
- `Ibudo/PaneActionRuntimeAvailability.swift`
- `docs/specs/2026-06-02-ibudo-task-completion.md`

## Task 1: Add Core Terminal Contracts And Config Policy

- [ ] Add failing core tests for terminal pane context and last-pane exit policy.

```swift
func testTerminalPaneContextUsesRequestedCWDAsEffectiveCWDUntilReportedCWDExists() {
    let context = TerminalPaneContext(requestedCWD: "/tmp/project")
    XCTAssertEqual(context.reportedCWD, nil)
    XCTAssertEqual(context.effectiveCWD, "/tmp/project")
}

func testLastPaneExitPolicyDefaultsToNewTerminal() {
    XCTAssertEqual(TerminalLastPaneExitPolicy.default, .newTerminal)
}
```

- [ ] Add `IbudoCore/Terminal/TerminalPaneContracts.swift`.

```swift
public enum TerminalLastPaneExitPolicy: String, Sendable, Codable, Equatable {
    case newTerminal = "new_terminal"
    case closeWorkspaceTab = "close_workspace_tab"

    public static let `default`: Self = .newTerminal
}

public struct TerminalPaneContext: Sendable, Codable, Equatable {
    public var requestedCWD: String
    public var reportedCWD: String?
    public var environmentOverrides: [String: String]
    public var terminalProfileID: String?
    public var startupIntent: TerminalStartupIntent

    public var effectiveCWD: String {
        reportedCWD ?? requestedCWD
    }
}

public enum TerminalStartupIntent: String, Sendable, Codable, Equatable {
    case localShell = "local_shell"
}
```

- [ ] Add config tests for `terminal.when_last_pane_exits`.

```swift
func testLoadsConfiguredLastPaneExitPolicy() throws {
    let config = try loadConfig("""
    [terminal]
    when_last_pane_exits = "close_workspace_tab"
    """)

    XCTAssertEqual(config.terminal.whenLastPaneExits, .closeWorkspaceTab)
}
```

- [ ] Extend `IbudoConfig.Terminal` and `IbudoConfigLoader` with the narrow Ibudo-owned key only.

```swift
public struct Terminal: Equatable, Sendable {
    public var global: TerminalProfile
    public var perPane: PerPaneTerminalProfiles
    public var whenLastPaneExits: TerminalLastPaneExitPolicy
}
```

- [ ] Add the default to `ConfigurationTemplateWriter`.
- [ ] Update module-boundary descriptors so `IbudoCore` owns value contracts and `IbudoStorage` owns parsing only.
- [ ] Run focused tests and confirm the new tests pass.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalPaneContractsTests -only-testing:IbudoTests/TerminalExitPolicyConfigTests
```

Expected: both new suites pass.

## Task 2: Carry Terminal Context Through Pane Runtime

- [ ] Add failing pane-runtime tests for initial terminal cwd, split inheritance, new-tab inheritance, and invalid cwd fallback recording.

```swift
func testSplitTerminalInheritsLastFocusedTerminalEffectiveCWD() {
    let store = WorkspaceTabStore(defaultTerminalCWD: "/Users/example")
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/repo"))

    let reserved = store.reservePlaceholderPaneIdentity(for: .splitRight)

    XCTAssertEqual(reserved.record.terminalContext?.requestedCWD, "/repo")
}
```

- [ ] Add `terminalContext` to `PaneContentRecord`.

```swift
public struct PaneContentRecord: Identifiable, Equatable, Sendable {
    public var id: PaneContentID
    public var displayIndex: Int
    public var kind: PaneContentKind
    public var terminalContext: TerminalPaneContext?
    public var titleOverride: String?
    public var fallbackTitle: String
}
```

- [ ] Extend `WorkspaceTabStore` initialization with `defaultTerminalCWD`.
- [ ] Resolve context for initial panes, split-created panes, and new workspace tabs inside pane runtime only.
- [ ] Keep file-system validity checks outside `IbudoPaneRuntime`; pass already-resolved fallback cwd from `Ibudo`.
- [ ] Expose a narrow method to replace a pane after shell exit with a fresh terminal and fresh `PaneContentID`.

```swift
public func replaceExitedTerminalWithFreshTerminal(
    paneContentID: PaneContentID,
    requestedCWD: String
) -> WorkspaceTabTerminalReplacementResult
```

- [ ] Run pane-runtime tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabTerminalContextTests
```

Expected: context inheritance and replacement tests pass.

## Task 3: Add `IbudoTerminalRuntime` Target, `libghostty-spm`, And Stub/Fake Adapter

- [ ] Add `IbudoTerminalRuntime` to `Ibudo.xcodeproj/project.pbxproj` using the same static-library pattern as `IbudoPaneRuntime`.
- [ ] Add `libIbudoTerminalRuntime.a` to product references, app target dependencies, test target dependencies, and framework link phases.
- [ ] Add the Swift package dependency `https://github.com/Lakr233/libghostty-spm.git`.
- [ ] Pin `libghostty-spm` to version `1.2.3` / revision `df168f41e5a22b319c184e40f021895746ad4e8f` in `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- [ ] Link `GhosttyKit` and `GhosttyTerminal` products to `IbudoTerminalRuntime`.
- [ ] Do not link `GhosttyKit` or `GhosttyTerminal` directly to `IbudoAppShell`, `IbudoPaneRuntime`, `IbudoCommands`, `IbudoStorage`, or `IbudoCore`.
- [ ] Make `IbudoTerminalRuntime` depend on `IbudoCore`, `IbudoDiagnostics`, AppKit, `GhosttyKit`, and `GhosttyTerminal`.
- [ ] Keep non-terminal targets free of `import GhosttyKit` and `import GhosttyTerminal`.
- [ ] Add a package-resolution verification step.

```sh
xcodebuild -resolvePackageDependencies -project Ibudo.xcodeproj -scheme Ibudo
```

Expected: Xcode resolves `libghostty-spm` and records the pinned package state.

- [ ] Add contract types.

```swift
public protocol TerminalRuntimeAdapter: AnyObject {
    @MainActor func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult
    @MainActor func hostView(for paneContentID: PaneContentID) -> NSView
    @MainActor func focus(_ paneContentID: PaneContentID)
    @MainActor func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat)
    @MainActor func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason) -> TerminalClosePolicyResult
    @MainActor func destroy(_ paneContentID: PaneContentID)
    @MainActor func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot?
}
```

- [ ] Add an unavailable-runtime adapter that creates deterministic failed/unavailable hosts and never pretends to launch a shell.

```swift
@MainActor
public final class UnavailableTerminalRuntimeAdapter: TerminalRuntimeAdapter {
    public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
        .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    }
}
```

- [ ] Add tests proving stub/fake behavior is explicit, deterministic, and not counted as running.
- [ ] Add module-boundary tests proving Ghostty symbols are isolated to `IbudoTerminalRuntime`.
- [ ] Run focused terminal-runtime contract tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeRegistryTests
```

Expected: target compiles, `libghostty-spm` products resolve, and unavailable-runtime adapter tests pass.

## Task 4: Implement Registry State Machine

- [ ] Add failing registry tests for idempotent prepare, destroyed-handle retirement, stale callback ignore, resize without recreate, focus routing, close-once, and debug snapshots.

```swift
func testPrepareIsIdempotentForLivePaneContentID() {
    let registry = TerminalRuntimeRegistry(adapter: RecordingTerminalRuntimeAdapter())
    let first = registry.prepareLocalTerminal(request)
    let second = registry.prepareLocalTerminal(request)

    XCTAssertEqual(first.handleID, second.handleID)
    XCTAssertEqual(adapter.prepareCallCount, 1)
}
```

- [ ] Implement `TerminalRuntimeRegistry` over `PaneContentID`.

```swift
@MainActor
public final class TerminalRuntimeRegistry {
    public func prepareLocalTerminal(_ request: LocalTerminalLaunchRequest) -> TerminalPrepareResult
    public func hostView(for paneContentID: PaneContentID) -> NSView
    public func focus(_ paneContentID: PaneContentID)
    public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat)
    public func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason) -> TerminalClosePolicyResult
    public func destroy(_ paneContentID: PaneContentID)
    public func processExited(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus)
    public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot?
}
```

- [ ] Use states `recorded`, `pending_surface`, `waiting_for_window`, `waiting_for_size`, `running`, `closing`, `destroyed`, `failed`.
- [ ] Make destroyed handles non-adoptable by late callbacks.
- [ ] Add trace recording hooks as closures or protocols, not app-level imports.
- [ ] Run registry tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeRegistryTests
```

Expected: registry lifecycle tests pass.

## Task 5: Add AppShell Pane Content Rendering Hook

- [ ] Add AppShell tests proving terminal panes can render injected hosts and non-terminal panes still render placeholders.
- [ ] Add a type-erased renderer to AppShell.

```swift
public struct PaneContentRenderRequest: Equatable, Sendable {
    public var paneContentID: PaneContentID
    public var kind: PaneContentKind
    public var isFocused: Bool
}

@MainActor
public struct PaneContentRenderer {
    public var render: (PaneContentRenderRequest) -> AnyView
}
```

- [ ] Thread the renderer through `BonsplitWorkspaceTabSurface` and `BonsplitPaneLayoutView`.
- [ ] Keep the default renderer as the current placeholder view.
- [ ] Do not import `IbudoTerminalRuntime`, `GhosttyKit`, or `GhosttyTerminal` in `IbudoAppShell`.
- [ ] Run AppShell tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneContentRendererTests
```

Expected: renderer injection tests pass.

## Task 6: Wire Runtime Bootstrap And Pane Preparation

- [ ] Add bootstrap tests proving the initial terminal handle is prepared and split-created terminals prepare new handles.
- [ ] Add `terminalRuntimeRegistry` to `IbudoRuntime`.
- [ ] Construct the registry in `RuntimeLaunchBootstrap` from config, diagnostics, activity recorder, and adapter factory.
- [ ] Resolve default cwd in `Ibudo`, then pass it into `WorkspaceTabStore`.

```swift
let workspaceTabStore = WorkspaceTabStore(
    defaultTerminalCWD: terminalDefaultCWDResolver.defaultLocalCWD()
)
```

- [ ] Prepare runtime handles for existing terminal records after the store and renderer are wired.
- [ ] Prepare handles after split/down/right and new-tab operations accept pane records.
- [ ] Use the AppShell renderer hook to return `NSViewRepresentable` terminal hosts for terminal panes.
- [ ] Run bootstrap tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeBootstrapTests
```

Expected: initial and split-created terminal preparation tests pass with the fake adapter.

## Task 7: Implement Close Policy, Dynamic Confirmation Bridge, And Shell Exit Routing

- [ ] Add command-dispatch tests for terminal close allowed, terminal close requiring confirmation, confirmed retry, shell-exit bypassing confirmation, and last-pane replacement.
- [ ] Extend action dispatch with a narrow confirmation value passed to handlers.

```swift
public enum ActionDispatchConfirmation: Equatable, Sendable {
    case none
    case confirmed(ActionConfirmationID)
}

public typealias ActionHandler = @Sendable (
    ActionRequest,
    ActionContextSnapshot,
    ActionDispatchConfirmation
) -> ActionDispatchResult
```

- [ ] Update existing handlers to ignore confirmation unless they need it.
- [ ] Route `pane.close` through terminal runtime close policy before mutating the pane store.
- [ ] Return `requiresConfirmation(ActionConfirmationPrompt)` when the runtime reports confirmation required.
- [ ] On confirmed retry, destroy the terminal handle exactly once, then remove the pane through existing pane operations.
- [ ] Add a runtime-exit path that bypasses confirmation.

```swift
@MainActor
func terminalProcessDidExit(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    terminalExitRouter.handleExit(paneContentID: paneContentID, status: status)
}
```

- [ ] Implement last-pane policy:
  - `new_terminal`: replace with fresh `PaneContentID` in the same slot.
  - `close_workspace_tab`: close tab only when another workspace tab remains.
  - Last remaining workspace tab: create fresh terminal and trace `last_workspace_tab_preserved`.
- [ ] Run command and pane-operation tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests
```

Expected: close policy and shell-exit routing tests pass.

## Task 8: Project Action Context CWD And Diagnostics

- [ ] Add tests proving `ActionContextSnapshot.focusedPane.localCWD` and `lastTerminalLikePane.localCWD` use stored requested cwd in this task.
- [ ] Update `WorkspaceTabActionContextProjection` to project `terminalContext.effectiveCWD`.
- [ ] Emit runtime traces for:

```text
terminal.lifecycle.prepare
terminal.lifecycle.surface_pending
terminal.lifecycle.surface_created
terminal.lifecycle.resize
terminal.lifecycle.focus
terminal.lifecycle.close
terminal.lifecycle.destroy
terminal.lifecycle.process_exit
terminal.lifecycle.surface_failed
```

- [ ] Emit low-volume Activity Events only for launch failures, process-exit store mutations, close confirmation blocks, surface creation failures, and last-pane replacement failures.
- [ ] Assert trace/activity attributes contain pane/workspace IDs and do not include terminal byte streams, full output, full environment, or secrets.
- [ ] Run action-context and diagnostics tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabActionContextProjectionTests -only-testing:IbudoTests/ActivityDiagnosticsTests
```

Expected: cwd projection and redaction tests pass.

## Task 9: Implement `libghostty-spm` Backed Adapter Path

- [ ] Add `libghostty-spm` runtime tests that fail when the package products cannot link and pass when a Ghostty host can be created.

```swift
@MainActor
func testGhosttySPMAdapterCreatesHostForRequestedCWD() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let result = adapter.prepare(.fixture(requestedCWD: fixtureDirectory.path))

    XCTAssertEqual(result.state, .pendingSurface)
    XCTAssertNotNil(adapter.hostView(for: result.paneContentID))
}
```

- [ ] Implement `GhosttyTerminalRuntimeAdapter` with `libghostty-spm`.

```swift
import AppKit
import GhosttyKit
import GhosttyTerminal

@MainActor
public final class GhosttyTerminalRuntimeAdapter: TerminalRuntimeAdapter {
    public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult
    public func hostView(for paneContentID: PaneContentID) -> NSView
    public func focus(_ paneContentID: PaneContentID)
    public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat)
    public func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason) -> TerminalClosePolicyResult
    public func destroy(_ paneContentID: PaneContentID)
}
```

- [ ] Prefer `GhosttyTerminal.TerminalView` and `TerminalSurfaceOptions` for the visible host, following Thelm's integration shape.

```swift
let options = TerminalSurfaceOptions(
    backend: .exec,
    workingDirectory: request.requestedCWD,
    context: .split
)
```

- [ ] Use the `GhosttyKit` product re-exported by `libghostty-spm` inside `IbudoTerminalRuntime` for lifecycle facts not exposed by `GhosttyTerminal`, including close confirmation if needed.
- [ ] Keep Ghostty imports inside `IbudoTerminalRuntime`.
- [ ] Implement host controller behavior:
  - Wait for a real `NSWindow`.
  - Wait for non-zero backing size.
  - Call `setSurfaceVisible(true)` only when the host is attached and sized.
  - Retry readiness on `viewDidMoveToWindow`, frame changes, and backing-scale changes.
  - Resize existing surfaces without launching a new shell.
  - Clear delegates/callbacks before releasing controllers.
  - Ignore stale delegate callbacks for destroyed handles.

```swift
final class GhosttyTerminalHostView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator.hostViewStateChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        coordinator.hostViewStateChanged()
    }
}
```

- [ ] Launch the user shell through `libghostty-spm` using requested cwd and the environment keys:

```text
IBUDO_WORKSPACE_TAB_ID
IBUDO_PANE_ID
IBUDO_PANE_INDEX
```

- [ ] Omit `IBUDO_WORKSPACE_ID` and `IBUDO_SOCKET_PATH`.
- [ ] On launch failure, keep pane open in failed state, render a failed host, trace sanitized error detail, and record one Activity Event.
- [ ] Run Ghostty-backed tests separately from pure registry tests.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-ghostty-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests
```

Expected: `libghostty-spm` resolves, `GhosttyKit` and `GhosttyTerminal` link, a real host is created, requested cwd is applied, readiness waits for valid surface conditions, resize updates the existing host, and exit routes through the runtime path.

## Task 10: Runtime Acceptance Evidence

- [ ] Add a manual/runtime acceptance harness or debug probe that can verify:
  - App launches with one interactive local terminal.
  - Typed text appears before Enter.
  - Enter executes a command in requested cwd.
  - Split/focus churn sends input to the visible focused terminal.
  - Resize does not blank or stale-frame the terminal.
  - Pane close releases the runtime handle.
  - `exit` closes or replaces according to `terminal.when_last_pane_exits`.
- [ ] Run the app with the `libghostty-spm` backed runtime.

```sh
xcodebuild -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-run CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO build
```

Expected: build succeeds with Ghostty-backed runtime through `libghostty-spm`.

- [ ] Record runtime evidence in a completion note only after Ghostty-backed acceptance passes.

## Task 11: Full Verification And Completion Docs

- [ ] Run focused suites created above.
- [ ] Run the full app test suite.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: all tests pass.

- [ ] Run whitespace and placeholder scans.

```sh
git diff --check
rg -n "TODO|TBD|stub-only|fake running|placeholder socket|IBUDO_SOCKET_PATH" IbudoCore IbudoStorage IbudoPaneRuntime IbudoTerminalRuntime IbudoAppShell IbudoCommands Ibudo IbudoTests docs/specs docs/plans
```

Expected: no whitespace errors; any search hits are intentional test names or design references.

- [ ] Add completion-guide clarification: Ghostty API ownership and imports must remain isolated to `IbudoTerminalRuntime`, but the final app and test targets may include `GhosttyTerminal` package-product linkage only when required to resolve/package the static `IbudoTerminalRuntime` target. Treat that linkage as build plumbing, not permission for non-terminal targets to import Ghostty modules or own Ghostty-specific types.
- [ ] Update `docs/specs/2026-06-02-ibudo-task-completion.md` only when the implementation evidence satisfies every `terminal.02` exit criterion.
- [ ] If Ghostty-backed evidence is blocked, leave `terminal.02` incomplete and document the specific blocker without marking completion.

## Definition Of Done

- `IbudoTerminalRuntime` exists as a real target.
- Pure tests can use the explicit unavailable-runtime adapter.
- The Ghostty-backed adapter path uses `libghostty-spm` and is runtime-tested.
- Terminal panes render hosts through AppShell injection, not placeholders.
- Pane moves, split churn, maximize, tab switching, and SwiftUI remounts preserve runtime handles.
- User close and shell exit release handles through distinct policy paths.
- Last-pane exit follows `terminal.when_last_pane_exits`.
- Diagnostics are useful and redacted.
- Full suite passes.
- Ghostty-backed acceptance proves real local shell lifecycle.
