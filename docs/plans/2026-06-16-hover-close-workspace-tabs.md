# Hover Close Workspace Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a hover-only X affordance before each closable Ibudo-owned workspace tab title.

**Architecture:** Keep the current app-managed titlebar accessory tab chrome. Add close dispatch support to `WorkspaceTabStripModel`, keep hover/visibility rules in a small descriptor, and extract a focused `WorkspaceTabButton` view from `WorkspaceTabStripView`.

**Tech Stack:** Swift, SwiftUI, AppKit titlebar accessory hosting, XCTest, `xcodebuild test` with `-enableCodeCoverage NO`.

---

## File Structure

- Modify `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  - Add a pure `WorkspaceTabCloseChromeDescriptor`.
  - Add `WorkspaceTabStripModel.closeTab(_:dispatch:)`.
- Modify `IbudoAppShell/AppChrome/AppShellRegions.swift`
  - Extract `WorkspaceTabButton`.
  - Render a fixed close slot before the title.
  - Dispatch `workspace_tab.close` from the close slot.
- Modify `IbudoTests/AppChromeDescriptorTests.swift`
  - Cover hover visibility and single-tab close suppression.
  - Cover close action request construction.

## Task 1: Model Close Dispatch

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Test: `IbudoTests/AppChromeDescriptorTests.swift`

- [ ] **Step 1: Write the failing close-dispatch test**

Add this test to `AppChromeDescriptorTests`:

```swift
func testCloseDispatchEmitsWorkspaceTabCloseActionWithID() {
  let model = WorkspaceTabStripModel(
    tabs: [
      WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true),
      WorkspaceTabStripItem(id: "tab-2", index: 2, title: "API", isSelected: false),
    ],
    selectedTabID: "tab-1"
  )
  var request: ActionRequest?

  _ = model.closeTab(
    "tab-2",
    dispatch: {
      request = $0
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    })

  XCTAssertEqual(request?.id, "workspace_tab.close")
  XCTAssertEqual(request?.payload["workspace_tab_id"], .string("tab-2"))
}
```

- [ ] **Step 2: Run the focused failing test**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-task-1-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testCloseDispatchEmitsWorkspaceTabCloseActionWithID
```

Expected: fail because `WorkspaceTabStripModel` has no `closeTab(_:dispatch:)`.

- [ ] **Step 3: Add the model helper**

Add this method inside `WorkspaceTabStripModel` in `AppChromeDescriptors.swift`, next to `createTab` and `selectTab`:

```swift
public func closeTab(
  _ id: WorkspaceTabID,
  dispatch: (ActionRequest) -> ActionDispatchResult
) -> ActionDispatchResult {
  dispatch(
    ActionRequest(
      id: "workspace_tab.close",
      payload: ["workspace_tab_id": .string(id.rawValue)]
    )
  )
}
```

- [ ] **Step 4: Run the focused passing test**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-task-1-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testCloseDispatchEmitsWorkspaceTabCloseActionWithID
```

Expected: `** TEST SUCCEEDED **`.

## Task 2: Close Affordance Visibility Rules

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Test: `IbudoTests/AppChromeDescriptorTests.swift`

- [ ] **Step 1: Write descriptor tests**

Add these tests to `AppChromeDescriptorTests`:

```swift
func testWorkspaceTabCloseChromeShowsOnlyWhenHoveredAndClosable() {
  XCTAssertEqual(
    WorkspaceTabCloseChromeDescriptor(isHovered: false, isOnlyTab: false),
    WorkspaceTabCloseChromeDescriptor(
      reservesSlot: true,
      showsSymbol: false
    )
  )

  XCTAssertEqual(
    WorkspaceTabCloseChromeDescriptor(isHovered: true, isOnlyTab: false),
    WorkspaceTabCloseChromeDescriptor(
      reservesSlot: true,
      showsSymbol: true
    )
  )
}

func testWorkspaceTabCloseChromeDisablesLastTabClose() {
  XCTAssertEqual(
    WorkspaceTabCloseChromeDescriptor(isHovered: true, isOnlyTab: true),
    WorkspaceTabCloseChromeDescriptor(
      reservesSlot: false,
      showsSymbol: false
    )
  )
}
```

- [ ] **Step 2: Run the focused failing tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-task-2-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testWorkspaceTabCloseChromeShowsOnlyWhenHoveredAndClosable -only-testing:IbudoTests/AppChromeDescriptorTests/testWorkspaceTabCloseChromeDisablesLastTabClose
```

Expected: fail because `WorkspaceTabCloseChromeDescriptor` does not exist.

- [ ] **Step 3: Add the pure descriptor**

Add this type to `AppChromeDescriptors.swift` after `WorkspaceTabChromeDescriptor`:

```swift
struct WorkspaceTabCloseChromeDescriptor: Equatable {
  let reservesSlot: Bool
  let showsSymbol: Bool

  init(isHovered: Bool, isOnlyTab: Bool) {
    self.init(
      reservesSlot: !isOnlyTab,
      showsSymbol: isHovered && !isOnlyTab
    )
  }

  init(reservesSlot: Bool, showsSymbol: Bool) {
    self.reservesSlot = reservesSlot
    self.showsSymbol = showsSymbol
  }
}
```

- [ ] **Step 4: Run the focused passing tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-task-2-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests/testWorkspaceTabCloseChromeShowsOnlyWhenHoveredAndClosable -only-testing:IbudoTests/AppChromeDescriptorTests/testWorkspaceTabCloseChromeDisablesLastTabClose
```

Expected: `** TEST SUCCEEDED **`.

## Task 3: Titlebar Tab Button Refactor

**Files:**

- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`

- [ ] **Step 1: Extract `WorkspaceTabButton`**

In `AppShellRegions.swift`, replace the `ForEach(model.tabs)` body inside `WorkspaceTabStripView` with:

```swift
ForEach(model.tabs) { tab in
  WorkspaceTabButton(
    tab: tab,
    isOnlyTab: model.tabs.count == 1,
    selectTab: {
      _ = model.selectTab(
        tab.id,
        dispatch: dispatchAction
      )
    },
    closeTab: {
      _ = model.closeTab(
        tab.id,
        dispatch: dispatchAction
      )
    }
  )
}
```

Add this new private view below `WorkspaceTabStripView`:

```swift
private struct WorkspaceTabButton: View {
  let tab: WorkspaceTabStripItem
  let isOnlyTab: Bool
  let selectTab: () -> Void
  let closeTab: () -> Void
  @State private var isHovered = false

  var body: some View {
    let chrome = WorkspaceTabChromeDescriptor(isSelected: tab.isSelected)
    let closeChrome = WorkspaceTabCloseChromeDescriptor(
      isHovered: isHovered,
      isOnlyTab: isOnlyTab
    )

    HStack(spacing: 4) {
      if closeChrome.reservesSlot {
        if closeChrome.showsSymbol {
          Button(action: closeTab) {
            Image(systemName: "xmark")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(width: 14, height: 14)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close \(tab.title)")
        } else {
          Color.clear
            .frame(width: 14, height: 14)
        }
      }

      Button(action: selectTab) {
        Text(tab.title)
          .font(
            AppChromeStyle.labelFont(
              size: AppChromeStyle.workspaceTabTitleFontSize
            )
          )
          .foregroundStyle(
            tab.isSelected
              ? AppChromeStyle.selectedText
              : AppChromeStyle.secondaryText
          )
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .frame(
      minWidth: AppChromeStyle.workspaceTabMinimumWidth,
      height: AppChromeStyle.tabStripHeight
    )
    .padding(.horizontal, 8)
    .background(
      chrome.hasBackground
        ? AppChromeStyle.selectedTabFill
        : Color.clear
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .pointingHandCursor()
  }
}
```

- [ ] **Step 2: Run focused shell/model tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-task-3-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests
```

Expected: `** TEST SUCCEEDED **`.

## Task 4: Focused Verification

**Files:**

- No required source changes unless verification exposes a real defect.

- [ ] **Step 1: Run focused automated tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-hover-close-tabs-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/WindowAppearancePlanTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 2: Check formatting and whitespace**

Run:

```sh
git diff --check
```

Expected: no output.

## Self-Review Notes

- Scope is limited to Ibudo-owned titlebar accessory tabs.
- No native macOS tab-bar customization is part of this plan.
- Last-tab close behavior stays owned by `WorkspaceTabStore`; the UI also hides the close affordance for the one-tab state.
- No persistence, terminal runtime, pane close, or session restore behavior changes are required.
