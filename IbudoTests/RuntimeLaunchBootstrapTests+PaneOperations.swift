import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
@testable import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testPaneToggleMaximizeKeepsStoreAndSurfaceInSync() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()

    let maximizeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      maximizeResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID, "pane-1")
    XCTAssertTrue(surface.controller.isSplitZoomed)

    let restoreResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      restoreResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID)
    XCTAssertFalse(surface.controller.isSplitZoomed)
  }

  func testPaneRenameUsesContextWorkspaceWhenItIsNotSelected() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = runtime.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore
    let baseContext = baseStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1",
      workspace: WorkspaceActionContext(id: "base", index: 1, name: "base")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "title": .string("Base renamed"),
        ]
      ),
      context: baseContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    XCTAssertEqual(baseStore.selectedTab?.paneContents.first?.effectiveTitle, "Base renamed")
    XCTAssertNotEqual(selectedStore.selectedTab?.paneContents.first?.effectiveTitle, "Base renamed")
  }

  func testPaneArrangementRejectsUnrepresentableIndexes() throws {
    let (runtime, _) = try Self.runtimeWithSplitSurface()
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    for actionID in ["pane.move_to_slot", "pane.reorder_in_slot"] as [ActionID] {
      for value in [1e300, 1.5] {
        var payload: [String: ActionPayload] = [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "target_index": .number(value),
        ]
        if actionID == "pane.move_to_slot" {
          payload["target_slot_id"] = .string("slot-2")
        }
        let result = runtime.actionDispatcher.dispatch(
          ActionRequest(id: actionID, payload: payload), context: context
        )
        guard case .unavailable(let unavailable) = result else {
          XCTFail("Expected invalid payload for \(actionID) and \(value), got \(result)")
          continue
        }
        XCTAssertEqual(unavailable.diagnosticCode, "invalid_payload")
        XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: runtime), ["pane-1"])
        XCTAssertEqual(Self.contentIDs(in: "slot-2", runtime: runtime), ["pane-2"])
      }
    }
  }

  func testPaneArrangementAvailabilityRequiresRegisteredSurface() throws {
    let runtime = try Self.runtime()
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first)
    let slot = try XCTUnwrap(tab.layoutState.slotRecords.first)
    let context = runtime.currentActionContext()
    let actionPayloads: [(ActionID, [String: ActionPayload])] = [
      ("pane.reorder_in_slot", ["target_index": .number(0)]),
      ("pane.move_to_slot", ["target_slot_id": .string(slot.id.rawValue)]),
      (
        "pane.split_with_pane",
        ["target_slot_id": .string(slot.id.rawValue), "edge": .string("right")]
      ),
    ]
    for (id, actionPayload) in actionPayloads {
      var payload = actionPayload
      payload["workspace_tab_id"] = .string(tab.id.rawValue)
      payload["pane_id"] = .string(pane.id.rawValue)
      let result = runtime.actionDispatcher.availability(
        ActionRequest(id: id, payload: payload), context: context)
      guard case .unavailable(let unavailable) = result else {
        XCTFail("Expected missing surface for \(id)")
        continue
      }
      XCTAssertEqual(unavailable.diagnosticCode, "missing_pane_surface")
    }
  }

  func testPaneArrangementAvailabilityRequiresDestinationInAddressedTab() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let store = runtime.workspaceTabStore
    _ = store.createTab()
    let foreignSlot = try XCTUnwrap(
      store.tabs.first(where: { $0.id != "tab-1" })?.layoutState.slotRecords.first?.id
    )
    _ = store.selectTab("tab-1")
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    func availability(_ actionID: ActionID, slot: String, edge: String = "right")
      -> ActionAvailability
    {
      var payload: [String: ActionPayload] = [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-2"),
        "target_slot_id": .string(slot),
      ]
      if actionID == "pane.split_with_pane" {
        payload["edge"] = .string(edge)
      }
      return runtime.actionDispatcher.availability(
        ActionRequest(id: actionID, payload: payload), context: context
      )
    }

    guard
      case .unavailable(let edgeError) =
        availability("pane.split_with_pane", slot: "slot-1", edge: "invalid")
    else { return XCTFail("Expected invalid edge to be unavailable") }
    XCTAssertEqual(edgeError.diagnosticCode, "invalid_pane_split_edge")

    let actions: [ActionID] = ["pane.move_to_slot", "pane.split_with_pane"]
    let invalidSlot = ActionAvailability.unavailable(
      ActionUnavailable(
        reason: "Destination slot is not in the addressed workspace tab.",
        diagnosticCode: "pane_target_slot_not_found"
      ))
    for actionID in actions {
      XCTAssertEqual(availability(actionID, slot: "slot-1"), .available)
      XCTAssertEqual(availability(actionID, slot: foreignSlot.rawValue), invalidSlot)
    }

    XCTAssertEqual(
      surface.performMoveToSlot(paneContentID: "pane-1", targetSlotID: "slot-2", targetIndex: nil),
      .succeeded
    )
    XCTAssertNil(Self.slotRecord("slot-1", runtime: runtime))
    for actionID in actions {
      XCTAssertEqual(availability(actionID, slot: "slot-1"), invalidSlot)
    }
  }

  func testRequiredPayloadPaneActionsDispatchThroughSurfaceMethods() throws {
    let (reorderRuntime, reorderSurface, reorderAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    XCTAssertEqual(
      reorderSurface.performMoveToSlot(
        paneContentID: "pane-2",
        targetSlotID: "slot-1",
        targetIndex: nil
      ),
      .succeeded
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: reorderRuntime), ["pane-1", "pane-2"])
    let reorderPrepareCallCount = reorderAdapter.prepareCallCount
    let reorderResult = reorderRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.reorder_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_index": .number(0),
        ]
      ),
      context: reorderRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      reorderResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.reorder_in_slot"))
    )
    Self.assertPaneContent(
      "pane-2",
      isRunningIn: reorderRuntime,
      preparedBy: reorderAdapter,
      unchangedFrom: reorderPrepareCallCount
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: reorderRuntime), ["pane-2", "pane-1"])
    XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: reorderRuntime), "pane-2")
    XCTAssertEqual(
      reorderRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(reorderAdapter.focusedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(
      reorderRuntime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(
      reorderSurface.controller.keyboardFocusedPaneId,
      reorderSurface.paneID(for: "pane-2")
    )

    let (moveToSlotRuntime, moveToSlotSurface, moveToSlotAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    let moveToSlotPrepareCallCount = moveToSlotAdapter.prepareCallCount
    let moveToSlotResult = moveToSlotRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.move_to_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "target_slot_id": .string("slot-2"),
        ]
      ),
      context: moveToSlotRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      moveToSlotResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.move_to_slot"))
    )
    Self.assertPaneContent(
      "pane-1",
      isRunningIn: moveToSlotRuntime,
      preparedBy: moveToSlotAdapter,
      unchangedFrom: moveToSlotPrepareCallCount
    )
    XCTAssertNil(Self.slotRecord("slot-1", runtime: moveToSlotRuntime))
    XCTAssertEqual(
      Self.contentIDs(in: "slot-2", runtime: moveToSlotRuntime),
      ["pane-2", "pane-1"]
    )
    XCTAssertEqual(Self.selectedContentID(in: "slot-2", runtime: moveToSlotRuntime), "pane-1")
    XCTAssertEqual(
      moveToSlotRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-1"
    )
    XCTAssertEqual(moveToSlotAdapter.focusedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(
      moveToSlotRuntime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-1"
    )
    XCTAssertEqual(
      moveToSlotSurface.controller.keyboardFocusedPaneId,
      moveToSlotSurface.paneID(for: "pane-1")
    )

    let (splitWithPaneRuntime, splitWithPaneSurface, splitWithPaneAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    let splitWithPanePrepareCallCount = splitWithPaneAdapter.prepareCallCount
    let splitWithPaneResult = splitWithPaneRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_slot_id": .string("slot-1"),
          "edge": .string("right"),
        ]
      ),
      context: splitWithPaneRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      splitWithPaneResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_with_pane"))
    )
    Self.assertPaneContent(
      "pane-2",
      isRunningIn: splitWithPaneRuntime,
      preparedBy: splitWithPaneAdapter,
      unchangedFrom: splitWithPanePrepareCallCount
    )
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.layoutState.slotRecords.count,
      2
    )
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.layoutState.root.leafSlotIDs,
      ["slot-1", "slot-3"]
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: splitWithPaneRuntime), ["pane-1"])
    XCTAssertEqual(Self.contentIDs(in: "slot-3", runtime: splitWithPaneRuntime), ["pane-2"])
    XCTAssertEqual(Self.selectedContentID(in: "slot-3", runtime: splitWithPaneRuntime), "pane-2")
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(splitWithPaneAdapter.focusedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(
      splitWithPaneRuntime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(
      splitWithPaneSurface.controller.keyboardFocusedPaneId,
      splitWithPaneSurface.paneID(for: "pane-2")
    )
  }

  func testPaneFocusInSlotDispatchFocusesSecondSameSlotTerminalPane() throws {
    let (runtime, _, adapter) = try Self.runtimeWithSameSlotPaneStack()
    let prepareCallCount = adapter.prepareCallCount
    let focusedCallCount = adapter.focusedPaneContentIDs.count

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "index": .number(2),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_in_slot")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: runtime), "pane-2")
    XCTAssertEqual(adapter.prepareCallCount, prepareCallCount)
    XCTAssertEqual(Array(adapter.focusedPaneContentIDs.dropFirst(focusedCallCount)), ["pane-2"])
  }

  func testPaneFocusInSlotDispatchCanFocusSecondSameSlotNonTerminalPane() throws {
    let (runtime, _, adapter) = try Self.runtimeWithSameSlotPaneStack()
    let focusedCallCount = adapter.focusedPaneContentIDs.count
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents[1])
    let browserPane = PaneContentRecord(
      id: pane.id,
      displayIndex: pane.displayIndex,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(pane.id, with: browserPane, in: "tab-1"),
      .replaced(oldPaneContentID: pane.id, newPaneContentID: browserPane.id)
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "index": .number(2),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_in_slot")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: runtime), "pane-2")
    XCTAssertEqual(adapter.focusedPaneContentIDs.count, focusedCallCount)
  }

  func testPaneFocusInSlotInvalidIndexesAreUnavailableWithoutFocusMutation() throws {
    let invalidPayloads: [[String: ActionPayload]] = [
      [:],
      ["index": .string("2")],
      ["index": .number(1.5)],
      ["index": .number(.infinity)],
      ["index": .number(0)],
      ["index": .number(10)],
    ]

    for payload in invalidPayloads {
      let (runtime, _, adapter) = try Self.runtimeWithSameSlotPaneStack()
      let focusedCallCount = adapter.focusedPaneContentIDs.count
      var requestPayload = payload
      requestPayload["workspace_tab_id"] = .string("tab-1")
      requestPayload["pane_id"] = .string("pane-1")
      let request = ActionRequest(id: "pane.focus_in_slot", payload: requestPayload)

      XCTAssertEqual(
        runtime.actionDispatcher.registry.descriptor(for: "pane.focus_in_slot")?.availability(
          request,
          runtime.currentActionContext(focusedWindowID: "window-1")
        ),
        .unavailable(
          ActionUnavailable(
            reason: "Pane slot index is invalid.",
            diagnosticCode: "invalid_pane_slot_index"
          ))
      )

      if case .number? = payload["index"] {
        let result = runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1")
        )

        XCTAssertEqual(
          result,
          .unavailable(
            ActionUnavailable(
              reason: "Pane slot index is invalid.",
              diagnosticCode: "invalid_pane_slot_index"
            ))
        )
      }
      XCTAssertEqual(
        runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
        "pane-1"
      )
      XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: runtime), "pane-1")
      XCTAssertEqual(adapter.focusedPaneContentIDs.count, focusedCallCount)
    }
  }

  func testPaneFocusInSlotNineWithFewerThanNineSameSlotPanesIsUnavailable() throws {
    let (runtime, _, adapter) = try Self.runtimeWithSameSlotPaneStack()
    let focusedCallCount = adapter.focusedPaneContentIDs.count

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "index": .number(9),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Focus pane in slot is unavailable.",
          diagnosticCode: "pane_slot_index_not_found"
        ))
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      "pane-1"
    )
    XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: runtime), "pane-1")
    XCTAssertEqual(adapter.focusedPaneContentIDs.count, focusedCallCount)
  }

  func testSSHProfileDispatchKeepsSelectedSurfaceAndStoreInSync() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try XCTUnwrap(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertNil(sshPane.terminalContext)
    XCTAssertNotNil(sshPane.sshTerminalContext)
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), [sshPane.id])
    XCTAssertNotNil(adapter.sshPrepareRequests.first?.ownedConnection)
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(surface.mappedTabCount, selectedTab.paneContents.count)
    let focusedPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let focusedTabID = try XCTUnwrap(surface.controller.selectedTab(inPane: focusedPaneID)?.id)
    XCTAssertEqual(surface.placeholderItem(for: focusedTabID)?.id, sshPane.id)
  }

  func testSSHProfileDispatchUsesContextTabWhenItIsNotSelected() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let store = runtime.workspaceTabStore
    let selectedTabID = store.selectedTabID
    guard case .created(let targetTabID) = store.createTab() else {
      return XCTFail("Expected workspace tab creation to succeed")
    }
    let targetContext = store.actionContext(
      tabID: targetTabID,
      focusedWindowID: "window-1",
      workspace: runtime.workspaceStore.selectedWorkspaceActionContext()
    )
    XCTAssertEqual(store.selectTab(selectedTabID), .selected(selectedTabID))

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: targetContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let selectedTab = try XCTUnwrap(store.tabs.first { $0.id == selectedTabID })
    let targetTab = try XCTUnwrap(store.tabs.first { $0.id == targetTabID })
    XCTAssertNil(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    let sshPane = try XCTUnwrap(targetTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), [sshPane.id])
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(
      runtime.actionContext(tabID: targetTabID, focusedWindowID: "window-1")?.keyboardOwnerPane?.id,
      sshPane.id
    )
  }

  func testSSHProfileDispatchCreatesAndPreparesWithoutRegisteredSurface() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    XCTAssertNotNil(projection.selectedBonsplitSurface())
    runtime.bonsplitWorkspaceTabSurfaceRegistry.unregisterMissing(activeTabIDs: [])

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try XCTUnwrap(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertNil(runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: selectedTab.id))
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), [sshPane.id])
    XCTAssertNotNil(adapter.sshPrepareRequests.first?.ownedConnection)
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(selectedTab.focusState.selectedPaneContentID, sshPane.id)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      sshPane.id
    )
  }

  func testSSHProfileLaunchFailureRecordsSSHActivityWithoutRawArgv() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    adapter.failedSSHPaneIDs = ["pane-2"]
    let lines = InMemoryTraceLineSink()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), ["pane-2"])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-2")?.state, .failed)
    XCTAssertTrue(
      lines.lines.filter { $0.contains(#""name":"ssh.launch_failed""#) }.contains {
        record in
        record.contains(#""pane_content_id":"pane-2""#)
          && record.contains(#""diagnostic.code":"terminalRuntimeUnavailable""#)
      })
    XCTAssertFalse(lines.lines.contains { $0.contains(#""argv""#) })

    let event = try XCTUnwrap(
      try runtime.activityEventStore.recent(limit: 10).first {
        $0.draft.eventType == "ssh.launch.failed"
      }?.draft)
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertEqual(Set(event.metadata.keys), ["producer_kind", "producer_instance"])
    XCTAssertEqual(event.metadata["producer_kind"], .string("client"))
  }

  func testSSHProfileRuntimeAcceptanceUsesHostManagedSSHSeamAndRoutesExit() async throws {
    let (runtime, surface, adapter, lines) = try Self.runtimeWithHostManagedSSHDebugHarness()

    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "127.0.0.1"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try XCTUnwrap(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertEqual(sshPane.kind, .sshTerminal)
    XCTAssertEqual(selectedTab.focusState.selectedPaneContentID, sshPane.id)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: sshPane.id)?.state, .pendingSurface)
    XCTAssertTrue(adapter.hostManagedSSHStartRequests.isEmpty)

    adapter.startHostManagedSSH(for: sshPane.id)

    let startRequest = try XCTUnwrap(adapter.hostManagedSSHStartRequests.first)
    XCTAssertEqual(adapter.hostManagedSSHStartRequests.count, 1)
    XCTAssertEqual(startRequest.paneContentID, sshPane.id)
    XCTAssertEqual(startRequest.argv.executable, "/bin/sh")
    XCTAssertNotNil(startRequest.ownedConnection)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: sshPane.id)?.state,
      .running
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents
        .first { $0.id == sshPane.id }?.sshTerminalContext?.processState,
      .running
    )
    XCTAssertTrue(
      lines.lines.contains {
        $0.contains(#""name":"terminal.ssh.process_state""#)
          && $0.contains(#""ssh_process_state":"running""#)
      }
    )
    XCTAssertEqual(adapter.lifecycleCounters[sshPane.id], 1)

    adapter.simulateSSHExit(
      sshPane.id,
      report: .statusOnly(.exited(code: 42))
    )

    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: sshPane.id)?.state,
      .destroyed
    )
    XCTAssertFalse(
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.id == sshPane.id }
        ?? true
    )
    XCTAssertFalse(
      surface.controller.allTabIds.contains { tabID in
        surface.placeholderItem(for: tabID)?.id == sshPane.id
      })
    XCTAssertTrue(
      lines.lines.contains { $0.contains(#""name":"terminal.lifecycle.process_exit""#) })
    XCTAssertTrue(
      lines.lines.contains {
        $0.contains(#""name":"terminal.process_exit.closed_pane""#)
          && $0.contains(#""activity_event.category":"ssh""#)
      })
    for rawSSHValue in ["127.0.0.1", "debug-user", "argv"] {
      XCTAssertFalse(lines.lines.contains { $0.contains(rawSSHValue) })
    }

    let exitEvent = try XCTUnwrap(
      try runtime.activityEventStore.recent(limit: 20).first {
        $0.draft.eventType == "terminal.process_exit.closed_pane"
      }?.draft)
    XCTAssertEqual(exitEvent.category, .ssh)
    XCTAssertEqual(exitEvent.context.paneKind, .sshTerminal)
    XCTAssertEqual(exitEvent.context.paneID, sshPane.id)
    for rawSSHValue in ["127.0.0.1", "debug-user", "argv"] {
      XCTAssertFalse(String(describing: exitEvent).contains(rawSSHValue))
    }
  }

  private static func runtimeWithSplitSurfaceAndTerminalAdapter() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    adapter: RecordingRuntimeMetadataTerminalAdapter
  ) {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface, adapter)
  }

  private static func runtimeWithSameSlotPaneStack() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    adapter: RecordingRuntimeMetadataTerminalAdapter
  ) {
    let (runtime, surface, adapter) = try runtimeWithSplitSurfaceAndTerminalAdapter()
    XCTAssertEqual(
      surface.performMoveToSlot(
        paneContentID: "pane-2",
        targetSlotID: "slot-1",
        targetIndex: nil
      ),
      .succeeded
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: runtime), ["pane-1", "pane-2"])
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
    return (runtime, surface, adapter)
  }

  private static func slotRecord(
    _ slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> PaneSlotRecord? {
    runtime.workspaceTabStore.selectedTab?.layoutState.slotRecords.first { $0.id == slotID }
  }

  private static func contentIDs(
    in slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> [PaneContentID]? {
    slotRecord(slotID, runtime: runtime)?.contentIDs
  }

  private static func selectedContentID(
    in slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> PaneContentID? {
    slotRecord(slotID, runtime: runtime)?.selectedContentID
  }

  private static func assertPaneContent(
    _ paneContentID: PaneContentID,
    isRunningIn runtime: IbudoRuntime,
    preparedBy adapter: RecordingRuntimeMetadataTerminalAdapter,
    unchangedFrom prepareCallCount: Int,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(adapter.prepareCallCount, prepareCallCount, file: file, line: line)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: paneContentID)?.paneContentID,
      paneContentID,
      file: file,
      line: line
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: paneContentID)?.state,
      .running,
      file: file,
      line: line
    )
    XCTAssertTrue(
      runtime.workspaceTabStore.selectedTab?.paneContents.contains {
        $0.id == paneContentID
      } == true,
      file: file,
      line: line
    )
  }
}
