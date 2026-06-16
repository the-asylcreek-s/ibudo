# Restore App-Managed Titlebar Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace native macOS tabs as the default UI with Ibudo's app-managed workspace tab strip, positioned in the same top titlebar band that native tabs currently occupy.

**Architecture:** Keep the durable workspace-tab model in `IbudoPaneRuntime` and render it through `WorkspaceTabStripView`. Use the current full-size content window chrome so SwiftUI can draw the tab strip under the hidden titlebar/traffic-light area. Disable native tab window creation and native selection bridging in the app runtime path.

**Tech Stack:** Swift, SwiftUI, AppKit, XCTest, Ibudo workspace-tab runtime, Bonsplit pane surfaces.

---

## Context

Native tabs introduced a second AppKit-owned tab/window model around Ibudo's existing workspace-tab runtime. A real close interaction crashed during AppKit/SwiftUI teardown, and Ghostty's reference implementation shows that native tabs require substantial AppKit compatibility code. Ibudo should return to one tab model: app-owned workspace tabs.

The existing app-managed tab code is still present:

- `WorkspaceTabStripView` in `IbudoAppShell/AppChrome/AppShellRegions.swift`
- `WorkspaceTabStripModel` and `WorkspaceTabStripItem` in `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- `WorkspaceTabStore.workspaceTabStripModel()` in `Ibudo/WorkspaceTabActionContextProjection.swift`

Do not commit unless the user explicitly asks.

## Files

- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
  - Make app-managed titlebar tabs the default chrome mode.
  - Keep native tab chrome available only as an explicit non-default mode.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  - Re-add `.workspaceTabStrip` to the shell region order.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  - Mount `WorkspaceTabStripView` as the first top-level row.
  - Accept an injected tab model and dispatch closure.
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
  - Pass the tab model and dispatch closure into `AppShellView`.
- Modify: `Ibudo/IbudoApp.swift`
  - Stop registering main windows as native workspace-tab windows.
  - Stop resolving surfaces by native `NSWindow`.
  - Dispatch app-managed tab-strip actions through the normal action dispatcher.
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
  - Remove native child-window creation from the workspace-tab post-dispatch observer.
  - Keep projection refresh and title/menu availability refresh.
- Test: `IbudoTests/AppChromeDescriptorTests.swift`
- Test: `IbudoTests/WindowAppearancePlanTests.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`

## Task 1: Make App-Managed Chrome the Default

**Files:**

- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
- Test: `IbudoTests/WindowAppearancePlanTests.swift`

- [ ] **Step 1: Update the failing default chrome test**

In `IbudoTests/WindowAppearancePlanTests.swift`, change `testDefaultPlanIsLiquidGlassReady` to expect the app-managed mode:

```swift
func testDefaultPlanIsLiquidGlassReady() {
  let plan = WindowAppearancePlan.default

  XCTAssertEqual(plan.title, "Ibudo")
  XCTAssertFalse(plan.isOpaque)
  XCTAssertTrue(plan.prefersLiquidGlass)
  XCTAssertEqual(plan.backgroundColor, NSColor.clear)
  XCTAssertEqual(plan.titlebarTabChrome, .appManagedTabs)
}
```

Add a test proving intentional app-managed chrome does not record the native fallback warning:

```swift
func testAppManagedTabsUseFullSizeContentChromeWithoutFallbackWarning() {
  let recorder = InMemoryLifecycleRecorder()
  let controller = WindowAppearanceController(recorder: recorder)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: false
  )

  controller.apply(.default, to: window)

  XCTAssertEqual(window.titleVisibility, .hidden)
  XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
  XCTAssertNotEqual(window.toolbar?.identifier, nativeTitlebarToolbarIdentifier)
  XCTAssertEqual(recorder.events, [])
}
```

- [ ] **Step 2: Run the focused failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-window-appearance CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests
```

Expected: fails because `.appManagedTabs` does not exist and the default still uses `.native`.

- [ ] **Step 3: Add the app-managed chrome mode**

In `IbudoAppShell/Windowing/WindowAppearanceController.swift`, update the enum and default plan:

```swift
public enum WindowTitlebarTabChrome: Equatable, Sendable {
  case appManagedTabs
  case native
  case current
}
```

Change `WindowAppearancePlan.default`:

```swift
public static let `default` = WindowAppearancePlan(
  title: "Ibudo",
  isOpaque: false,
  backgroundColor: .clear,
  prefersLiquidGlass: true,
  titlebarTabChrome: .appManagedTabs
)
```

Change the initializer default:

```swift
public init(
  title: String,
  isOpaque: Bool,
  backgroundColor: NSColor,
  prefersLiquidGlass: Bool,
  titlebarTabChrome: WindowTitlebarTabChrome = .appManagedTabs
) {
  self.title = title
  self.isOpaque = isOpaque
  self.backgroundColor = backgroundColor
  self.prefersLiquidGlass = prefersLiquidGlass
  self.titlebarTabChrome = titlebarTabChrome
}
```

Update the `switch plan.titlebarTabChrome` in `WindowAppearanceController.apply`:

```swift
switch plan.titlebarTabChrome {
case .appManagedTabs:
  Self.applyCurrentChrome(plan, to: window)
case .native:
  guard window.styleMask.contains(.titled) else {
    recorder.record(.warning("window_appearance_tab_chrome_unavailable"))
    recorder.record(.warning("window_appearance_tab_chrome_fallback"))
    Self.applyCurrentChrome(plan, to: window)
    return
  }

  let coordinator = Self.coordinator(
    for: window,
    recorder: recorder,
    onNativeTabCreateRequested: onNativeTabCreateRequested
  )
  Self.installNativeTabCreateResponder(
    for: window,
    onNativeTabCreateRequested: onNativeTabCreateRequested
  )
  coordinator.apply(
    title: title,
    backgroundColor: Self.resolvedTitlebarBackground(for: plan.backgroundColor)
  )
case .current:
  recorder.record(.warning("window_appearance_tab_chrome_fallback"))
  Self.applyCurrentChrome(plan, to: window)
}
```

- [ ] **Step 4: Run the focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-window-appearance CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests
```

Expected: `** TEST SUCCEEDED **`.

## Task 2: Restore the Workspace Tab Strip Region

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Test: `IbudoTests/AppChromeDescriptorTests.swift`

- [ ] **Step 1: Update the failing descriptor test**

In `IbudoTests/AppChromeDescriptorTests.swift`, update `testShellRegionsKeepAppShellOrder`:

```swift
func testShellRegionsKeepAppShellOrder() {
  XCTAssertEqual(
    ShellRegionDescriptor.defaultRegions.map(\.id),
    [
      .workspaceTabStrip,
      .paneCanvas,
      .rightSidebar,
      .composerDrawer,
      .statusBar,
    ]
  )
  XCTAssertEqual(
    ShellRegionDescriptor.defaultRegions.map(\.label),
    [
      "Workspace Tabs",
      "Pane Canvas",
      "Right Sidebar",
      "Composer",
      "Status Bar",
    ]
  )
}
```

- [ ] **Step 2: Run the focused failing test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-descriptors CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testShellRegionsKeepAppShellOrder
```

Expected: fails because `.workspaceTabStrip` is not in `defaultRegions`.

- [ ] **Step 3: Re-add the region**

In `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`, change `ShellRegionDescriptor.defaultRegions`:

```swift
static let defaultRegions: [ShellRegionDescriptor] = [
  ShellRegionDescriptor(id: .workspaceTabStrip, label: "Workspace Tabs"),
  ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
  ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
  ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
  ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
]
```

- [ ] **Step 4: Run the focused test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-descriptors CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testShellRegionsKeepAppShellOrder
```

Expected: `** TEST SUCCEEDED **`.

## Task 3: Mount the Tab Strip in the Titlebar Band

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Add a model-level test for the mounted strip dispatch contract**

In `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`, add:

```swift
func testWorkspaceTabStripUsesInjectedModelAndDispatchesCreate() {
  let model = WorkspaceTabStripModel(
    tabs: [
      WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true)
    ],
    selectedTabID: "tab-1"
  )
  var requests: [ActionRequest] = []

  _ = model.createTab {
    requests.append($0)
    return .succeeded(ActionDispatchReceipt(actionID: $0.id))
  }

  XCTAssertEqual(requests.map(\.id), ["workspace_tab.create"])
}
```

This test locks the injected model/dispatch behavior at the seam already used by `WorkspaceTabStripView`.

- [ ] **Step 2: Run the focused test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-shell CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: existing tests pass and the new seam test passes.

- [ ] **Step 3: Inject the tab strip into `AppShellView`**

In `IbudoAppShell/AppChrome/AppShellView.swift`, add stored properties:

```swift
private let workspaceTabStripModel: () -> WorkspaceTabStripModel
private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
```

Update the simple initializer:

```swift
init(commandPaletteController: CommandPaletteController? = nil) {
  self.currentActionContext = { ActionContextSnapshot() }
  self.currentBonsplitSurface = { nil }
  self.workspaceTabStripModel = { .placeholder }
  self.dispatchWorkspaceTabAction = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Action dispatch unavailable",
        diagnosticCode: "dispatch_unavailable"
      )
    )
  }
  self.commandPaletteController = commandPaletteController
}
```

Update the runtime initializer:

```swift
init(
  currentActionContext: @escaping () -> ActionContextSnapshot,
  currentBonsplitSurface: @escaping () -> BonsplitWorkspaceTabSurface? = { nil },
  workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
  dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Action dispatch unavailable",
        diagnosticCode: "dispatch_unavailable"
      )
    )
  },
  commandPaletteController: CommandPaletteController? = nil
) {
  self.currentActionContext = currentActionContext
  self.currentBonsplitSurface = currentBonsplitSurface
  self.workspaceTabStripModel = workspaceTabStripModel
  self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
  self.commandPaletteController = commandPaletteController
}
```

Mount `WorkspaceTabStripView` as the first row in `shell`:

```swift
private var shell: some View {
  VStack(spacing: 0) {
    WorkspaceTabStripView(
      model: workspaceTabStripModel(),
      dispatchAction: dispatchWorkspaceTabAction
    )

    CenterShellView(
      composerState: composerState,
      isComposerPresented: composerPresented,
      currentBonsplitSurface: currentBonsplitSurface
    )

    StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
      .frame(height: AppChromeStyle.statusBarHeight)
  }
  .foregroundStyle(IbudoTheme.foreground)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .inspector(isPresented: $inspectorPresented) {
    RightSidebarView(modes: sidebarModes, activeMode: activeSidebarMode)
      .inspectorColumnWidth(
        min: activeModeMinimumWidth,
        ideal: activeModeDefaultWidth,
        max: activeModeMaximumWidth
      )
  }
  .task {
    AppShellRouteContextProvider.currentActionContext = currentActionContext
  }
}
```

Because `WindowAppearancePlan.default` now uses full-size content chrome, this first row draws in the titlebar band. `WorkspaceTabStripView` already reserves `AppChromeStyle.windowControlsReservedWidth` for the traffic-light buttons.

- [ ] **Step 4: Thread the tab strip inputs through `MainWindowView`**

In `IbudoAppShell/Windowing/MainWindowView.swift`, add stored properties:

```swift
private let workspaceTabStripModel: () -> WorkspaceTabStripModel
private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
```

Update `MainWindowView.init`:

```swift
public init(
  commandPaletteController: CommandPaletteController? = nil,
  currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
  currentBonsplitSurface: @escaping (NSWindow?) -> BonsplitWorkspaceTabSurface? = { _ in nil },
  workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
  dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Action dispatch unavailable",
        diagnosticCode: "dispatch_unavailable"
      )
    )
  },
  onWindowResolved: @escaping (NSWindow) -> Void
) {
  self.commandPaletteController = commandPaletteController
  self.currentActionContext = currentActionContext
  self.currentBonsplitSurface = currentBonsplitSurface
  self.workspaceTabStripModel = workspaceTabStripModel
  self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
  self.onWindowResolved = onWindowResolved
}
```

Pass the values to `AppShellView`:

```swift
AppShellView(
  currentActionContext: currentActionContext,
  currentBonsplitSurface: { currentBonsplitSurface(resolvedWindow?.window) },
  workspaceTabStripModel: workspaceTabStripModel,
  dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
  commandPaletteController: commandPaletteController
)
```

- [ ] **Step 5: Run the focused shell tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-shell CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests
```

Expected: `** TEST SUCCEEDED **`.

## Task 4: Remove Native Tab Runtime Routing from the Default App Path

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Test: `IbudoTests/WorkspaceTabWindowActionBridgeTests.swift`

- [ ] **Step 1: Add a dispatch-source expectation for app-managed tab creation**

In `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`, add a test around the existing projection dispatch path:

```swift
func testAppManagedWorkspaceTabCreateRefreshesProjectionModel() throws {
  let database = try StorageTestFixture.migratedDatabase()
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab")
  )
  let projection = WorkspaceTabActionContextProjection(
    workspaceTabStore: runtime.workspaceTabStore
  )

  let result = projection.dispatchWorkspaceTabAction(
    ActionRequest(id: "workspace_tab.create"),
    focusedWindowID: "main-window"
  ) { request, context in
    runtime.actionDispatcher.dispatch(request, context: context)
  }

  XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
  XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1", "tab-2"])
  XCTAssertEqual(projection.model.selectedTabID, "tab-2")
}
```

- [ ] **Step 2: Run projection tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-projection CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapProjectionTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 3: Simplify workspace-tab post-dispatch observation**

In `Ibudo/IbudoAppDispatchSupport.swift`, change `makeWorkspaceTabDispatchObserver` to remove native window creation inputs:

```swift
@MainActor
func makeWorkspaceTabDispatchObserver(
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?
) -> ActionPostDispatchObserver {
  { request, _ in
    if IbudoApp.shouldRefreshViewMenuAvailability(after: request.id) {
      projectionProvider()?.refreshViewMenuAvailability()
    }

    guard request.id.rawValue.hasPrefix("workspace_tab.") else {
      return
    }

    projectionProvider()?.refresh()
  }
}
```

Change `makeWorkspaceTabStoreMutationObserver` to remove native sync parameters:

```swift
@MainActor
func makeWorkspaceTabStoreMutationObserver(
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?
) -> WorkspaceTabStoreMutationObserver {
  { _ in
    projectionProvider()?.refresh()
  }
}
```

Leave native-specific helper functions in place only if removing them creates broad churn. They should be unused by the default app path after this task.

- [ ] **Step 4: Simplify `IbudoApp` state and dispatch**

In `Ibudo/IbudoApp.swift`, remove these stored properties if unused after the edits:

```swift
@MainActor private let nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
@MainActor private let nativeWorkspaceTabCreateDispatcher: NativeWorkspaceTabCreateDispatcher
```

Initialize `WindowAppearanceController` without native tab create routing:

```swift
let windowAppearanceController = WindowAppearanceController(
  recorder: lifecycleRecorder
)
```

Create the post-dispatch and mutation observers with projection-only inputs:

```swift
let observeWorkspaceTabDispatch = makeWorkspaceTabDispatchObserver(
  projectionProvider: { workspaceTabActionContextProjection }
)
let observeWorkspaceTabMutation = makeWorkspaceTabStoreMutationObserver(
  projectionProvider: { workspaceTabActionContextProjection }
)
```

Remove calls to:

```swift
installNativeTabSelectionDispatch(...)
installNativeTabCreateDispatch(...)
```

In `body`, replace native-window-specific context resolution with the selected workspace tab context:

```swift
let currentActionContext = {
  workspaceTabActionContextProjection?.actionContext(
    focusedWindowID: "main-window"
  ) ?? runtime?.currentActionContext(focusedWindowID: "main-window")
    ?? ActionContextSnapshot()
}
```

Pass selected surface and app-managed tab dispatch into `MainWindowView`:

```swift
MainWindowView(
  commandPaletteController: runtime?.commandPaletteController,
  currentActionContext: currentActionContext,
  currentBonsplitSurface: { _ in
    workspaceTabActionContextProjection?.selectedBonsplitSurface()
  },
  workspaceTabStripModel: {
    workspaceTabActionContextProjection?.model
      ?? runtime?.workspaceTabStore.workspaceTabStripModel()
      ?? .placeholder
  },
  dispatchWorkspaceTabAction: { request in
    guard let runtime else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available.",
          diagnosticCode: "missing_workspace_tab_runtime"
        )
      )
    }
    let context = currentActionContext()
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "workspace_tab_strip",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
    )
    observeWorkspaceTabDispatch(request, result)
    workspaceTabActionContextProjection?.refresh()
    return result
  },
  onWindowResolved: onWindowResolved
)
```

In `onWindowResolved`, remove native-window registration and native tab title selection logic. Keep window appearance, command routing, and shortcut installation:

```swift
let onWindowResolved: (NSWindow) -> Void = { window in
  window.title = WindowAppearancePlan.default.title
  windowAppearanceController.apply(to: window)
  appDelegate.observeMainWindow(window)
  let commandPaletteController = runtime?.commandPaletteController
  AppShellRouteContextProvider.isCommandPaletteOpen = {
    commandPaletteController?.isOpen == true
  }
  AppShellRouteContextProvider.currentActionContext = currentActionContext
  AppShellRouteContextProvider.actionContextForWindow = { _ in currentActionContext() }
  NativeShortcutBridge.install { event in
    ...
  }
  CommandRoutingLaunchBootstrap.install(
    ...
  )
}
```

Keep the existing shortcut and command-routing bodies; only remove the native-tab mapping work.

- [ ] **Step 5: Decide what to do with native-only tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-native-bridge CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabWindowActionBridgeTests
```

Expected: tests may fail if production native wiring is removed. If the native bridge files remain as unused fallback code, keep the tests passing. If production native bridge code is deleted, delete or rewrite `WorkspaceTabWindowActionBridgeTests` so it no longer asserts default native-tab behavior.

Do not keep tests that imply native tabs are still the default.

## Task 5: Verify Runtime Behavior

**Files:**

- No planned code files.

- [ ] **Step 1: Run focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/RuntimeLaunchBootstrapProjectionTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 2: Build the app**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-restore-app-tabs-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Run the app for manual verification**

Run:

```bash
CARGO_HOME=/Users/asyl/Documents/thelm-native/.cargo-home CARGO_TARGET_DIR=/Users/asyl/Documents/thelm-native/target cargo run -p thelm
```

Manual checks:

- The tab strip is visible at the top of the window, aligned with the hidden titlebar/traffic-light band.
- There is no AppKit native tab bar.
- Clicking the app-managed plus button creates a workspace tab in the same window.
- Selecting app-managed tabs changes the active Bonsplit pane surface.
- Closing or creating tabs does not create additional native `NSWindow` tab children.

- [ ] **Step 4: Inspect runtime trace**

Run:

```bash
rg 'native_tab|workspace_tab.create|workspace_tab.select' "$HOME/Library/Logs/Ibudo/runtime.trace.ndjson"
```

Expected:

- `workspace_tab.create` and `workspace_tab.select` dispatches appear with `action.source` set to `workspace_tab_strip`, `command_palette`, menu, or shortcut sources as appropriate.
- No new `native_tab_selection_*`, `native_tab_window_registered`, or `native_tab_window_unregistered` entries appear during normal app-managed tab interaction.

- [ ] **Step 5: Check formatting and diff hygiene**

Run:

```bash
go fmt ./...
```

Expected: no relevant Swift changes; this command may be a no-op for this repo slice.

Run:

```bash
git diff --check
git status --short
```

Expected:

- `git diff --check` exits 0.
- `git status --short` lists only the intended files.

## Self-Review

- Spec coverage: The plan restores the existing app-managed tab strip, places it in the titlebar band via full-size content chrome, and removes default native tab routing.
- Placeholder scan: No task contains deferred-work markers or unspecified test instructions.
- Type consistency: The plan uses existing `WorkspaceTabStripModel`, `WorkspaceTabStripView`, `ActionRequest`, `ActionDispatchResult`, and `WorkspaceTabActionContextProjection` names.
- Deferred: Full deletion of native-tab files is intentionally not required in this pass. The default runtime path should stop using them first; deletion can be a later cleanup once the app-managed path is verified.
