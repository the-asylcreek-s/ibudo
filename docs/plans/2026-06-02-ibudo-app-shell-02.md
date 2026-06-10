# Ibudo App Shell 02 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the skeleton card with Ibudo's first real native main-window chrome while keeping product state and pane runtime deferred.

**Architecture:** Add pure shell descriptors first, then compose SwiftUI region views from those descriptors. Keep all state view-local or static, preserve the existing AppKit window boundary, and avoid Bonsplit, storage, restore, command routing, and fake product data.

**Tech Stack:** Swift 6, SwiftUI, AppKit, XCTest, Xcode macOS app target.

---

## Source Layout

Create or modify these files:

| File | Responsibility |
| --- | --- |
| `Ibudo/AppChromeDescriptors.swift` | Pure shell region, right-sidebar mode, and composer empty-state values. |
| `Ibudo/AppChromeStyle.swift` | Static spacing, sizing, typography, and shell color helpers derived from `IbudoTheme`. |
| `Ibudo/AppShellView.swift` | Top-level shell layout for left sidebar, center stack, right sidebar, composer, and status bar. |
| `Ibudo/AppShellRegions.swift` | Focused SwiftUI region views used by `AppShellView`. |
| `Ibudo/MainWindowView.swift` | Preserve background/window accessor and mount `AppShellView`. |
| `Ibudo.xcodeproj/project.pbxproj` | Add new source and test files to the app and test targets. |
| `IbudoTests/AppChromeDescriptorTests.swift` | Tests for region order, sidebar modes, width bounds, and composer empty target state. |

Do not commit unless the user explicitly asks.

## Project Wiring IDs

Use these unused Xcode project IDs for deterministic edits:

| Object | ID |
| --- | --- |
| `AppChromeDescriptors.swift` file ref | `000000000000000000000080` |
| `AppChromeStyle.swift` file ref | `000000000000000000000081` |
| `AppShellView.swift` file ref | `000000000000000000000082` |
| `AppShellRegions.swift` file ref | `000000000000000000000083` |
| `AppChromeDescriptorTests.swift` file ref | `000000000000000000000084` |
| `AppChromeDescriptors.swift in Sources` | `000000000000000000000085` |
| `AppChromeStyle.swift in Sources` | `000000000000000000000086` |
| `AppShellView.swift in Sources` | `000000000000000000000087` |
| `AppShellRegions.swift in Sources` | `000000000000000000000088` |
| `AppChromeDescriptorTests.swift in Sources` | `000000000000000000000089` |

---

### Task 1: Add Pure App Chrome Descriptors

**Files:**

- Create: `Ibudo/AppChromeDescriptors.swift`
- Create: `IbudoTests/AppChromeDescriptorTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add descriptor tests**

Create `IbudoTests/AppChromeDescriptorTests.swift`:

```swift
import XCTest
@testable import Ibudo

final class AppChromeDescriptorTests: XCTestCase {
    func testShellRegionsKeepAppShellOrder() {
        XCTAssertEqual(
            ShellRegionDescriptor.defaultRegions.map(\.id),
            [
                .workspaceSidebar,
                .contextHeader,
                .workspaceTabStrip,
                .paneCanvas,
                .rightSidebar,
                .composerDrawer,
                .statusBar,
            ]
        )
    }

    func testRightSidebarModesKeepStableOrderAndDefault() {
        XCTAssertEqual(RightSidebarModeDescriptor.defaultMode.id, .files)
        XCTAssertEqual(
            RightSidebarModeDescriptor.defaultModes.map(\.id),
            [.files, .git, .snippets, .ports, .activity, .ssh]
        )
        XCTAssertEqual(
            RightSidebarModeDescriptor.defaultModes.map(\.label),
            ["Files", "Git", "Snippets", "Ports", "Activity", "SSH"]
        )
    }

    func testRightSidebarModesDeclareContextStrategies() {
        let strategies = Dictionary(
            uniqueKeysWithValues: RightSidebarModeDescriptor.defaultModes.map { ($0.id, $0.contextStrategy) }
        )

        XCTAssertEqual(strategies[.files], .terminalLike)
        XCTAssertEqual(strategies[.git], .terminalLike)
        XCTAssertEqual(strategies[.snippets], .appGlobal)
        XCTAssertEqual(strategies[.ports], .localMachine)
        XCTAssertEqual(strategies[.activity], .workspace)
        XCTAssertEqual(strategies[.ssh], .appGlobal)
    }

    func testRightSidebarWidthBoundsAreDesktopSized() {
        let files = RightSidebarModeDescriptor.defaultMode

        XCTAssertEqual(files.minimumWidth, 240)
        XCTAssertEqual(files.defaultWidth, 300)
        XCTAssertEqual(files.maximumWidth, 380)
        XCTAssertLessThanOrEqual(files.minimumWidth, files.defaultWidth)
        XCTAssertLessThanOrEqual(files.defaultWidth, files.maximumWidth)
    }

    func testComposerEmptyStateDisablesSendWithoutTerminalTarget() {
        let state = ComposerEmptyState.noTerminalTarget

        XCTAssertEqual(state.targetLabel, "No terminal target")
        XCTAssertEqual(state.detail, "Focus a terminal or SSH pane to enable send.")
        XCTAssertFalse(state.canSend)
    }
}
```

- [ ] **Step 2: Wire the test file into the Xcode project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

```text
/* PBXBuildFile section */
000000000000000000000089 /* AppChromeDescriptorTests.swift in Sources */ = {isa = PBXBuildFile; fileRef = 000000000000000000000084 /* AppChromeDescriptorTests.swift */; };

/* PBXFileReference section */
000000000000000000000084 /* AppChromeDescriptorTests.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppChromeDescriptorTests.swift; sourceTree = "<group>"; };

/* IbudoTests PBXGroup children */
000000000000000000000084 /* AppChromeDescriptorTests.swift */,

/* IbudoTests PBXSourcesBuildPhase files */
000000000000000000000089 /* AppChromeDescriptorTests.swift in Sources */,
```

- [ ] **Step 3: Run the descriptor tests and verify they fail**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppChromeDescriptorTests CODE_SIGNING_ALLOWED=NO
```

Expected: FAIL with missing `ShellRegionDescriptor`, `RightSidebarModeDescriptor`, or `ComposerEmptyState`.

- [ ] **Step 4: Add the descriptor implementation**

Create `Ibudo/AppChromeDescriptors.swift`:

```swift
enum ShellRegionID: String, CaseIterable, Equatable {
    case workspaceSidebar
    case contextHeader
    case workspaceTabStrip
    case paneCanvas
    case rightSidebar
    case composerDrawer
    case statusBar
}

struct ShellRegionDescriptor: Equatable {
    let id: ShellRegionID
    let label: String

    static let defaultRegions: [ShellRegionDescriptor] = [
        ShellRegionDescriptor(id: .workspaceSidebar, label: "Workspaces"),
        ShellRegionDescriptor(id: .contextHeader, label: "Context Header"),
        ShellRegionDescriptor(id: .workspaceTabStrip, label: "Workspace Tabs"),
        ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
        ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
        ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
        ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
    ]
}

enum RightSidebarModeID: String, CaseIterable, Equatable {
    case files
    case git
    case snippets
    case ports
    case activity
    case ssh
}

enum PanelContextStrategy: Equatable {
    case terminalLike
    case appGlobal
    case localMachine
    case workspace
}

struct RightSidebarModeDescriptor: Equatable, Identifiable {
    let id: RightSidebarModeID
    let label: String
    let symbolName: String
    let contextStrategy: PanelContextStrategy
    let unavailableTitle: String
    let unavailableDetail: String
    let minimumWidth: Double
    let defaultWidth: Double
    let maximumWidth: Double

    static let defaultModes: [RightSidebarModeDescriptor] = [
        RightSidebarModeDescriptor(
            id: .files,
            label: "Files",
            symbolName: "folder",
            contextStrategy: .terminalLike,
            unavailableTitle: "No terminal context",
            unavailableDetail: "Focus a terminal or SSH pane to browse files.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .git,
            label: "Git",
            symbolName: "point.3.connected.trianglepath.dotted",
            contextStrategy: .terminalLike,
            unavailableTitle: "No repo context",
            unavailableDetail: "Focus a terminal pane inside a Git repository.",
            minimumWidth: 260,
            defaultWidth: 320,
            maximumWidth: 420
        ),
        RightSidebarModeDescriptor(
            id: .snippets,
            label: "Snippets",
            symbolName: "text.quote",
            contextStrategy: .appGlobal,
            unavailableTitle: "Snippets storage pending",
            unavailableDetail: "Snippet data arrives after storage is implemented.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .ports,
            label: "Ports",
            symbolName: "network",
            contextStrategy: .localMachine,
            unavailableTitle: "Port detection pending",
            unavailableDetail: "Local port scanning is implemented in a later task.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .activity,
            label: "Activity",
            symbolName: "waveform.path.ecg",
            contextStrategy: .workspace,
            unavailableTitle: "Diagnostics store pending",
            unavailableDetail: "Activity events arrive after diagnostics storage exists.",
            minimumWidth: 260,
            defaultWidth: 320,
            maximumWidth: 420
        ),
        RightSidebarModeDescriptor(
            id: .ssh,
            label: "SSH",
            symbolName: "lock.rectangle.stack",
            contextStrategy: .appGlobal,
            unavailableTitle: "SSH profile loading pending",
            unavailableDetail: "SSH host discovery is implemented in a later task.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
    ]

    static let defaultMode = defaultModes[0]
}

struct ComposerEmptyState: Equatable {
    let targetLabel: String
    let detail: String
    let canSend: Bool

    static let noTerminalTarget = ComposerEmptyState(
        targetLabel: "No terminal target",
        detail: "Focus a terminal or SSH pane to enable send.",
        canSend: false
    )
}
```

- [ ] **Step 5: Wire the descriptor file into the Xcode project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

```text
/* PBXBuildFile section */
000000000000000000000085 /* AppChromeDescriptors.swift in Sources */ = {isa = PBXBuildFile; fileRef = 000000000000000000000080 /* AppChromeDescriptors.swift */; };

/* PBXFileReference section */
000000000000000000000080 /* AppChromeDescriptors.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppChromeDescriptors.swift; sourceTree = "<group>"; };

/* Ibudo PBXGroup children */
000000000000000000000080 /* AppChromeDescriptors.swift */,

/* Ibudo PBXSourcesBuildPhase files */
000000000000000000000085 /* AppChromeDescriptors.swift in Sources */,
```

- [ ] **Step 6: Run the descriptor tests and verify they pass**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppChromeDescriptorTests CODE_SIGNING_ALLOWED=NO
```

Expected: PASS.

Review checkpoint: pure shell descriptors exist, compile, and do not depend on SwiftUI, storage, Bonsplit, or product state.

---

### Task 2: Add Static Shell Style Tokens

**Files:**

- Create: `Ibudo/AppChromeStyle.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add static shell style values**

Create `Ibudo/AppChromeStyle.swift`:

```swift
import SwiftUI

enum AppChromeStyle {
    static let windowMinWidth: CGFloat = 1100
    static let windowMinHeight: CGFloat = 720
    static let workspaceSidebarWidth: CGFloat = 168
    static let contextHeaderHeight: CGFloat = 46
    static let tabStripHeight: CGFloat = 38
    static let composerHeight: CGFloat = 116
    static let statusBarHeight: CGFloat = 28
    static let regionCornerRadius: CGFloat = 6
    static let regionSpacing: CGFloat = 1
    static let controlHeight: CGFloat = 26
    static let toolbarIconSize: CGFloat = 14
    static let outerPadding: CGFloat = 10
    static let innerPadding: CGFloat = 12

    static let windowOverlay = IbudoTheme.foreground.opacity(0.10)
    static let regionFill = IbudoTheme.background.opacity(0.52)
    static let regionRaisedFill = IbudoTheme.background.opacity(0.68)
    static let selectedFill = IbudoTheme.accent.opacity(0.20)
    static let unavailableFill = IbudoTheme.foreground.opacity(0.055)

    static func labelFont(size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        IbudoTheme.swiftUIFont(size: size, weight: weight)
    }

    static func bodyFont(size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        IbudoTheme.swiftUIFont(size: size, weight: weight)
    }

    static func titleFont(size: CGFloat = 14, weight: Font.Weight = .semibold) -> Font {
        IbudoTheme.swiftUIFont(size: size, weight: weight)
    }
}
```

- [ ] **Step 2: Wire the style file into the Xcode project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

```text
/* PBXBuildFile section */
000000000000000000000086 /* AppChromeStyle.swift in Sources */ = {isa = PBXBuildFile; fileRef = 000000000000000000000081 /* AppChromeStyle.swift */; };

/* PBXFileReference section */
000000000000000000000081 /* AppChromeStyle.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppChromeStyle.swift; sourceTree = "<group>"; };

/* Ibudo PBXGroup children */
000000000000000000000081 /* AppChromeStyle.swift */,

/* Ibudo PBXSourcesBuildPhase files */
000000000000000000000086 /* AppChromeStyle.swift in Sources */,
```

- [ ] **Step 3: Build to verify style tokens compile**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: PASS.

Review checkpoint: sizing and color values are static shell tokens, not persisted settings.

---

### Task 3: Compose The Main App Shell

**Files:**

- Create: `Ibudo/AppShellView.swift`
- Create: `Ibudo/AppShellRegions.swift`
- Modify: `Ibudo/MainWindowView.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add the shell layout view**

Create `Ibudo/AppShellView.swift`:

```swift
import SwiftUI

struct AppShellView: View {
    private let sidebarModes = RightSidebarModeDescriptor.defaultModes
    private let activeSidebarMode = RightSidebarModeDescriptor.defaultMode
    private let composerState = ComposerEmptyState.noTerminalTarget

    var body: some View {
        HStack(spacing: AppChromeStyle.regionSpacing) {
            WorkspaceSidebarView()
                .frame(width: AppChromeStyle.workspaceSidebarWidth)

            VStack(spacing: AppChromeStyle.regionSpacing) {
                ContextHeaderView()
                    .frame(height: AppChromeStyle.contextHeaderHeight)

                WorkspaceTabStripView()
                    .frame(height: AppChromeStyle.tabStripHeight)

                PaneCanvasView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ComposerDrawerView(state: composerState)
                    .frame(height: AppChromeStyle.composerHeight)

                StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
                    .frame(height: AppChromeStyle.statusBarHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            RightSidebarView(modes: sidebarModes, activeMode: activeSidebarMode)
                .frame(
                    minWidth: activeSidebarMode.minimumWidth,
                    idealWidth: activeSidebarMode.defaultWidth,
                    maxWidth: activeSidebarMode.maximumWidth
                )
        }
        .padding(AppChromeStyle.outerPadding)
        .foregroundStyle(IbudoTheme.foreground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
```

- [ ] **Step 2: Add focused region views**

Create `Ibudo/AppShellRegions.swift`:

```swift
import SwiftUI

struct WorkspaceSidebarView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(IbudoTheme.accent)
                    .frame(width: 7, height: 24)

                Text("Ibudo")
                    .font(AppChromeStyle.titleFont(size: 18))
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("Workspaces", systemImage: "rectangle.stack")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(0.72))

                ShellPill(title: "Current", subtitle: "Shell preview", isSelected: true)
            }

            Spacer(minLength: 0)
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ContextHeaderView: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.split.2x2")
                .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
                .foregroundStyle(IbudoTheme.accent)

            Text("Workspace")
            Text(">")
                .foregroundStyle(IbudoTheme.foreground.opacity(0.42))
            Text("Tab")

            Spacer(minLength: 0)

            Text("No cwd")
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))
        }
        .font(AppChromeStyle.bodyFont(size: 13, weight: .medium))
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct WorkspaceTabStripView: View {
    var body: some View {
        HStack(spacing: 8) {
            ShellTab(title: "Shell", isSelected: true)
            Spacer(minLength: 0)
            Image(systemName: "plus")
                .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .semibold))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.42))
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct PaneCanvasView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.split.3x1")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(IbudoTheme.accent)

            Text("Pane runtime pending")
                .font(AppChromeStyle.titleFont(size: 16))

            Text("Bonsplit, terminal, browser, file preview, and Changes panes are implemented in later tasks.")
                .font(AppChromeStyle.bodyFont(size: 13))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.64))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct RightSidebarView: View {
    let modes: [RightSidebarModeDescriptor]
    let activeMode: RightSidebarModeDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Right Sidebar")
                .font(AppChromeStyle.labelFont())
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))

            HStack(spacing: 6) {
                ForEach(modes) { mode in
                    Image(systemName: mode.symbolName)
                        .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
                        .foregroundStyle(mode.id == activeMode.id ? IbudoTheme.accent : IbudoTheme.foreground.opacity(0.48))
                        .frame(width: AppChromeStyle.controlHeight, height: AppChromeStyle.controlHeight)
                        .background(mode.id == activeMode.id ? AppChromeStyle.selectedFill : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
                }
            }

            Divider()
                .overlay(IbudoTheme.foreground.opacity(0.12))

            Text(activeMode.label)
                .font(AppChromeStyle.titleFont(size: 15))

            UnavailableStateView(title: activeMode.unavailableTitle, detail: activeMode.unavailableDetail)

            Spacer(minLength: 0)
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ComposerDrawerView: View {
    let state: ComposerEmptyState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(state.targetLabel, systemImage: "paperplane")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(0.64))

                Spacer(minLength: 0)

                Text("Send")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(state.canSend ? 0.88 : 0.34))
                    .padding(.horizontal, 10)
                    .frame(height: AppChromeStyle.controlHeight)
                    .background(AppChromeStyle.unavailableFill)
                    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
            }

            Text(state.detail)
                .font(AppChromeStyle.bodyFont(size: 13))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))

            RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius)
                .stroke(IbudoTheme.foreground.opacity(0.10), lineWidth: 1)
                .frame(height: 34)
                .overlay(
                    Text("Composer input pending terminal target")
                        .font(AppChromeStyle.bodyFont(size: 13))
                        .foregroundStyle(IbudoTheme.foreground.opacity(0.36))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                )
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct StatusBarView: View {
    let modes: [RightSidebarModeDescriptor]
    let activeMode: RightSidebarModeDescriptor

    var body: some View {
        HStack(spacing: 10) {
            Text("Shell ready")
                .font(AppChromeStyle.labelFont(size: 11))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.62))

            Spacer(minLength: 0)

            ForEach(modes) { mode in
                Image(systemName: mode.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(mode.id == activeMode.id ? IbudoTheme.accent : IbudoTheme.foreground.opacity(0.44))
                    .frame(width: 22, height: 20)
            }
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ShellPill: View {
    let title: String
    let subtitle: String
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            Text(subtitle)
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.54))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(isSelected ? AppChromeStyle.selectedFill : AppChromeStyle.unavailableFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct ShellTab: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        Text(title)
            .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct UnavailableStateView: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
            Text(detail)
                .font(AppChromeStyle.bodyFont(size: 12))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(AppChromeStyle.unavailableFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct ShellRegionBorder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius)
            .stroke(AppChromeStyle.windowOverlay, lineWidth: 1)
    }
}
```

- [ ] **Step 3: Wire shell view files into the Xcode project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

```text
/* PBXBuildFile section */
000000000000000000000087 /* AppShellView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 000000000000000000000082 /* AppShellView.swift */; };
000000000000000000000088 /* AppShellRegions.swift in Sources */ = {isa = PBXBuildFile; fileRef = 000000000000000000000083 /* AppShellRegions.swift */; };

/* PBXFileReference section */
000000000000000000000082 /* AppShellView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppShellView.swift; sourceTree = "<group>"; };
000000000000000000000083 /* AppShellRegions.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppShellRegions.swift; sourceTree = "<group>"; };

/* Ibudo PBXGroup children */
000000000000000000000082 /* AppShellView.swift */,
000000000000000000000083 /* AppShellRegions.swift */,

/* Ibudo PBXSourcesBuildPhase files */
000000000000000000000087 /* AppShellView.swift in Sources */,
000000000000000000000088 /* AppShellRegions.swift in Sources */,
```

- [ ] **Step 4: Replace the skeleton card with the app shell**

Modify `Ibudo/MainWindowView.swift` to:

```swift
import AppKit
import SwiftUI

struct MainWindowView: View {
    let onWindowResolved: (NSWindow) -> Void

    var body: some View {
        ZStack {
            WindowMaterialBackground()
                .ignoresSafeArea()

            IbudoTheme.background
                .opacity(IbudoTheme.backgroundOpacity)
                .ignoresSafeArea()

            AppShellView()
        }
        .frame(minWidth: AppChromeStyle.windowMinWidth, minHeight: AppChromeStyle.windowMinHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.clear, for: .window)
        .background(WindowAccessor(onResolve: onWindowResolved))
    }
}

struct WindowMaterialBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .hudWindow
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}
```

- [ ] **Step 5: Run app tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: PASS.

Review checkpoint: the shell renders from static descriptors, and `MainWindowView` still owns only background, frame, and window resolution.

---

### Task 4: Verify Build, Launch, And Visual Non-Overlap

**Files:**

- Modify after verification: `docs/specs/2026-06-02-ibudo-app-shell-02-completion.md`

- [ ] **Step 1: Build the app into a clean derived data directory**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-02-derived CODE_SIGNING_ALLOWED=NO
```

Expected: PASS.

- [ ] **Step 2: Launch the built app**

Run:

```bash
open /tmp/ibudo-app-shell-02-derived/Build/Products/Debug/Ibudo.app
```

Expected: one native window titled `Ibudo` opens.

- [ ] **Step 3: Observe shell regions**

Confirm visually:

```text
Left workspace sidebar is visible.
Context header is visible.
Workspace tab strip is visible.
Pane canvas is central and dominant.
Right sidebar is visible.
Composer drawer is visible.
Status bar is visible.
No region overlaps another at the default desktop size.
No fake file paths, repos, branches, terminal panes, snippets, or activity rows are shown.
```

- [ ] **Step 4: Verify lifecycle logs remain observable**

Close the window, then quit the app.

Expected lifecycle events:

```text
app.did_finish_launching
window.main.did_close
app.will_terminate
```

- [ ] **Step 5: Record completion evidence**

Create `docs/specs/2026-06-02-ibudo-app-shell-02-completion.md`:

````markdown
# Ibudo App Shell 02 Completion Evidence

Date: 2026-06-02

## Evidence

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-02-derived CODE_SIGNING_ALLOWED=NO
Result: PASS

Runtime launch:
/tmp/ibudo-app-shell-02-derived/Build/Products/Debug/Ibudo.app opened one native window titled Ibudo.

Lifecycle log observations:
app.did_finish_launching
window.main.did_close
app.will_terminate

Visual observation:
Workspace sidebar, context header, tab strip, pane canvas, right sidebar, composer drawer, and status bar rendered without content overlap at the default desktop size.
```

## Scope Confirmation

The shell rendered polished inert app chrome with truthful empty and unavailable states.

No Bonsplit integration, workspace model, tab model, terminal runtime, SSH runtime, browser pane, file preview pane, Changes pane, storage, restore, command registry, keymaps, sidebar data, panel retargeting, composer send behavior, settings, or legacy private compositor blur was added.
````

Review checkpoint: completion evidence is factual and based on observed commands/runtime behavior.

---

## Final Verification

- [ ] Run all tests:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: PASS.

- [ ] Check changed files:

```bash
git status --short
```

Expected changed files:

```text
 M Ibudo.xcodeproj/project.pbxproj
 M Ibudo/MainWindowView.swift
?? Ibudo/AppChromeDescriptors.swift
?? Ibudo/AppChromeStyle.swift
?? Ibudo/AppShellView.swift
?? Ibudo/AppShellRegions.swift
?? IbudoTests/AppChromeDescriptorTests.swift
?? docs/specs/2026-06-02-ibudo-app-shell-02-completion.md
```

Do not commit unless the user explicitly requests it.
