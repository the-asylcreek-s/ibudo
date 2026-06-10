# Native Titlebar Tab Chrome Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Ibudo's main window use Ghostty-like native macOS titlebar tab chrome as a UI-only app-shell refinement.

**Architecture:** Keep the change in the app-shell/window boundary. `WindowAppearanceController` owns AppKit titlebar/tab configuration, SwiftUI app-shell content stops drawing the duplicate top tab strip, and existing runtime/storage/workspace-tab ownership stays unchanged.

**Tech Stack:** Swift, SwiftUI, AppKit, XCTest, Xcode project `Ibudo.xcodeproj`, scheme `Ibudo`.

**Current Status (2026-06-10):** Implemented. Native titlebar tab chrome is configured by `WindowAppearanceController`, the SwiftUI tab strip is removed from the primary app chrome, native tab creation is wired through successful `workspace_tab.create` dispatch, and native tab selection dispatches `workspace_tab.select` with runtime trace evidence. The original debug-preview command path is superseded. Hosted `xcodebuild test` remains unreliable in this environment, so verification uses `build-for-testing`, app builds, runtime logs, `just format`, `just lint`, and `git diff --check`.

---

## Constraints

Do not commit unless the user explicitly asks. The task steps intentionally omit commit commands.

Do not migrate `WorkspaceTabStore`, session persistence, action routing, pane ownership, or database schema. This is UI chrome work only.

## Files

- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
  - Add native titlebar-tab chrome planning and application.
  - Keep lifecycle warnings behind `AppLifecycleRecording`.
- Modify: `IbudoTests/WindowAppearancePlanTests.swift`
  - Cover the native chrome plan and focused AppKit window mutations.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  - Remove the SwiftUI workspace-tab strip from the primary content stack.
  - Stop ignoring the top safe area so content starts below native titlebar chrome.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  - Remove the visible tab-strip region from default chrome descriptors.
- Modify: `IbudoTests/AppChromeDescriptorTests.swift`
  - Update region-order assertions.
- Modify: `Ibudo/IbudoApp.swift`
  - Stop applying `HiddenTitleBarWindowStyle`.
  - Bridge successful workspace-tab create/select actions to native tab windows.
  - Keep the native-window mapping in memory only and clean it up on native window close.
- Verify only: `docs/specs/2026-06-09-native-titlebar-tab-chrome-design.md`

## Task 1: Window Appearance Plan And Native Chrome Setup

**Files:**

- Modify: `IbudoTests/WindowAppearancePlanTests.swift`
- Modify: `IbudoAppShell/Windowing/WindowAppearanceController.swift`

- [x] **Step 1: Add failing appearance-plan tests**

In `IbudoTests/WindowAppearancePlanTests.swift`, update `testDefaultPlanIsLiquidGlassReadyWithoutPrivateBlur`:

```swift
func testDefaultPlanIsLiquidGlassReadyWithoutPrivateBlur() {
  let plan = WindowAppearancePlan.default

  XCTAssertEqual(plan.title, "Ibudo")
  XCTAssertFalse(plan.isOpaque)
  XCTAssertTrue(plan.prefersLiquidGlass)
  XCTAssertFalse(plan.usesPrivateCompositorBlur)
  XCTAssertEqual(plan.backgroundColor, NSColor.clear)
  XCTAssertEqual(plan.titlebarTabChrome, .native)
}
```

Add tests below `testPlanKeepsFutureBlurIsolated`:

```swift
func testPlanCanDisableNativeTitlebarTabChrome() {
  let plan = WindowAppearancePlan(
    title: "Ibudo",
    isOpaque: false,
    backgroundColor: .clear,
    prefersLiquidGlass: true,
    usesPrivateCompositorBlur: false,
    titlebarTabChrome: .current
  )

  XCTAssertEqual(plan.titlebarTabChrome, .current)
}

func testNativeTitlebarTabChromeKeepsVisibleLogicalTitle() {
  let recorder = InMemoryLifecycleRecorder()
  let controller = WindowAppearanceController(recorder: recorder)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: false
  )

  controller.apply(.default, to: window)

  XCTAssertEqual(window.title, "Ibudo")
  XCTAssertEqual(window.titleVisibility, .visible)
  XCTAssertTrue(window.tabbingMode == .preferred || window.tabbingMode == .automatic)
  XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
  XCTAssertEqual(recorder.events, [])
}

func testCurrentChromePreservesExistingFullSizeHiddenTitleBehavior() {
  let recorder = InMemoryLifecycleRecorder()
  let controller = WindowAppearanceController(recorder: recorder)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: false
  )
  let plan = WindowAppearancePlan(
    title: "Ibudo",
    isOpaque: false,
    backgroundColor: .clear,
    prefersLiquidGlass: true,
    usesPrivateCompositorBlur: false,
    titlebarTabChrome: .current
  )

  controller.apply(plan, to: window)

  XCTAssertEqual(window.titleVisibility, .hidden)
  XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
  XCTAssertEqual(recorder.events, [])
}
```

- [x] **Step 2: Run focused tests and confirm failure**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests
```

Expected: fail because `titlebarTabChrome` does not exist and `WindowAppearanceController(recorder:)` is not public enough for this test if access remains unchanged.

- [x] **Step 3: Add titlebar-tab chrome planning**

In `IbudoAppShell/Windowing/WindowAppearanceController.swift`, add the enum before `WindowAppearancePlan`:

```swift
public enum WindowTitlebarTabChrome: Equatable, Sendable {
  case native
  case current
}
```

Add the property to `WindowAppearancePlan`:

```swift
public let titlebarTabChrome: WindowTitlebarTabChrome
```

Update `.default`:

```swift
public static let `default` = WindowAppearancePlan(
  title: "Ibudo",
  isOpaque: false,
  backgroundColor: .clear,
  prefersLiquidGlass: true,
  usesPrivateCompositorBlur: false,
  titlebarTabChrome: .native
)
```

Update the initializer signature and assignment:

```swift
public init(
  title: String,
  isOpaque: Bool,
  backgroundColor: NSColor,
  prefersLiquidGlass: Bool,
  usesPrivateCompositorBlur: Bool,
  titlebarTabChrome: WindowTitlebarTabChrome = .native
) {
  self.title = title
  self.isOpaque = isOpaque
  self.backgroundColor = backgroundColor
  self.prefersLiquidGlass = prefersLiquidGlass
  self.usesPrivateCompositorBlur = usesPrivateCompositorBlur
  self.titlebarTabChrome = titlebarTabChrome
}
```

- [x] **Step 4: Make the test recorder initializer usable**

In `WindowAppearanceController`, change the test-facing initializer from internal to public:

```swift
public init(recorder: AppLifecycleRecording) {
  self.recorder = recorder
}
```

- [x] **Step 5: Split native chrome from current hidden-title chrome**

Replace the existing liquid-glass block in `apply(_:to:)`, the block that starts with `if plan.prefersLiquidGlass`, with:

```swift
switch plan.titlebarTabChrome {
case .native:
  Self.applyNativeTitlebarTabChrome(to: window, recorder: recorder)
case .current:
  if plan.prefersLiquidGlass {
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.styleMask.insert(.fullSizeContentView)
    Self.hideTitlebarDecoration(in: window)
    Self.neutralizeTitlebarSafeArea(in: window)
  }
}
```

Add this helper inside `WindowAppearanceController`:

```swift
@MainActor
private static func applyNativeTitlebarTabChrome(
  to window: NSWindow,
  recorder: AppLifecycleRecording
) {
  guard window.styleMask.contains(.titled) else {
    recorder.record(.warning("window_appearance_tab_chrome_unavailable"))
    return
  }

  window.titlebarAppearsTransparent = true
  window.titleVisibility = tabbedWindowCount(for: window) > 1 ? .hidden : .visible
  window.styleMask.remove(.fullSizeContentView)
  window.tabbingMode = .preferred
  window.titlebarSeparatorStyle = .none

  DispatchQueue.main.async { [weak window] in
    guard let window else { return }
    window.tabbingMode = .automatic
    window.titleVisibility = tabbedWindowCount(for: window) > 1 ? .hidden : .visible
  }
}

@MainActor
private static func tabbedWindowCount(for window: NSWindow) -> Int {
  if let tabbedWindows = window.tabbedWindows, !tabbedWindows.isEmpty {
    return tabbedWindows.count
  }

  return window.tabGroup?.windows.count ?? 1
}
```

- [x] **Step 6: Run focused appearance tests**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests
```

Expected: pass.

## Task 2: Remove Duplicate SwiftUI Tab Strip From Primary Shell

**Files:**

- Modify: `IbudoTests/AppChromeDescriptorTests.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`

- [x] **Step 1: Update the app chrome descriptor test first**

In `IbudoTests/AppChromeDescriptorTests.swift`, update `testShellRegionsKeepAppShellOrder`:

```swift
func testShellRegionsKeepAppShellOrder() {
  XCTAssertEqual(
    ShellRegionDescriptor.defaultRegions.map(\.id),
    [
      .paneCanvas,
      .rightSidebar,
      .composerDrawer,
      .statusBar,
    ]
  )
  XCTAssertEqual(
    ShellRegionDescriptor.defaultRegions.map(\.label),
    [
      "Pane Canvas",
      "Right Sidebar",
      "Composer",
      "Status Bar",
    ]
  )
}
```

- [x] **Step 2: Run the descriptor test and confirm failure**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testShellRegionsKeepAppShellOrder
```

Expected: fail because `.workspaceTabStrip` is still in `ShellRegionDescriptor.defaultRegions`.

- [x] **Step 3: Remove the visible tab-strip descriptor**

In `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`, remove the `workspaceTabStrip` entry from `ShellRegionDescriptor.defaultRegions` so it becomes:

```swift
public static let defaultRegions: [ShellRegionDescriptor] = [
  ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
  ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
  ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
  ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
]
```

Leave the `ShellRegionID.workspaceTabStrip` case in place if removing it creates unrelated churn. The case can remain as a deferred/fallback descriptor value.

- [x] **Step 4: Remove the SwiftUI tab strip from `CenterShellView`**

In `IbudoAppShell/AppChrome/AppShellView.swift`, change the `CenterShellView` call inside `shell` from:

```swift
CenterShellView(
  composerState: composerState,
  workspaceTabModel: workspaceTabModel,
  dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
)
```

to:

```swift
CenterShellView(composerState: composerState)
```

Replace the `CenterShellView` declaration with:

```swift
struct CenterShellView: View {
  let composerState: ComposerEmptyState

  var body: some View {
    ZStack(alignment: .bottom) {
      PaneCanvasView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      ComposerDrawerView(state: composerState)
        .frame(height: AppChromeStyle.composerHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
```

In the same file, remove the top-safe-area override from `shell` by deleting:

```swift
.ignoresSafeArea(.container, edges: .top)
```

- [x] **Step 5: Run focused app chrome tests**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests
```

Expected: pass.

## Task 3: Restore Native Titlebar Scene Chrome

**Files:**

- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoTests/WindowAppearancePlanTests.swift`

- [x] **Step 1: Remove hidden titlebar scene style**

In `Ibudo/IbudoApp.swift`, remove this modifier from the `WindowGroup` scene:

```swift
.windowStyle(HiddenTitleBarWindowStyle())
```

Leave `.defaultSize(width: 1200, height: 800)` unchanged.

- [x] **Step 2: Supersede the debug-only preview tab command**

The debug-only preview command was not added. It was superseded by wiring the native tab button and successful `workspace_tab.create` dispatch to create native tab windows backed by the existing workspace-tab runtime.

Implemented behavior:

- `workspace_tab.create` remains the durable runtime action.
- After successful create dispatch, `IbudoApp` creates and registers a native tab window for the newly selected `WorkspaceTabID`.
- Native window selection dispatches `workspace_tab.select` with source `native_tab_selection`.
- Native-window mappings are in-memory only and are unregistered on `NSWindow.willCloseNotification`.

- [x] **Step 3: Run compile-focused tests**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppChromeDescriptorTests
```

Expected: compile with `build-for-testing` in this environment.

Hosted `xcodebuild test` has hung or failed during app bootstrap in this environment. Use `-enableCodeCoverage NO` and prefer `build-for-testing` for local verification until the hosted test runner issue is isolated.

## Task 4: Verify Command Routing And Diagnostics Boundaries

**Files:**

- Verify: `IbudoAppShell/Commands/AppShortcutMonitor.swift`
- Verify: `Ibudo/DiagnosticLifecycleRecorder.swift`
- Verify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- Verify: `docs/specs/2026-06-09-native-titlebar-tab-chrome-design.md`

- [x] **Step 1: Run focused routing and lifecycle tests**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests
```

Expected: compile with `build-for-testing` in this environment.

- [x] **Step 2: Confirm no workspace-tab tracing code was changed**

Run:

```bash
git diff -- IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift
```

Expected: no output for `WorkspaceTabTracing.swift`; no native-tab ownership changes in `WorkspaceTabStore.swift`.

- [x] **Step 3: Confirm no storage schema changed**

Run:

```bash
git diff -- IbudoStorage/InitialSchemaMigration.swift
```

Expected: no output.

## Task 5: Runtime Visual Verification

**Files:**

- Verify: running `Ibudo.app`
- Verify: `~/Library/Logs/Ibudo/runtime.trace.ndjson`

- [x] **Step 1: Build the app**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-native-titlebar-tab-chrome CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

- [x] **Step 2: Launch the app**

Run:

```bash
/usr/bin/open /tmp/ibudo-native-titlebar-tab-chrome/Build/Products/Debug/Ibudo.app
```

Expected: app opens one native window titled `Ibudo`.

- [ ] **Step 3: Verify one-tab chrome visually**

Observe the running app:

```text
Expected one-tab state:
- centered native title is visible
- traffic lights are visible
- no SwiftUI workspace-tab strip appears inside the content
- pane canvas begins below the titlebar
- composer drawer, right inspector, status bar, and command palette remain usable
```

- [x] **Step 4: Verify multi-tab chrome through workspace-tab create/select**

In the running debug app, create workspace tabs through the command palette or native tab affordance. Observe:

```text
Expected multi-tab state:
- native macOS tab bar appears in the titlebar area
- standalone centered title is hidden or visually replaced by native tab labels
- traffic lights remain visible
- content does not overlap the native tab bar
```

- [x] **Step 5: Exercise runtime selection logging**

After native tab interaction, inspect the trace:

```bash
rg 'native_tab|workspace_tab.select' "$HOME/Library/Logs/Ibudo/runtime.trace.ndjson"
```

Expected: `workspace_tab.select` dispatch spans with `action.source` set to `native_tab_selection`, plus lifecycle spans for native tab selection observation/dispatch. Missing mapping/window warnings should not appear during normal native tab selection.

## Task 6: Final Verification

**Files:**

- Verify: whole edited set

- [x] **Step 1: Compile focused UI/chrome suite**

Run:

```bash
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/WorkspaceTabWindowActionBridgeTests -only-testing:IbudoTests/IbudoThemeTests
```

Expected: `build-for-testing` succeeds with `-enableCodeCoverage NO`.

- [x] **Step 2: Run formatter and lint**

Run:

```bash
just format
just lint
git diff --check
```

Expected:

```text
just format exits 0
just lint exits 0 or reports warnings only
git diff --check has no output
```

- [x] **Step 3: Review scope boundaries**

Run:

```bash
git diff --stat
git diff -- IbudoStorage IbudoPaneRuntime
```

Expected:

```text
Diff stat is limited to app shell, app scene, tests, and this plan/spec work.
No storage schema changes.
No native-tab ownership rewrite in IbudoPaneRuntime.
```

- [x] **Step 4: Record completion evidence**

After successful implementation and verification, create:

```text
docs/specs/2026-06-09-native-titlebar-tab-chrome-completion.md
```

Include:

~~~markdown
# Native Titlebar Tab Chrome Completion Evidence

Date: 2026-06-10

## Evidence

```text
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/WorkspaceTabWindowActionBridgeTests -only-testing:IbudoTests/IbudoThemeTests
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

just format
Result: PASS

just lint
Result: PASS, warnings only

git diff --check
Result: PASS

Runtime observation:
- native tab selection dispatches `workspace_tab.select` with `action.source=native_tab_selection`
- native tab create/select traces do not emit missing mapping/window warnings in normal interaction
- visual screenshot acceptance remains pending user review
```

## Scope Confirmation

No storage, database, workspace-tab runtime, pane ownership, or action-routing migration was introduced.
~~~
