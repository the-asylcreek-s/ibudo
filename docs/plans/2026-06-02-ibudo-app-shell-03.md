# Ibudo App Shell 03 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split Ibudo into initial app, app-shell, and core modules with documented future boundaries and tests that enforce the dependency shape.

**Architecture:** Add `IbudoCore` as a pure Swift library for identifiers, pane/action/diagnostic contracts, and module-boundary descriptors. Add `IbudoAppShell` as the SwiftUI/AppKit shell library that depends on core. Keep `Ibudo` as the thin executable target and document future subsystem boundaries without creating empty targets.

**Tech Stack:** Swift 6, Xcode macOS project, XCTest, SwiftUI, AppKit.

---

## Files

- Create: `IbudoCore/Identity/IdentityTypes.swift`
- Create: `IbudoCore/PaneContext/PaneContracts.swift`
- Create: `IbudoCore/Actions/ActionContracts.swift`
- Create: `IbudoCore/Diagnostics/DiagnosticsContracts.swift`
- Create: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Create: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Create: `IbudoAppShell/AppChrome/AppChromeStyle.swift`
- Create: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Create: `IbudoAppShell/AppChrome/AppShellView.swift`
- Create: `IbudoAppShell/Theme/IbudoTheme.swift`
- Create: `IbudoAppShell/Windowing/MainWindowView.swift`
- Create: `IbudoAppShell/Windowing/WindowAccessor.swift`
- Create: `IbudoAppShell/Windowing/WindowAppearanceController.swift`
- Create: `IbudoAppShell/Lifecycle/AppDelegate.swift`
- Create: `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`
- Create: `IbudoTests/Core/CoreContractTests.swift`
- Create: `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Modify: existing shell tests in `IbudoTests/` to import `IbudoAppShell`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md` only if preserving the existing `app-shell.02` completion row and adding `app-shell.03` evidence is needed after verification
- Create: `docs/specs/2026-06-02-ibudo-app-shell-03-completion.md`

## Task 1: Add Failing Core Boundary Tests

**Files:**

- Create: `IbudoTests/Core/CoreContractTests.swift`
- Create: `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add core contract tests**

```swift
import XCTest

@testable import IbudoCore

final class CoreContractTests: XCTestCase {
  func testStableIdentifiersExposeRawValues() {
    XCTAssertEqual(WorkspaceID("workspace-1").rawValue, "workspace-1")
    XCTAssertEqual(WorkspaceTabID("tab-1").rawValue, "tab-1")
    XCTAssertEqual(PaneSlotID("slot-1").rawValue, "slot-1")
    XCTAssertEqual(PaneContentID("pane-1").rawValue, "pane-1")
  }

  func testPaneKindsClassifyTerminalLikeSurfaces() {
    XCTAssertTrue(PaneKind.terminal.isTerminalLike)
    XCTAssertTrue(PaneKind.sshTerminal.isTerminalLike)
    XCTAssertFalse(PaneKind.browser.isTerminalLike)
    XCTAssertFalse(PaneKind.filePreview.isTerminalLike)
    XCTAssertFalse(PaneKind.changes.isTerminalLike)
    XCTAssertFalse(PaneKind.capturedPanel.isTerminalLike)
  }

  func testActionRequestsCarryStableActionIdentity() {
    let request = ActionRequest(id: "pane.split_right", payload: ["direction": "right"])

    XCTAssertEqual(request.id.rawValue, "pane.split_right")
    XCTAssertEqual(request.payload["direction"], "right")
  }

  func testDiagnosticContractsUseDocumentedDomains() {
    XCTAssertEqual(DiagnosticDomain.storage.rawValue, "storage")
    XCTAssertEqual(DiagnosticSeverity.warning.rawValue, "warning")
    XCTAssertEqual(RecoveryKind.degraded.rawValue, "degraded")
  }
}
```

- [ ] **Step 2: Add module-boundary descriptor tests**

```swift
import XCTest

@testable import IbudoCore

final class ModuleBoundaryDescriptorTests: XCTestCase {
  func testInitialModulesAreSmallAndOrdered() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.initialModules.map(\.id),
      [.core, .appShell, .app]
    )
  }

  func testCoreHasNoRuntimeDependencies() {
    let core = ModuleBoundaryDescriptor.initialModules.first { $0.id == .core }

    XCTAssertEqual(core?.allowedDependencies, [])
    XCTAssertEqual(
      core?.forbiddenDependencies,
      [.swiftUI, .appKit, .sqlite, .webKit, .libghostty, .externalProcess]
    )
  }

  func testFutureSubsystemTargetsAreDocumentedButNotInitial() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.futureModules.map(\.id),
      [.commands, .storage, .diagnostics, .paneRuntime, .terminalRuntime, .services, .browserRuntime, .webAssets]
    )
  }
}
```

- [ ] **Step 3: Wire the new tests into `IbudoTests`**

Add file references and source build files for both test files in `Ibudo.xcodeproj/project.pbxproj`.

- [ ] **Step 4: Run tests and verify the expected red failure**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-red-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: FAIL because `IbudoCore` does not exist yet.

## Task 2: Create `IbudoCore`

**Files:**

- Create: `IbudoCore/Identity/IdentityTypes.swift`
- Create: `IbudoCore/PaneContext/PaneContracts.swift`
- Create: `IbudoCore/Actions/ActionContracts.swift`
- Create: `IbudoCore/Diagnostics/DiagnosticsContracts.swift`
- Create: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add identity types**

```swift
import Foundation

public struct WorkspaceID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    self.rawValue = value
  }
}
```

Repeat the same shape for `WorkspaceTabID`, `PaneSlotID`, and `PaneContentID`.

- [ ] **Step 2: Add pane and panel contracts**

```swift
public enum PaneKind: String, CaseIterable, Sendable {
  case terminal
  case sshTerminal
  case browser
  case filePreview
  case changes
  case capturedPanel

  public var isTerminalLike: Bool {
    switch self {
    case .terminal, .sshTerminal:
      true
    case .browser, .filePreview, .changes, .capturedPanel:
      false
    }
  }
}

public enum PanelModeID: String, CaseIterable, Hashable, Sendable {
  case files
  case git
  case snippets
  case ports
  case activity
  case ssh
}

public enum PanelContextStrategy: Equatable, Sendable {
  case terminalLike
  case appGlobal
  case localMachine
  case workspace
}
```

- [ ] **Step 3: Add action contracts**

```swift
public struct ActionID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    self.rawValue = value
  }
}

public struct ActionRequest: Equatable, Sendable {
  public let id: ActionID
  public let payload: [String: String]

  public init(id: ActionID, payload: [String: String] = [:]) {
    self.id = id
    self.payload = payload
  }
}
```

- [ ] **Step 4: Add diagnostics contracts**

```swift
public enum DiagnosticDomain: String, CaseIterable, Sendable {
  case config
  case keymap
  case storage
  case ssh
  case remoteHelper = "remote_helper"
  case git
  case github
  case terminal
  case fileTree = "file_tree"
  case browser
  case system
}

public enum DiagnosticSeverity: String, CaseIterable, Sendable {
  case info
  case warning
  case error
  case fatal
}

public enum RecoveryKind: String, CaseIterable, Sendable {
  case retryable
  case needsUserAction = "needs_user_action"
  case degraded
  case autoRecovered = "auto_recovered"
  case fatal
}
```

- [ ] **Step 5: Add module-boundary descriptors**

```swift
public enum ModuleBoundaryID: String, CaseIterable, Sendable {
  case core = "IbudoCore"
  case appShell = "IbudoAppShell"
  case app = "Ibudo"
  case commands = "IbudoCommands"
  case storage = "IbudoStorage"
  case diagnostics = "IbudoDiagnostics"
  case paneRuntime = "IbudoPaneRuntime"
  case terminalRuntime = "IbudoTerminalRuntime"
  case services = "IbudoServices"
  case browserRuntime = "IbudoBrowserRuntime"
  case webAssets = "IbudoWebAssets"
}

public enum ModuleDependencyID: String, CaseIterable, Sendable {
  case core = "IbudoCore"
  case appShell = "IbudoAppShell"
  case swiftUI = "SwiftUI"
  case appKit = "AppKit"
  case sqlite = "SQLite"
  case webKit = "WebKit"
  case libghostty
  case externalProcess
}

public struct ModuleBoundaryDescriptor: Equatable, Sendable {
  public let id: ModuleBoundaryID
  public let allowedDependencies: [ModuleDependencyID]
  public let forbiddenDependencies: [ModuleDependencyID]

  public init(
    id: ModuleBoundaryID,
    allowedDependencies: [ModuleDependencyID],
    forbiddenDependencies: [ModuleDependencyID]
  ) {
    self.id = id
    self.allowedDependencies = allowedDependencies
    self.forbiddenDependencies = forbiddenDependencies
  }
}
```

Add `initialModules` and `futureModules` static arrays matching the tests.

- [ ] **Step 6: Add the `IbudoCore` target**

Update `Ibudo.xcodeproj/project.pbxproj` to add an `IbudoCore` static library target with all `IbudoCore/**/*.swift` files in its source phase and `ENABLE_TESTABILITY = YES`.

- [ ] **Step 7: Run tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-core-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: core tests compile and pass or fail only because shell tests still import the old app module shape.

## Task 3: Create `IbudoAppShell`

**Files:**

- Move shell files from `Ibudo/` into `IbudoAppShell/`
- Modify moved shell files for `public` API where the app executable needs it
- Modify shell tests to import `IbudoAppShell`
- Modify `Ibudo/IbudoApp.swift`
- Modify `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Move shell source files into app-shell folders**

Move:

```text
Ibudo/AppChromeDescriptors.swift -> IbudoAppShell/AppChrome/AppChromeDescriptors.swift
Ibudo/AppChromeStyle.swift -> IbudoAppShell/AppChrome/AppChromeStyle.swift
Ibudo/AppShellRegions.swift -> IbudoAppShell/AppChrome/AppShellRegions.swift
Ibudo/AppShellView.swift -> IbudoAppShell/AppChrome/AppShellView.swift
Ibudo/IbudoTheme.swift -> IbudoAppShell/Theme/IbudoTheme.swift
Ibudo/MainWindowView.swift -> IbudoAppShell/Windowing/MainWindowView.swift
Ibudo/WindowAccessor.swift -> IbudoAppShell/Windowing/WindowAccessor.swift
Ibudo/WindowAppearanceController.swift -> IbudoAppShell/Windowing/WindowAppearanceController.swift
Ibudo/AppDelegate.swift -> IbudoAppShell/Lifecycle/AppDelegate.swift
Ibudo/AppLifecycleLogger.swift -> IbudoAppShell/Lifecycle/AppLifecycleLogger.swift
```

- [ ] **Step 2: Import core in app-shell descriptors**

At the top of `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`:

```swift
import CoreGraphics
import IbudoCore
```

Use `public typealias RightSidebarModeID = PanelModeID` to preserve existing shell test names.

- [ ] **Step 3: Expose executable-facing shell API**

Make these declarations `public`:

```swift
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate
public final class AppLifecycleLogger: AppLifecycleRecording, @unchecked Sendable
public struct MainWindowView: View
public final class WindowAppearanceController
```

Expose initializers and methods called by `Ibudo/IbudoApp.swift`.

- [ ] **Step 4: Import app shell from the executable**

`Ibudo/IbudoApp.swift` should start with:

```swift
import IbudoAppShell
import SwiftUI
```

- [ ] **Step 5: Add the `IbudoAppShell` target and app dependencies**

Update `Ibudo.xcodeproj/project.pbxproj` so:

- `IbudoAppShell` is a static library target.
- `IbudoAppShell` depends on and links `IbudoCore`.
- `Ibudo` depends on and links `IbudoAppShell`.
- Existing moved files are removed from the `Ibudo` source phase and added to `IbudoAppShell`.

- [ ] **Step 6: Update tests to import the new module**

Change shell tests from:

```swift
@testable import Ibudo
```

to:

```swift
@testable import IbudoAppShell
```

Core tests continue to use:

```swift
@testable import IbudoCore
```

- [ ] **Step 7: Run tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-shell-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: all unit tests pass.

## Task 4: Document Completion Evidence

**Files:**

- Create: `docs/specs/2026-06-02-ibudo-app-shell-03-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Build the app**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 2: Launch the app for runtime evidence**

Run:

```bash
open -n /tmp/ibudo-app-shell-03-derived/Build/Products/Debug/Ibudo.app
```

Expected: one native window titled `Ibudo` opens.

- [ ] **Step 3: Write completion evidence**

Create `docs/specs/2026-06-02-ibudo-app-shell-03-completion.md` with test, build, launch, and module-boundary evidence.

- [ ] **Step 4: Update task completion tracker**

Preserve the existing `app-shell.02` complete row and update only the `app-shell.03` row to complete with links to its design, plan, and completion evidence.

## Self-Review

- Spec coverage: the plan covers initial targets, core contracts, app-shell split, documented future modules, dependency rules, tests, build, launch, and completion evidence.
- Scope check: no Bonsplit, storage, command registry, terminal runtime, Git runtime, browser runtime, bundled renderer, or packaging work is included.
- Git policy: this plan intentionally contains no commit, branch, staging, or other git steps.
