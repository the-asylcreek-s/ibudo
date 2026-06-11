# Ibudo Panes Layout 02 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `panes-layout.02` with Bonsplit as the real split/tab layout engine.

**Architecture:** Use one `BonsplitController` per workspace tab. Bonsplit owns split topology, nested rendering, pane geometry, divider resizing, focusable pane containers, and layout/tree snapshots. Ibudo owns workspace tab state, stable pane/content IDs, placeholder content, Split Right / Split Down buttons, and a versioned Ibudo layout snapshot derived from Bonsplit snapshots.

**Tech Stack:** Swift, SwiftUI, AppKit, XCTest, Bonsplit SwiftPM package, existing `IbudoCore`, `IbudoPaneRuntime`, `IbudoAppShell`, `IbudoDiagnostics`.

**Repo Rule:** Do not create git commits unless the user explicitly asks.

---

## File Structure

Create:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`  
  Versioned Ibudo layout snapshot, pane slot records, neutral Bonsplit ID mapping records, geometry snapshot DTOs, validation, and reservation result types.

- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`  
  Real Bonsplit controller owner/delegate for one workspace tab. Owns Bonsplit-to-Ibudo ID maps and split/focus/snapshot reconciliation callbacks.

- `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`  
  SwiftUI `BonsplitView` wrapper that renders placeholder pane content and buttons.

- `IbudoAppShell/AppChrome/PanePlaceholderContentView.swift`  
  Placeholder content shown inside each Bonsplit tab. Includes Split Right and Split Down buttons.

- `IbudoTests/PaneRuntime/WorkspaceTabLayoutSnapshotTests.swift`  
  Pure snapshot validation/serialization tests.

- `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`  
  Adapter tests for ID mapping, split routing, snapshot reconciliation, and boundary checks.

Modify:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`  
  Replace old `WorkspaceTabLayoutState.rootSlotID` placeholder with versioned snapshot state.

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`  
  Add pane identity reservation and Bonsplit snapshot application APIs. Do not import Bonsplit.

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`  
  Add pane layout trace protocol.

- `Ibudo/RuntimeLaunchBootstrap.swift`  
  Bridge pane layout trace protocol to runtime trace spans.

- `Ibudo/WorkspaceTabActionContextProjection.swift`  
  Expose selected workspace tab runtime state to shell and refresh after adapter mutations.

- `Ibudo/IbudoApp.swift`  
  Create/pass the Bonsplit surface store into the shell.

- `IbudoAppShell/Windowing/MainWindowView.swift`  
  Accept and forward pane layout surface dependencies.

- `IbudoAppShell/AppChrome/AppShellView.swift`  
  Accept and forward pane layout surface dependencies.

- `IbudoAppShell/AppChrome/AppShellRegions.swift`  
  Replace inert `PaneCanvasView` with real Bonsplit layout surface.

- `Ibudo.xcodeproj/project.pbxproj` and `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`  
  Add Bonsplit dependency to `IbudoAppShell` only.

- `docs/specs/2026-06-02-ibudo-task-completion.md` and `docs/specs/2026-06-06-ibudo-panes-layout-02-completion.md`  
  Update only after implementation and verification pass.

Do not modify:

- `IbudoCommands/*` for pane split actions.
- `IbudoStorage/*` for session restore writes.
- Terminal/browser/file/Changes runtime modules.

---

### Task 1: Add Bonsplit As The Real Layout Dependency

**Files:**

- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Modify: `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`

- [ ] **Step 1: Verify Bonsplit package identity and license**

Run:

```sh
curl -L https://raw.githubusercontent.com/almonk/bonsplit/main/LICENSE
```

Expected: output contains `MIT License`.

Run:

```sh
curl -L https://raw.githubusercontent.com/almonk/bonsplit/main/Package.swift
```

Expected: output contains `name: "Bonsplit"` and product `Bonsplit`.

- [ ] **Step 2: Add SwiftPM package**

Add package:

```text
URL: https://github.com/almonk/bonsplit.git
Requirement: Up to Next Major Version from 1.1.1
Product: Bonsplit
Consumer target: IbudoAppShell
```

Use Xcode package management or edit `Ibudo.xcodeproj/project.pbxproj` following the existing GRDB SwiftPM pattern. `IbudoAppShell` should link product `Bonsplit`; no other Ibudo module should link it unless the build system requires transitive app linkage.

- [ ] **Step 3: Verify dependency boundary**

Run:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-bonsplit CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

Run:

```sh
rg -n "import Bonsplit" IbudoCore IbudoPaneRuntime IbudoCommands IbudoStorage IbudoDiagnostics Ibudo
```

Expected: no output.

---

### Task 2: Add Versioned Ibudo Layout Snapshot Models

**Files:**

- Create: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabLayoutSnapshotTests.swift`

- [ ] **Step 1: Write failing snapshot tests**

Create `IbudoTests/PaneRuntime/WorkspaceTabLayoutSnapshotTests.swift`:

```swift
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class WorkspaceTabLayoutSnapshotTests: XCTestCase {
  func testInitialLayoutSnapshotHasOneSlotAndOneContent() {
    let state = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(state.version, 1)
    XCTAssertEqual(state.root, .leaf(slotID: "slot-1"))
    XCTAssertEqual(state.selectedSlotID, "slot-1")
    XCTAssertEqual(state.slotRecords.map(\.id), ["slot-1"])
    XCTAssertEqual(state.slotRecords[0].contentIDs, ["pane-1"])
    XCTAssertEqual(state.validationResult(), .valid)
  }

  func testSnapshotRoundTripsThroughJSON() throws {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "bonsplit-split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-2",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: ["pane-2"],
          selectedContentID: "pane-2",
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )

    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(WorkspaceTabLayoutState.self, from: data)

    XCTAssertEqual(decoded, state)
  }

  func testValidationRejectsDuplicateSlots() {
    let state = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-1")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        )
      ]
    )

    XCTAssertEqual(state.validationResult(), .invalid("duplicate_slot_ids"))
  }
}
```

- [ ] **Step 2: Run tests to verify failure**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task2-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabLayoutSnapshotTests
```

Expected: fail because the snapshot models do not exist.

- [ ] **Step 3: Add neutral snapshot models**

Create `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`:

```swift
import Foundation
import IbudoCore

public enum SerializedSplitAxis: String, Codable, Equatable, Sendable {
  case horizontal
  case vertical
}

public enum PaneSplitEdge: Equatable, Sendable {
  case right
  case down
}

public indirect enum SerializedSplitLayoutNode: Codable, Equatable, Sendable {
  case leaf(slotID: PaneSlotID)
  case split(SerializedSplitLayoutBranch)
}

public struct SerializedSplitLayoutBranch: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var axis: SerializedSplitAxis
  public var ratio: Double
  public var first: SerializedSplitLayoutNode
  public var second: SerializedSplitLayoutNode

  public init(
    id: String,
    axis: SerializedSplitAxis,
    ratio: Double,
    first: SerializedSplitLayoutNode,
    second: SerializedSplitLayoutNode
  ) {
    self.id = id
    self.axis = axis
    self.ratio = ratio
    self.first = first
    self.second = second
  }
}

public struct PaneSlotRecord: Codable, Equatable, Sendable, Identifiable {
  public var id: PaneSlotID
  public var contentIDs: [PaneContentID]
  public var selectedContentID: PaneContentID?
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: PaneSlotID,
    contentIDs: [PaneContentID],
    selectedContentID: PaneContentID?,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.contentIDs = contentIDs
    self.selectedContentID = selectedContentID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public struct LayoutGeometrySnapshot: Codable, Equatable, Sendable {
  public var paneFrames: [PaneSlotID: LayoutFrame]
  public init(paneFrames: [PaneSlotID: LayoutFrame] = [:]) {
    self.paneFrames = paneFrames
  }
}

public struct LayoutFrame: Codable, Equatable, Sendable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

public struct WorkspaceTabLayoutState: Codable, Equatable, Sendable {
  public var version: Int
  public var root: SerializedSplitLayoutNode
  public var selectedSlotID: PaneSlotID?
  public var slotRecords: [PaneSlotRecord]
  public var lastGeometrySnapshot: LayoutGeometrySnapshot?

  public init(
    version: Int = 1,
    root: SerializedSplitLayoutNode,
    selectedSlotID: PaneSlotID?,
    slotRecords: [PaneSlotRecord],
    lastGeometrySnapshot: LayoutGeometrySnapshot? = nil
  ) {
    self.version = version
    self.root = root
    self.selectedSlotID = selectedSlotID
    self.slotRecords = slotRecords
    self.lastGeometrySnapshot = lastGeometrySnapshot
  }

  public static func initial(
    slotID: PaneSlotID,
    paneContentID: PaneContentID,
    now: Date
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .leaf(slotID: slotID),
      selectedSlotID: slotID,
      slotRecords: [
        PaneSlotRecord(
          id: slotID,
          contentIDs: [paneContentID],
          selectedContentID: paneContentID,
          createdAt: now,
          updatedAt: now
        )
      ]
    )
  }
}

public enum PaneLayoutValidationResult: Equatable, Sendable {
  case valid
  case invalid(String)
}

public extension WorkspaceTabLayoutState {
  func validationResult() -> PaneLayoutValidationResult {
    guard version == 1 else { return .invalid("unsupported_layout_version") }
    let leaves = root.leafSlotIDs()
    guard Set(leaves.map(\.rawValue)).count == leaves.count else {
      return .invalid("duplicate_slot_ids")
    }
    let records = Set(slotRecords.map { $0.id.rawValue })
    guard records.count == slotRecords.count else {
      return .invalid("duplicate_slot_records")
    }
    guard Set(leaves.map(\.rawValue)) == records else {
      return .invalid("slot_records_do_not_match_tree")
    }
    return .valid
  }
}

public extension SerializedSplitLayoutNode {
  func leafSlotIDs() -> [PaneSlotID] {
    switch self {
    case .leaf(let slotID):
      return [slotID]
    case .split(let branch):
      return branch.first.leafSlotIDs() + branch.second.leafSlotIDs()
    }
  }
}
```

Remove the old one-field `WorkspaceTabLayoutState` from `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`.

- [ ] **Step 4: Update default workspace tab layout creation**

In `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`, change `makeTab` to use:

```swift
layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
```

- [ ] **Step 5: Run snapshot tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task2-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabLayoutSnapshotTests
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 3: Add Ibudo Pane Identity Reservation And Snapshot Application

**Files:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`

- [ ] **Step 1: Add failing tests for reservation and applying Bonsplit-derived snapshots**

Append to `IbudoTests/PaneRuntime/WorkspaceTabStoreTests.swift`:

```swift
  func testReservePlaceholderPaneIdentityUsesStableSessionIDs() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let reservation = store.reservePlaceholderPaneIdentity()

    XCTAssertEqual(reservation.slotID, "slot-2")
    XCTAssertEqual(reservation.paneContent.id, "pane-2")
    XCTAssertEqual(reservation.paneContent.displayIndex, 2)
  }

  func testApplyBonsplitLayoutSnapshotAppendsReservedPaneContent() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let reservation = store.reservePlaceholderPaneIdentity()
    let snapshot = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "bonsplit-split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: reservation.slotID)
        )
      ),
      selectedSlotID: reservation.slotID,
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: reservation.slotID,
          contentIDs: [reservation.paneContent.id],
          selectedContentID: reservation.paneContent.id,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )

    XCTAssertEqual(
      store.applyBonsplitLayoutSnapshot(
        snapshot,
        appendingPaneContent: reservation.paneContent
      ),
      .applied
    )
    XCTAssertEqual(store.selectedTab?.layoutState, snapshot)
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }
```

- [ ] **Step 2: Run tests to verify failure**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task3-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests/testReservePlaceholderPaneIdentityUsesStableSessionIDs -only-testing:IbudoTests/WorkspaceTabStoreTests/testApplyBonsplitLayoutSnapshotAppendsReservedPaneContent
```

Expected: fail because reservation/apply APIs do not exist.

- [ ] **Step 3: Add reservation and apply result types**

Append to `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabLayoutModels.swift`:

```swift
public struct ReservedPanePlaceholder: Equatable, Sendable {
  public let slotID: PaneSlotID
  public let paneContent: PaneContentRecord

  public init(slotID: PaneSlotID, paneContent: PaneContentRecord) {
    self.slotID = slotID
    self.paneContent = paneContent
  }
}

public enum ApplyBonsplitLayoutSnapshotResult: Equatable, Sendable {
  case applied
  case invalidLayout(String)
  case selectedTabMissing
}
```

- [ ] **Step 4: Add store APIs without importing Bonsplit**

In `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`, add:

```swift
private var nextPaneContentIndex: Int
```

Initialize with:

```swift
self.nextPaneContentIndex = 2
```

Add:

```swift
public func reservePlaceholderPaneIdentity() -> ReservedPanePlaceholder {
  let slotIndex = nextPaneSlotIndex
  nextPaneSlotIndex += 1
  let paneIndex = nextPaneContentIndex
  nextPaneContentIndex += 1

  return ReservedPanePlaceholder(
    slotID: PaneSlotID("slot-\(slotIndex)"),
    paneContent: PaneContentRecord(
      id: PaneContentID("pane-\(paneIndex)"),
      displayIndex: paneIndex,
      kind: .terminal,
      fallbackTitle: "Terminal"
    )
  )
}

@discardableResult
public func applyBonsplitLayoutSnapshot(
  _ snapshot: WorkspaceTabLayoutState,
  to tabID: WorkspaceTabID? = nil,
  appendingPaneContent paneContent: PaneContentRecord? = nil,
  now: Date = Date()
) -> ApplyBonsplitLayoutSnapshotResult {
  guard snapshot.validationResult() == .valid else {
    if case .invalid(let code) = snapshot.validationResult() {
      return .invalidLayout(code)
    }
    return .invalidLayout("invalid_layout")
  }

  let targetTabID = tabID ?? selectedTabID
  guard let index = tabs.firstIndex(where: { $0.id == targetTabID }) else {
    return .selectedTabMissing
  }

  tabs[index].layoutState = snapshot
  if let paneContent, !tabs[index].paneContents.contains(where: { $0.id == paneContent.id }) {
    tabs[index].paneContents.append(paneContent)
  }
  tabs[index].updatedAt = now
  return .applied
}
```

- [ ] **Step 5: Run tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task3-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabStoreTests/testReservePlaceholderPaneIdentityUsesStableSessionIDs -only-testing:IbudoTests/WorkspaceTabStoreTests/testApplyBonsplitLayoutSnapshotAppendsReservedPaneContent
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 4: Add Bonsplit Workspace Tab Surface Adapter

**Files:**

- Create: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Create: `IbudoAppShell/AppChrome/PanePlaceholderContentView.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

- [ ] **Step 1: Add failing adapter tests for ID mapping and split flow**

Create `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`:

```swift
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitLayoutAdapterTests: XCTestCase {
  func testSurfaceInitializesWithOneMappedPaneAndTab() {
    let tabID = WorkspaceTabID("tab-1")
    let paneContent = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      fallbackTitle: "Terminal"
    )
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tabID,
      initialSlotID: "slot-1",
      initialPaneContent: paneContent,
      reservePane: {
        ReservedPanePlaceholder(
          slotID: "slot-2",
          paneContent: PaneContentRecord(
            id: "pane-2",
            displayIndex: 2,
            kind: .terminal,
            fallbackTitle: "Terminal"
          )
        )
      },
      applySnapshot: { _, _ in .applied }
    )

    XCTAssertEqual(surface.workspaceTabID, tabID)
    XCTAssertEqual(surface.ibudoPaneCount, 1)
  }
}
```

- [ ] **Step 2: Run tests to verify failure**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task4-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: fail because `BonsplitWorkspaceTabSurface` does not exist.

- [ ] **Step 3: Add the Bonsplit surface owner**

Create `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`:

```swift
import Bonsplit
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI

@MainActor
@Observable
public final class BonsplitWorkspaceTabSurface: NSObject, BonsplitDelegate {
  public let workspaceTabID: WorkspaceTabID
  public let controller: BonsplitController
  private let reservePane: () -> ReservedPanePlaceholder
  private let applySnapshot:
    (WorkspaceTabLayoutState, PaneContentRecord?) -> ApplyBonsplitLayoutSnapshotResult

  private var paneIDMap: [UUID: PaneSlotID] = [:]
  private var tabIDMap: [UUID: PaneContentID] = [:]
  private var contentByID: [PaneContentID: PaneContentRecord] = [:]

  public var ibudoPaneCount: Int {
    Set(paneIDMap.values.map(\.rawValue)).count
  }

  public init(
    workspaceTabID: WorkspaceTabID,
    initialSlotID: PaneSlotID,
    initialPaneContent: PaneContentRecord,
    reservePane: @escaping () -> ReservedPanePlaceholder,
    applySnapshot: @escaping (
      WorkspaceTabLayoutState,
      PaneContentRecord?
    ) -> ApplyBonsplitLayoutSnapshotResult
  ) {
    self.workspaceTabID = workspaceTabID
    self.reservePane = reservePane
    self.applySnapshot = applySnapshot
    self.controller = BonsplitController(configuration: Self.configuration)
    super.init()
    controller.delegate = self
    let tabID = controller.createTab(
      title: initialPaneContent.effectiveTitle,
      icon: "terminal",
      kind: initialPaneContent.kind.rawValue
    )
    guard let focusedPaneID = controller.focusedPaneId, let tabID else {
      return
    }
    paneIDMap[focusedPaneID.id] = initialSlotID
    tabIDMap[tabID.uuid] = initialPaneContent.id
    contentByID[initialPaneContent.id] = initialPaneContent
    reconcile(appendingPaneContent: nil)
  }

  public func splitRight(from paneID: PaneID) {
    split(from: paneID, edge: .right)
  }

  public func splitDown(from paneID: PaneID) {
    split(from: paneID, edge: .down)
  }

  private func split(from paneID: PaneID, edge: PaneSplitEdge) {
    let reservation = reservePane()
    let tab = Tab(
      title: reservation.paneContent.effectiveTitle,
      icon: "terminal",
      kind: reservation.paneContent.kind.rawValue
    )
    let orientation: SplitOrientation = edge == .right ? .horizontal : .vertical
    guard
      let newPaneID = controller.splitPane(
        paneID,
        orientation: orientation,
        withTab: tab,
        insertFirst: false
      )
    else {
      return
    }
    paneIDMap[newPaneID.id] = reservation.slotID
    tabIDMap[tab.id.uuid] = reservation.paneContent.id
    contentByID[reservation.paneContent.id] = reservation.paneContent
    controller.focusPane(newPaneID)
    reconcile(appendingPaneContent: reservation.paneContent)
  }

  private func reconcile(appendingPaneContent paneContent: PaneContentRecord?) {
    let snapshot = BonsplitLayoutSnapshotConverter.snapshot(
      tree: controller.treeSnapshot(),
      geometry: controller.layoutSnapshot(),
      paneIDMap: paneIDMap,
      tabIDMap: tabIDMap,
      contentByID: contentByID
    )
    _ = applySnapshot(snapshot, paneContent)
  }

  public func splitTabBar(
    _ controller: BonsplitController,
    didChangeGeometry snapshot: LayoutSnapshot
  ) {
    reconcile(appendingPaneContent: nil)
  }

  public func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) {
    reconcile(appendingPaneContent: nil)
  }

  private static let configuration = BonsplitConfiguration(
    allowSplits: true,
    allowCloseTabs: false,
    allowCloseLastPane: false,
    allowTabReordering: false,
    allowCrossPaneTabMove: false,
    autoCloseEmptyPanes: true,
    contentViewLifecycle: .keepAllAlive,
    newTabPosition: .current
  )
}
```

- [ ] **Step 4: Add placeholder content view**

Create `IbudoAppShell/AppChrome/PanePlaceholderContentView.swift`:

```swift
import Bonsplit
import IbudoCore
import SwiftUI

public struct PanePlaceholderContentView: View {
  let pane: PanePlaceholderItem
  let bonsplitPaneID: PaneID
  let splitRight: (PaneID) -> Void
  let splitDown: (PaneID) -> Void

  public init(
    pane: PanePlaceholderItem,
    bonsplitPaneID: PaneID,
    splitRight: @escaping (PaneID) -> Void,
    splitDown: @escaping (PaneID) -> Void
  ) {
    self.pane = pane
    self.bonsplitPaneID = bonsplitPaneID
    self.splitRight = splitRight
    self.splitDown = splitDown
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("\(pane.displayIndex)")
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          .foregroundStyle(IbudoTheme.accent)
          .frame(width: 22, height: 22)
          .background(AppChromeStyle.regionRaisedFill)

        Text(pane.title)
          .font(AppChromeStyle.labelFont(size: 12, weight: .medium))
          .foregroundStyle(AppChromeStyle.primaryText)

        Spacer(minLength: 0)
      }

      Text("Pane runtime pending")
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.secondaryText)

      HStack(spacing: 8) {
        Button("Split Right") { splitRight(bonsplitPaneID) }
        Button("Split Down") { splitDown(bonsplitPaneID) }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)

      Spacer(minLength: 0)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
```

- [ ] **Step 5: Run adapter tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task4-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 5: Convert Bonsplit Snapshots Into Ibudo Layout State

**Files:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

- [ ] **Step 1: Add failing converter tests**

Append to `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`:

```swift
  func testSplitRightCreatesSecondIbudoPaneAndSnapshot() {
    var appliedSnapshots: [WorkspaceTabLayoutState] = []
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      initialSlotID: "slot-1",
      initialPaneContent: PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .terminal,
        fallbackTitle: "Terminal"
      ),
      reservePane: {
        ReservedPanePlaceholder(
          slotID: "slot-2",
          paneContent: PaneContentRecord(
            id: "pane-2",
            displayIndex: 2,
            kind: .terminal,
            fallbackTitle: "Terminal"
          )
        )
      },
      applySnapshot: { snapshot, _ in
        appliedSnapshots.append(snapshot)
        return .applied
      }
    )

    guard let paneID = surface.controller.focusedPaneId else {
      return XCTFail("Expected focused Bonsplit pane")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs), ["pane-1", "pane-2"])
  }
```

- [ ] **Step 2: Run converter test to verify failure or incomplete snapshot**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task5-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests/testSplitRightCreatesSecondIbudoPaneAndSnapshot
```

Expected: fail until converter produces complete slot records from Bonsplit snapshots.

- [ ] **Step 3: Add converter**

In `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`, add:

```swift
enum BonsplitLayoutSnapshotConverter {
  static func snapshot(
    tree: ExternalTreeNode,
    geometry: LayoutSnapshot,
    paneIDMap: [UUID: PaneSlotID],
    tabIDMap: [UUID: PaneContentID],
    contentByID: [PaneContentID: PaneContentRecord]
  ) -> WorkspaceTabLayoutState {
    let root = convert(tree: tree, paneIDMap: paneIDMap)
    let paneGeometriesByID = Dictionary(uniqueKeysWithValues: geometry.panes.map { ($0.paneId, $0) })
    let slotRecords = geometry.panes.compactMap { pane -> PaneSlotRecord? in
      guard
        let paneUUID = UUID(uuidString: pane.paneId),
        let slotID = paneIDMap[paneUUID]
      else {
        return nil
      }
      let contentIDs = pane.tabIds.compactMap { rawID -> PaneContentID? in
        guard let uuid = UUID(uuidString: rawID) else { return nil }
        return tabIDMap[uuid]
      }
      let selectedContentID: PaneContentID? = {
        guard
          let selectedTabID = pane.selectedTabId,
          let selectedUUID = UUID(uuidString: selectedTabID)
        else {
          return contentIDs.first
        }
        return tabIDMap[selectedUUID] ?? contentIDs.first
      }()
      return PaneSlotRecord(
        id: slotID,
        contentIDs: contentIDs,
        selectedContentID: selectedContentID,
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: geometry.timestamp)
      )
    }
    let selectedSlotID = geometry.focusedPaneId.flatMap { focusedPaneID -> PaneSlotID? in
      guard let uuid = UUID(uuidString: focusedPaneID) else { return nil }
      return paneIDMap[uuid]
    }
    return WorkspaceTabLayoutState(
      root: root,
      selectedSlotID: selectedSlotID,
      slotRecords: slotRecords,
      lastGeometrySnapshot: LayoutGeometrySnapshot(
        paneFrames: Dictionary(uniqueKeysWithValues: slotRecords.compactMap { slot in
          guard
            let bonsplitID = paneIDMap.first(where: { $0.value == slot.id })?.key.uuidString,
            let geometry = paneGeometriesByID[bonsplitID]
          else {
            return nil
          }
          return (
            slot.id,
            LayoutFrame(
              x: geometry.frame.x,
              y: geometry.frame.y,
              width: geometry.frame.width,
              height: geometry.frame.height
            )
          )
        })
      )
    )
  }

  private static func convert(
    tree: ExternalTreeNode,
    paneIDMap: [UUID: PaneSlotID]
  ) -> SerializedSplitLayoutNode {
    switch tree {
    case .pane(let pane):
      guard
        let uuid = UUID(uuidString: pane.id),
        let slotID = paneIDMap[uuid]
      else {
        return .leaf(slotID: PaneSlotID("unknown-\(pane.id)"))
      }
      return .leaf(slotID: slotID)
    case .split(let split):
      return .split(
        SerializedSplitLayoutBranch(
          id: split.id,
          axis: split.orientation == "vertical" ? .vertical : .horizontal,
          ratio: split.dividerPosition,
          first: convert(tree: split.first, paneIDMap: paneIDMap),
          second: convert(tree: split.second, paneIDMap: paneIDMap)
        )
      )
    }
  }
}
```

If `WorkspaceTabLayoutState.validationResult()` rejects unknown leaves, keep unknown leaves only as a defensive fallback for trace/debug; normal tests must map every Bonsplit pane.

- [ ] **Step 4: Run converter tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task5-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 6: Render Bonsplit In The App Shell

**Files:**

- Create: `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/AppShellWorkspaceTabIntegrationTests.swift`

- [ ] **Step 1: Add tab-specific surface lookup/projection in app layer**

In `Ibudo/WorkspaceTabActionContextProjection.swift`, expose initial pane values by tab ID. Native titlebar tab windows must resolve the surface for the window's mapped `WorkspaceTabID`; do not derive the surface from the global selected tab except when registering the first window.

```swift
public func initialPaneForBonsplit(
  tabID: WorkspaceTabID
) -> (slotID: PaneSlotID, content: PaneContentRecord)? {
  guard
    let tab = workspaceTabStore.tabs.first(where: { $0.id == tabID }),
    let slot = tab.layoutState.slotRecords.first,
    let contentID = slot.selectedContentID ?? slot.contentIDs.first,
    let content = tab.paneContents.first(where: { $0.id == contentID })
  else {
    return nil
  }
  return (slot.id, content)
}

public func reservePaneForBonsplit() -> ReservedPanePlaceholder {
  workspaceTabStore.reservePlaceholderPaneIdentity()
}

public func applyBonsplitSnapshot(
  _ snapshot: WorkspaceTabLayoutState,
  for tabID: WorkspaceTabID,
  appendingPaneContent paneContent: PaneContentRecord?
) -> ApplyBonsplitLayoutSnapshotResult {
  let result = workspaceTabStore.applyBonsplitLayoutSnapshot(
    snapshot,
    to: tabID,
    appendingPaneContent: paneContent
  )
  refresh()
  return result
}
```

- [ ] **Step 2: Add Bonsplit view wrapper**

Create `IbudoAppShell/AppChrome/BonsplitPaneLayoutView.swift`:

```swift
import Bonsplit
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

public struct BonsplitPaneLayoutView: View {
  @Bindable private var surface: BonsplitWorkspaceTabSurface

  public init(surface: BonsplitWorkspaceTabSurface) {
    self.surface = surface
  }

  public var body: some View {
    BonsplitView(controller: surface.controller) { tab, paneID in
      if let pane = surface.placeholderItem(for: tab.id) {
        PanePlaceholderContentView(
          pane: pane,
          bonsplitPaneID: paneID,
          splitRight: surface.splitRight(from:),
          splitDown: surface.splitDown(from:)
        )
      } else {
        Text("Pane unavailable")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(AppChromeStyle.regionSunkenFill)
  }
}
```

Add to `BonsplitWorkspaceTabSurface`:

```swift
public func placeholderItem(for tabID: TabID) -> PanePlaceholderItem? {
  guard
    let contentID = tabIDMap[tabID.uuid],
    let content = contentByID[contentID],
    let slotID = paneIDMap.first(where: { pane in
      controller.tabs(inPane: PaneID(id: pane.key)).contains(where: { $0.id == tabID })
    })?.value
  else {
    return nil
  }
  return PanePlaceholderItem(
    slotID: slotID,
    paneContentID: content.id,
    displayIndex: content.displayIndex,
    title: content.effectiveTitle,
    kind: content.kind
  )
}
```

- [ ] **Step 3: Replace old pane canvas path**

In shell views, replace the inert `PaneCanvasView` path with a required/optional `BonsplitWorkspaceTabSurface`:

```swift
let paneLayoutSurface: BonsplitWorkspaceTabSurface?
```

Render:

```swift
if let paneLayoutSurface {
  BonsplitPaneLayoutView(surface: paneLayoutSurface)
} else {
  PaneCanvasUnavailableView()
}
```

`PaneCanvasUnavailableView` should be a small static fallback for runtime bootstrap failure only. Do not use `LazyVGrid`.

- [ ] **Step 4: Create/pass one surface per native tab window in `IbudoApp`**

In `Ibudo/IbudoApp.swift`, keep a `@State` dictionary or small owner object keyed by `WorkspaceTabID`. On render, get/create the surface for the `WorkspaceTabID` mapped to the current native tab window. This must work for both the first `WindowGroup` window and child windows created by `createNativeWorkspaceTabWindow`.

```swift
@State private var bonsplitSurfaces: [WorkspaceTabID: BonsplitWorkspaceTabSurface] = [:]
```

Create helper:

```swift
@MainActor
private func bonsplitSurface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
  guard
    let projection = workspaceTabActionContextProjection,
    let initial = projection.initialPaneForBonsplit(tabID: tabID)
  else {
    return nil
  }
  if let existing = bonsplitSurfaces[tabID] {
    return existing
  }
  let surface = BonsplitWorkspaceTabSurface(
    workspaceTabID: tabID,
    initialSlotID: initial.slotID,
    initialPaneContent: initial.content,
    reservePane: { projection.reservePaneForBonsplit() },
    applySnapshot: { snapshot, paneContent in
      projection.applyBonsplitSnapshot(
        snapshot,
        for: tabID,
        appendingPaneContent: paneContent
      )
    }
  )
  bonsplitSurfaces[tabID] = surface
  return surface
}
```

Pass `paneLayoutSurface: bonsplitSurface(for: tabID)` into `MainWindowView`, where `tabID` comes from `nativeWindowCoordinator.tabID(for: window)` when available and falls back to `workspaceTabStore.selectedTabID` only during first-window registration. Child native tab windows created by `createNativeWorkspaceTabWindow` should pass the `workspaceTabID` used to register that child window.

Do not reintroduce `WorkspaceTabStripView` into the content surface. Native macOS titlebar/tab chrome remains the visible tab presentation, and `MainWindowView` must keep `WindowGlassBackground()` behind `AppShellView`.

- [ ] **Step 5: Run shell build/tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task6 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 7: Add Pane Layout Traces

**Files:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`

- [ ] **Step 1: Add trace protocol**

In `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabTracing.swift`, add:

```swift
public protocol PaneLayoutLifecycleRecording: AnyObject {
  func recordSplit(
    tabID: WorkspaceTabID,
    edge: PaneSplitEdge,
    targetSlotID: PaneSlotID,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID
  )
  func recordReconcile(tabID: WorkspaceTabID)
  func recordValidationFailure(tabID: WorkspaceTabID, diagnosticCode: String)
}
```

- [ ] **Step 2: Bridge runtime traces**

In `Ibudo/RuntimeLaunchBootstrap.swift`, make `WorkspaceTabTraceRecorder` conform to `PaneLayoutLifecycleRecording` and add spans:

```swift
func recordSplit(
  tabID: WorkspaceTabID,
  edge: PaneSplitEdge,
  targetSlotID: PaneSlotID,
  createdSlotID: PaneSlotID,
  createdPaneContentID: PaneContentID
) {
  let span = runtimeTraceRecorder.startSpan(
    name: edge == .right ? "pane_layout.split_right" : "pane_layout.split_down",
    category: .paneLifecycle,
    attributes: [
      "workspace_tab.id": .string(tabID.rawValue),
      "pane_layout.target_slot_id": .string(targetSlotID.rawValue),
      "pane_layout.created_slot_id": .string(createdSlotID.rawValue),
      "pane_layout.created_pane_content_id": .string(createdPaneContentID.rawValue),
      "pane_layout.source": .string("bonsplit_adapter"),
    ]
  )
  span.finish(status: .succeeded)
}

func recordReconcile(tabID: WorkspaceTabID) {
  let span = runtimeTraceRecorder.startSpan(
    name: "pane_layout.reconcile",
    category: .paneLifecycle,
    attributes: ["workspace_tab.id": .string(tabID.rawValue)]
  )
  span.finish(status: .succeeded)
}

func recordValidationFailure(tabID: WorkspaceTabID, diagnosticCode: String) {
  let span = runtimeTraceRecorder.startSpan(
    name: "pane_layout.validation_failed",
    category: .paneLifecycle,
    attributes: [
      "workspace_tab.id": .string(tabID.rawValue),
      "diagnostic.code": .string(diagnosticCode),
    ]
  )
  span.finish(status: .failed)
}
```

- [ ] **Step 3: Inject recorder into Bonsplit surface**

Add optional `layoutRecorder: PaneLayoutLifecycleRecording?` to `BonsplitWorkspaceTabSurface`. Call:

```swift
layoutRecorder?.recordSplit(
  tabID: workspaceTabID,
  edge: edge,
  targetSlotID: targetSlotID,
  createdSlotID: reservation.slotID,
  createdPaneContentID: reservation.paneContent.id
)
```

Call `recordReconcile` after successful snapshot application and `recordValidationFailure` when `applySnapshot` returns `.invalidLayout`.

- [ ] **Step 4: Run trace-related tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-task7 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests
```

Expected: `** TEST SUCCEEDED **`.

---

### Task 8: Runtime Screenshot Evidence

**Files:**

- No required source files unless screenshot helper tests are added.

- [ ] **Step 1: Build app**

Run:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-runtime CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 2: Launch and capture screenshots**

Launch the built app. Capture these states:

```text
single pane
split right
split down
nested right then down
resized nested layout using Bonsplit dividers
```

Capture at:

```text
1280 x 800
1440 x 900
1728 x 1117 or current MacBook default equivalent
```

Acceptance:

```text
Bonsplit pane/tab chrome is visible.
Placeholder Split Right / Split Down buttons are visible in each pane.
Bonsplit dividers resize nested layouts predictably.
Native titlebar tab chrome, pane area, composer drawer, right sidebar, status bar, and glass background do not overlap.
Pane indexes/titles remain stable after focus and divider resize.
```

---

### Task 9: Full Verification And Completion Docs

**Files:**

- Create: `docs/specs/2026-06-06-ibudo-panes-layout-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Run targeted tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-targeted CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WorkspaceTabLayoutSnapshotTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/WorkspaceTabStoreTests
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 2: Run full tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 3: Run build**

Run:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Run lint and whitespace checks**

Run:

```sh
just lint
```

Expected: exit 0, with no new serious violations.

Run:

```sh
git diff --check
```

Expected: no output.

- [ ] **Step 5: Verify dependency boundary**

Run:

```sh
rg -n "import Bonsplit" IbudoCore IbudoPaneRuntime IbudoCommands IbudoStorage IbudoDiagnostics Ibudo
```

Expected: no output.

Run:

```sh
rg -n "LazyVGrid|GridItem|manual split|custom renderer" IbudoAppShell IbudoPaneRuntime
```

Expected: no output.

- [ ] **Step 6: Write completion evidence**

Create `docs/specs/2026-06-06-ibudo-panes-layout-02-completion.md`:

```markdown
# panes-layout.02 Completion Evidence

Date: 2026-06-06

Implemented `panes-layout.02: Split Tree Runtime`.

## Scope Delivered

- Added Bonsplit as the real split/tab layout engine.
- Added one Bonsplit controller per workspace tab.
- Added placeholder pane content with Split Right and Split Down buttons.
- Added Bonsplit-to-Ibudo pane/tab ID mapping.
- Hosted each Bonsplit surface through the native tab window's mapped `WorkspaceTabID`.
- Added versioned Ibudo layout snapshots derived from Bonsplit tree/layout snapshots.
- Preserved stable Ibudo pane/content IDs across focus and divider resize.
- Added pane layout trace spans for split/reconcile/validation failures.
- Verified desktop screenshots at common sizes.

## Explicit Deferrals

- No command palette, keyboard shortcut, menu, close, move, rename, maximize, or drag/drop product operations.
- No custom LazyVGrid/manual split renderer.
- No terminal, SSH, browser, file preview, or Changes runtime.
- No SQLite session restore writes.
- No composer targeting or sidebar retargeting changes.

## Verification

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Result: `** TEST SUCCEEDED **`

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-02-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Result: `** BUILD SUCCEEDED **`

```sh
just lint
```

Result: record exact output.

```sh
git diff --check
```

Result: no output.

## Screenshot Evidence

- Single pane: no overlap.
- Split right: no overlap.
- Split down: no overlap.
- Nested right-then-down: no overlap.
- Resized nested layout with Bonsplit dividers: no overlap.
```

- [ ] **Step 7: Update task completion tracker**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, update:

```markdown
| `panes-layout.02` | Split Tree Runtime | Panes and Layout | Complete | `docs/specs/2026-06-06-ibudo-panes-layout-02-design.md`; `docs/plans/2026-06-06-ibudo-panes-layout-02.md`; `docs/specs/2026-06-06-ibudo-panes-layout-02-completion.md` |
```

- [ ] **Step 8: Final status**

Run:

```sh
git status --short
```

Expected: only intended `panes-layout.02` files are changed.

Do not commit unless the user explicitly asks.

---

## Self-Review Notes

- The plan now uses Bonsplit meaningfully as the actual split/tab layout engine.
- There is no custom `LazyVGrid` or manual split renderer in the implementation path.
- Bonsplit owns split topology, nested rendering, pane geometry, divider resizing, focusable containers, and layout/tree snapshots.
- Ibudo owns stable workspace tab, pane slot, and pane content identity plus versioned serialized layout state.
- The adapter owns Bonsplit-to-Ibudo ID mapping and snapshot reconciliation.
- The plan preserves catalog acceptance criteria: split right/down, nested divider resize, stable IDs across focus/resize, versioned serialization, and desktop no-overlap screenshots.
