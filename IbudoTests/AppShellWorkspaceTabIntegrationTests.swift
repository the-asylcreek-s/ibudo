import AppKit
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import XCTest

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
final class AppShellWorkspaceTabIntegrationTests: XCTestCase {
  func testReorderDispatchPreservesSelectionAndRejectsStaleDestination() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        workspaceTabActions: .storeBacked(store)))
    let dispatch: (ActionRequest) -> ActionDispatchResult = {
      dispatcher.dispatch($0, context: ActionContextSnapshot())
    }
    let model = store.workspaceTabStripModel()
    XCTAssertEqual(
      model.reorderTab("tab-3", before: "tab-1", dispatch: dispatch),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.reorder")))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-3", "tab-1", "tab-2"])
    XCTAssertEqual(store.selectedTabID, "tab-3")
    XCTAssertEqual(store.workspaceTabStripModel().tabs.map(\.index), [1, 2, 3])
    _ = store.closeTab("tab-2")
    guard case .unavailable = model.reorderTab("tab-1", before: "tab-2", dispatch: dispatch) else {
      return XCTFail("A removed destination must not silently append the dragged tab")
    }
    XCTAssertEqual(store.tabs.map(\.id), ["tab-3", "tab-1"])
    XCTAssertEqual(
      model.reorderTab("tab-3", before: nil, dispatch: dispatch),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.reorder")))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-3"])
  }

  func testEveryTabHandleReceivesPointerHitTestingThroughTitlebar() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    let controller = WindowAppearanceController(recorder: InMemoryLifecycleRecorder())
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    for _ in 0..<3 { _ = store.createTab() }
    controller.apply(
      .default, to: window,
      workspaceTabStripModel: {
        store.workspaceTabStripModel()
      })
    let frameView = try XCTUnwrap(window.contentView?.superview)
    frameView.layoutSubtreeIfNeeded()
    func handles(in view: NSView) -> [WorkspaceTabDragHandle.HandleView] {
      if let handle = view as? WorkspaceTabDragHandle.HandleView { return [handle] }
      return view.subviews.flatMap { handles(in: $0) }
    }
    let tabHandles = handles(in: frameView)
    XCTAssertEqual(tabHandles.count, 4)
    for handle in tabHandles {
      let center = NSPoint(x: handle.bounds.midX, y: handle.bounds.midY)
      let point = frameView.convert(center, from: handle)
      XCTAssertTrue(
        frameView.hitTest(point) === handle,
        "Titlebar must deliver pointer events to \(String(describing: handle.tab?.id)) at \(point)")
    }
  }

  func testTabDragStripReleasesItsHostedViews() {
    weak var releasedStrip: WorkspaceTabDragScrollView?
    autoreleasepool {
      let strip = WorkspaceTabDragScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
      strip.update(model: .placeholder) { request in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
      strip.layoutSubtreeIfNeeded()
      releasedStrip = strip
    }
    XCTAssertNil(releasedStrip, "The hosted tab buttons must not retain their owning scroll view")
  }

  func testReorderDropUsesActualTabMidpointsAndTrailingSpace() {
    let widths: [CGFloat] = [100, 180, 120]
    for (point, expected) in [
      (-10.0, 0), (49, 0), (50, 1), (189, 1),
      (190, 2), (339, 2), (340, 3), (700, 3),
    ] {
      XCTAssertEqual(WorkspaceTabDragScrollView.insertionIndex(at: point, widths: widths), expected)
    }
  }

  func testWorkspaceTabStripModelProjectionRendersTabTitlesAndSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    _ = store.createTab()
    XCTAssertEqual(store.renameTab("tab-2", title: "API"), .renamed("tab-2"))

    let model = store.workspaceTabStripModel()

    XCTAssertEqual(model.tabs.map(\.title), ["Tab 1", "API"])
    XCTAssertEqual(model.selectedTabID, "tab-2")
  }

  func testCreateDispatchEmitsWorkspaceTabCreateAction() {
    let model = WorkspaceTabStripModel.placeholder
    var requests: [ActionRequest] = []

    _ = model.createTab {
      requests.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    }

    XCTAssertEqual(
      requests,
      [ActionRequest(id: "workspace_tab.create")]
    )
  }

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

  func testWorkspaceTabLeadingInsetFallsBackToReservedWindowControlsWidth() {
    XCTAssertGreaterThanOrEqual(
      AppChromeStyle.workspaceTabLeadingInset(for: nil),
      AppChromeStyle.windowControlsReservedWidth
    )
  }

  func testSelectDispatchEmitsWorkspaceTabSelectActionWithID() {
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "API", isSelected: false),
      ],
      selectedTabID: "tab-1"
    )
    var request: ActionRequest?

    _ = model.selectTab(
      "tab-1",
      dispatch: {
        request = $0
        return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
      })

    XCTAssertEqual(request?.id, "workspace_tab.select")
    XCTAssertEqual(request?.payload["workspace_tab_id"], .string("tab-1"))
  }

  func testRenameTabIsNextToRenamePaneInViewMenu() throws {
    let section = try XCTUnwrap(AppShellViewMenuDescriptor.sections.first {
      $0.items.contains { $0.actionID == "pane.rename" }
    })
    XCTAssertEqual(section.items.prefix(2).map(\.actionID), ["pane.rename", "workspace_tab.rename"])
    XCTAssertEqual(section.items.dropFirst().first?.title, "Rename Tab...")
  }

  func testWorkspaceTabProjectionRefreshesAfterStoreBackedTabMutations() throws {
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

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection.model.tabs.count, 2)

    _ = projection.dispatchWorkspaceTabAction(
      WorkspaceTabStripModel.renameTabRequest("tab-1", title: "API"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.first?.title, "API")
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-1")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabProjectionDispatchUsesSelectedWorkspaceActionContext() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = runtime.selectedWorkspaceTabStore
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore }
    )
    var dispatchedContext: ActionContextSnapshot?

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { _, context in
      dispatchedContext = context
      return ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "workspace_tab.create")
      )
    }

    XCTAssertEqual(dispatchedContext?.workspaceTab?.id, featureStore.selectedTabID)
    XCTAssertNotEqual(dispatchedContext?.workspaceTab?.id, baseStore.selectedTabID)
  }

  func testRuntimeSelectedBonsplitSurfaceFollowsWorkspaceSelection() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let baseSurface = try XCTUnwrap(projection.selectedBonsplitSurface())

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    projection.refresh()
    let selectedSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let runtimeSurface = try XCTUnwrap(runtime.selectedBonsplitSurface())

    XCTAssertEqual(baseSurface.workspaceTabID, "tab-1")
    XCTAssertEqual(selectedSurface.workspaceTabID, "tab-2")
    XCTAssertTrue(runtimeSurface === selectedSurface)
  }

  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch() throws {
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
    let initialRevision = projection.viewMenuAvailabilityRevision

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let initialRevision = projection.viewMenuAvailabilityRevision

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testRecreatedProjectionRefreshesViewMenuAvailabilityFromCachedSurface() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    var firstProjection: WorkspaceTabActionContextProjection? = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry
    )

    guard
      let surface = firstProjection?.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let secondProjection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry
    )
    XCTAssertTrue(secondProjection.selectedBonsplitSurface() === surface)
    firstProjection = nil
    let initialRevision = secondProjection.viewMenuAvailabilityRevision

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertGreaterThan(secondProjection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testRecreatedProjectionDispatchesCachedSurfaceActionsThroughCurrentProjection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    var firstRequests: [ActionRequest] = []
    var secondRequests: [ActionRequest] = []
    var firstProjection: WorkspaceTabActionContextProjection? = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry,
      dispatchAction: { request, _ in
        firstRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    guard let surface = firstProjection?.selectedBonsplitSurface() else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let secondProjection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry,
      dispatchAction: { request, _ in
        secondRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    XCTAssertTrue(secondProjection.selectedBonsplitSurface() === surface)
    firstProjection = nil

    let result = surface.requestSplitRightFromVisibleControl(paneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    XCTAssertTrue(firstRequests.isEmpty)
    XCTAssertEqual(secondRequests.map(\.id), ["pane.split_right"])
    XCTAssertEqual(secondRequests.first?.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(secondRequests.first?.payload["pane_id"], .string("pane-1"))
  }

  func testWorkspaceTabProjectionCreatesBonsplitSurfaceBackedBySelectedTabLayout() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let surface = projection.selectedBonsplitSurface() else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }
    guard let paneID = surface.controller.focusedPaneId else {
      return XCTFail("Expected focused Bonsplit pane")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertEqual(store.selectedTab?.paneContents.count, 2)
  }

  func testSplitFocusUpdatesStoreFocusStateAndActionContext() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    surface.splitRight(from: paneID)
    projection.refresh()

    XCTAssertEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let context = projection.actionContext()
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-2")
    XCTAssertEqual(context.commandDeliveryTargetPane?.id, "pane-2")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-2")
  }

  func testSplitFocusDoesNotRecordMissingPaneFailure() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertEqual(recorder.focusedPaneIDs.last, "pane-2")
    XCTAssertTrue(recorder.failureReasons.isEmpty)
  }

  func testCreatingBonsplitSurfaceDoesNotMutateStoredWorkspaceTab() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      now: Date(timeIntervalSince1970: 10)
    )
    let originalTab = store.selectedTab
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    _ = projection.selectedBonsplitSurface()

    XCTAssertEqual(store.selectedTab, originalTab)
  }

  func testCachedBonsplitSurfaceReservesPaneIndexesForOwningWorkspaceTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let firstTabSurface = projection.bonsplitSurface(for: "tab-1") else {
      return XCTFail("Expected first workspace tab Bonsplit surface")
    }
    guard let firstTabPaneID = firstTabSurface.controller.focusedPaneId else {
      return XCTFail("Expected first workspace tab focused Bonsplit pane")
    }

    _ = store.createTab()
    firstTabSurface.splitRight(from: firstTabPaneID)

    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.tabs[0].paneContents.map(\.id), ["pane-1", "pane-3"])
    XCTAssertEqual(store.tabs[0].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.tabs[0].paneContents.map(\.effectiveTitle), ["Terminal 1", "Terminal 2"])
    XCTAssertEqual(store.tabs[0].layoutState.slotRecords.map(\.id), ["slot-1", "slot-3"])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.displayIndex), [1])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.effectiveTitle), ["Terminal 1"])
  }

  func testRecreatedBonsplitSurfacePreservesStoredSplitLayout() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let firstProjection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let firstSurface = firstProjection.selectedBonsplitSurface() else {
      return XCTFail("Expected initial Bonsplit surface")
    }
    guard let paneID = firstSurface.controller.focusedPaneId else {
      return XCTFail("Expected focused Bonsplit pane")
    }

    firstSurface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)

    let recreatedProjection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    guard let recreatedSurface = recreatedProjection.selectedBonsplitSurface() else {
      return XCTFail("Expected recreated Bonsplit surface")
    }

    XCTAssertEqual(recreatedSurface.ibudoPaneCount, 2)
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    guard case .split = store.selectedTab?.layoutState.root else {
      return XCTFail("Expected stored layout to remain split")
    }
  }

  func testCommandPaletteWorkspaceTabCreateRefreshesProjectionModel() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        if request.id.rawValue.hasPrefix("workspace_tab.") {
          projection?.refresh()
        }
      },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )

    runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("workspace_tab.create")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    guard
      let createIndex = runtime.commandPaletteController.flatRows.firstIndex(
        where: { $0.primaryAction.actionID == "workspace_tab.create" }
      )
    else {
      return XCTFail("Expected workspace_tab.create in command palette results")
    }
    runtime.commandPaletteController.moveSelection(createIndex)
    runtime.commandPaletteController.runSelected()

    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.model.tabs.count, 2)
  }
}

private final class RecordingPaneContentLifecycleRecorder: PaneContentLifecycleRecording {
  private(set) var focusedPaneIDs: [PaneContentID] = []
  private(set) var failureReasons: [String] = []

  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {}

  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    focusedPaneIDs.append(paneID)
  }

  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {}

  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date) {
    failureReasons.append(context.diagnosticCode ?? "")
  }
}
