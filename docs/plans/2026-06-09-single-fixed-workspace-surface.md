# Single Fixed Workspace Surface Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Present Ibudo as one predefined workspace with user-managed tabs, with no visible workspace sidebar or workspace/tab header hierarchy.

**Architecture:** Keep the existing workspace-tab runtime, action IDs, storage names, and trace names intact. Change only user-visible command copy, app chrome descriptors, and SwiftUI shell layout so the workspace concept remains internal and future-compatible.

**Tech Stack:** Swift, SwiftUI, XCTest, Xcode project `Ibudo.xcodeproj`, scheme `Ibudo`.

---

## Constraints

Do not commit unless the user explicitly asks. The repository instructions override the generic plan-template habit of adding commit steps.

## Files

- Modify: `IbudoCommands/ActionDescriptor.swift`
  - Change the user-visible raw value of `ActionCategory.workspaceTab` from `Workspace Tab` to `Tab`.
- Modify: `IbudoCommands/BuiltInActions.swift`
  - Change workspace-tab action titles to tab-only titles.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  - Remove default shell regions for workspace sidebar and context header.
  - Rename the tab-strip region label from `Workspace Tabs` to `Tabs`.
  - Remove the unused workspace header descriptor if no call sites remain.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  - Remove the context header row.
  - Remove the workspace sidebar column and resize handles.
  - Start the shell directly with `CenterShellView`.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  - Remove now-unused workspace sidebar and header views.
- Modify: `IbudoTests/Commands/WorkspaceTabActionTests.swift`
  - Update expected visible command titles and category raw value coverage.
- Modify: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
  - Assert the root-search row exposes `New Tab` and `Tab`.
- Modify: `IbudoTests/AppChromeDescriptorTests.swift`
  - Update expected shell region order.
- Modify: `docs/ibudo-product-brief.md`
  - State the current one-workspace product shape.

## Task 1: Command Copy

**Files:**

- Modify: `IbudoTests/Commands/WorkspaceTabActionTests.swift`
- Modify: `IbudoTests/Commands/ActionRootSearchSourceTests.swift`
- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`

- [ ] **Step 1: Update descriptor expectations first**

In `IbudoTests/Commands/WorkspaceTabActionTests.swift`, change the expected titles in `testBuiltInRegistryContainsWorkspaceTabActions`:

```swift
assertWorkspaceTabDescriptor(
  try XCTUnwrap(registry.descriptor(for: "workspace_tab.create")),
  title: "New Tab",
  context: .workspace,
  payloadFields: [:],
  mutatesSession: true
)
assertWorkspaceTabDescriptor(
  try XCTUnwrap(registry.descriptor(for: "workspace_tab.select")),
  title: "Select Tab",
  context: .workspaceTab,
  payloadFields: ["workspace_tab_id": .string],
  mutatesSession: false
)
assertWorkspaceTabDescriptor(
  try XCTUnwrap(registry.descriptor(for: "workspace_tab.rename")),
  title: "Rename Tab",
  context: .workspaceTab,
  payloadFields: ["title": .string, "workspace_tab_id": .string],
  mutatesSession: true
)
assertWorkspaceTabDescriptor(
  try XCTUnwrap(registry.descriptor(for: "workspace_tab.close")),
  title: "Close Tab",
  context: .workspaceTab,
  payloadFields: ["workspace_tab_id": .string],
  mutatesSession: true
)
```

In the helper, add a visible category assertion:

```swift
XCTAssertEqual(descriptor.category, .workspaceTab)
XCTAssertEqual(descriptor.category.rawValue, "Tab")
```

- [ ] **Step 2: Cover command-palette/root-search visible copy**

In `IbudoTests/Commands/ActionRootSearchSourceTests.swift`, extend `testWorkspaceTabCreateIsTheOnlyWorkspaceTabActionWithoutPayload`:

```swift
XCTAssertEqual(workspaceTabRows.map(\.id), ["action:workspace_tab.create"])
XCTAssertEqual(workspaceTabRows.first?.title, "New Tab")
XCTAssertEqual(workspaceTabRows.first?.subtitle, "Tab")
```

- [ ] **Step 3: Run the focused command tests and confirm they fail**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/WorkspaceTabActionTests -only-testing:IbudoTests/ActionRootSearchSourceTests
```

Expected: fail on old visible strings such as `New Workspace Tab` and `Workspace Tab`.

- [ ] **Step 4: Update command metadata**

In `IbudoCommands/ActionDescriptor.swift`, change:

```swift
case workspaceTab = "Workspace Tab"
```

to:

```swift
case workspaceTab = "Tab"
```

In `IbudoCommands/BuiltInActions.swift`, update workspace-tab descriptor titles:

```swift
descriptor(
  id: "workspace_tab.create",
  title: "New Tab",
  category: .workspaceTab,
  context: .workspace,
  sideEffects: [.mutatesSession],
  availability: { _ in .available },
  handler: actions.create
)
descriptor(
  id: "workspace_tab.select",
  title: "Select Tab",
  category: .workspaceTab,
  context: .workspaceTab,
  payloadSchema: workspaceTabIDPayloadSchema,
  availability: { _ in .available },
  handler: actions.select
)
descriptor(
  id: "workspace_tab.rename",
  title: "Rename Tab",
  category: .workspaceTab,
  context: .workspaceTab,
  payloadSchema: ActionPayloadSchema(fields: [
    "title": ActionPayloadField(.string),
    "workspace_tab_id": ActionPayloadField(.string),
  ]),
  sideEffects: [.mutatesSession],
  availability: { _ in .available },
  handler: actions.rename
)
descriptor(
  id: "workspace_tab.close",
  title: "Close Tab",
  category: .workspaceTab,
  context: .workspaceTab,
  payloadSchema: workspaceTabIDPayloadSchema,
  sideEffects: [.mutatesSession],
  availability: { _ in .available },
  handler: actions.close
)
```

- [ ] **Step 5: Re-run focused command tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/WorkspaceTabActionTests -only-testing:IbudoTests/ActionRootSearchSourceTests
```

Expected: both focused test classes pass.

## Task 2: Shell Region Contract

**Files:**

- Modify: `IbudoTests/AppChromeDescriptorTests.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`

- [ ] **Step 1: Update shell region test**

In `IbudoTests/AppChromeDescriptorTests.swift`, change `testShellRegionsKeepAppShellOrder` to:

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
      "Tabs",
      "Pane Canvas",
      "Right Sidebar",
      "Composer",
      "Status Bar",
    ]
  )
}
```

- [ ] **Step 2: Run the focused descriptor test and confirm it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppChromeDescriptorTests
```

Expected: fail because default regions still include `workspaceSidebar` and `contextHeader`.

- [ ] **Step 3: Update shell descriptors**

In `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`, change `ShellRegionID` to:

```swift
enum ShellRegionID: String, CaseIterable, Equatable {
  case workspaceTabStrip
  case paneCanvas
  case rightSidebar
  case composerDrawer
  case statusBar
}
```

Change `ShellRegionDescriptor.defaultRegions` to:

```swift
static let defaultRegions: [ShellRegionDescriptor] = [
  ShellRegionDescriptor(id: .workspaceTabStrip, label: "Tabs"),
  ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
  ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
  ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
  ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
]
```

Remove `WorkspaceHeaderDescriptor` from this file if no call sites remain after Task 3:

```swift
struct WorkspaceHeaderDescriptor: Equatable {
  let workspaceLabel = "workspace"
  let tabTitle: String
}
```

- [ ] **Step 4: Re-run the focused descriptor test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppChromeDescriptorTests
```

Expected: pass unless Task 3 compile work is needed first.

## Task 3: Remove Workspace Sidebar And Header UI

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`

- [ ] **Step 1: Simplify shell layout**

In `IbudoAppShell/AppChrome/AppShellView.swift`, replace the `shell` body with:

```swift
private var shell: some View {
  VStack(spacing: 0) {
    CenterShellView(
      composerState: composerState,
      workspaceTabModel: workspaceTabModel,
      dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
    )

    StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
      .frame(height: AppChromeStyle.statusBarHeight)
  }
  .foregroundStyle(IbudoTheme.foreground)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .ignoresSafeArea(.container, edges: .top)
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

- [ ] **Step 2: Delete unused workspace views**

In `IbudoAppShell/AppChrome/AppShellRegions.swift`, remove these view structs:

- `WorkspaceSidebarView`
- `TitlebarSidebarRegion`
- `WorkspaceHeaderTitle`
- `ContextHeaderView`

Keep `WorkspaceTabStripView`, `PaneCanvasView`, `RightSidebarView`, `StatusBarView`, and shared helpers.

- [ ] **Step 3: Search for stale call sites**

Run:

```bash
rg -n "WorkspaceSidebarView|TitlebarSidebarRegion|WorkspaceHeaderTitle|ContextHeaderView|WorkspaceHeaderDescriptor|workspaceSidebar|contextHeader" Ibudo IbudoAppShell IbudoTests
```

Expected: no matches except intentionally retained historical docs if the search is widened outside source/test directories.

- [ ] **Step 4: Build**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: build succeeds.

## Task 4: Product Docs

**Files:**

- Modify: `docs/ibudo-product-brief.md`

- [ ] **Step 1: Update core principle wording**

In `docs/ibudo-product-brief.md`, change:

```markdown
- Workspaces save layout and app state, not a single bound project directory.
```

to:

```markdown
- Ibudo currently presents one predefined workspace; tabs save layout and app state inside it.
- Future user-managed workspaces should not be bound to a single project directory.
```

- [ ] **Step 2: Update product shape wording**

In the `Product Shape` section, change:

```markdown
- Workspace list
- Tabs
```

to:

```markdown
- One predefined workspace
- Tabs inside that workspace
```

- [ ] **Step 3: Add a scoped future-workspace note**

In `Non-Goals For Now`, add:

```markdown
- User-managed multiple workspaces
```

- [ ] **Step 4: Verify docs mention the current product clearly**

Run:

```bash
rg -n "predefined workspace|multiple workspaces|Workspace list|Workspaces save" docs/ibudo-product-brief.md docs/specs/2026-06-09-single-fixed-workspace-surface-design.md
```

Expected: product brief and spec both describe one predefined workspace now, and the old `Workspace list` / `Workspaces save` copy no longer appears in `docs/ibudo-product-brief.md`.

## Task 5: Full Verification

**Files:**

- No source edits.

- [ ] **Step 1: Format**

Run:

```bash
just format
```

Expected: formatter completes without errors.

- [ ] **Step 2: Lint**

Run:

```bash
just lint
```

Expected: lint succeeds.

- [ ] **Step 3: Test**

Run:

```bash
just test
```

Expected: all tests pass.

- [ ] **Step 4: Build**

Run:

```bash
just build
```

Expected: build succeeds.

- [ ] **Step 5: Manual product check**

Run:

```bash
just run
```

Expected visible behavior:

- no left workspace sidebar
- no workspace/tab breadcrumb header
- tab strip remains visible at the top of the content area
- plus button still creates a tab
- selecting existing tabs still works
- right inspector, pane canvas, composer, and status bar still render

If `just run` opens the app outside the sandbox, request approval before running it.
