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

  func testFocusingAPaneBehindTheMaximizedOneBringsItBackOnScreen() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let maximize = ActionRequest(
      id: "pane.toggle_maximize",
      payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")])
    _ = runtime.actionDispatcher.dispatch(
      maximize, context: runtime.currentActionContext(focusedWindowID: "window-1"))
    XCTAssertTrue(surface.controller.isSplitZoomed)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "pane.focus_right"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))

    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    XCTAssertEqual(tab.focusState.selectedPaneContentID, "pane-2")
    XCTAssertNil(tab.maximizedPaneContentID)
    XCTAssertFalse(surface.controller.isSplitZoomed)
  }

  func testMaximizingAPaneThatIsNotFocusedGivesItTheKeyboard() throws {
    let (runtime, surface, adapter) = try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
    let focusedCallCount = adapter.focusedPaneContentIDs.count
    func toggle() -> ActionDispatchResult {
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.toggle_maximize",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-2")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1"))
    }

    XCTAssertEqual(toggle(), .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID, "pane-2")
    XCTAssertTrue(surface.controller.isSplitZoomed)
    XCTAssertEqual(Array(adapter.focusedPaneContentIDs.dropFirst(focusedCallCount)), ["pane-2"])

    // Restoring and maximizing the selected pane leaves the keyboard alone, such as in the composer.
    _ = toggle()
    _ = toggle()
    XCTAssertTrue(surface.controller.isSplitZoomed)
    XCTAssertEqual(Array(adapter.focusedPaneContentIDs.dropFirst(focusedCallCount)), ["pane-2"])
  }

  func testMaximizingAPaneInAHiddenTabLeavesTheKeyboardWhereItIs() async throws {
    let (runtime, surface, adapter) = try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1"))
    let store = runtime.workspaceTabStore
    let shownTab = try XCTUnwrap(store.selectedTab)
    XCTAssertNotEqual(shownTab.id, "tab-1")
    let keyboardOwner = try XCTUnwrap(runtime.paneKeyboardOwner(in: shownTab.id))
    let focusedCallCount = adapter.focusedPaneContentIDs.count

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-2")]),
      context: store.actionContext(tabID: "tab-1", focusedWindowID: "window-1"))

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize")))
    let hiddenTab = try XCTUnwrap(store.tabs.first { $0.id == "tab-1" })
    XCTAssertEqual(hiddenTab.maximizedPaneContentID, "pane-2")
    XCTAssertEqual(hiddenTab.focusState.selectedPaneContentID, "pane-2")
    XCTAssertTrue(surface.controller.isSplitZoomed)
    XCTAssertEqual(runtime.paneKeyboardOwner(in: shownTab.id), keyboardOwner)
    XCTAssertEqual(adapter.focusedPaneContentIDs.count, focusedCallCount)
  }

  func testSwitchingPanesInsideTheMaximizedSlotKeepsStoreAndSurfaceInSync() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let store = runtime.workspaceTabStore
    guard case .created(let siblingID) = store.createLocalTerminalPane(in: "tab-1") else {
      return XCTFail("Expected a third pane")
    }
    _ = store.movePaneContent(siblingID, to: "slot-1", in: "tab-1")
    surface.installRestoredTab(try XCTUnwrap(store.selectedTab))
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
    func toggle() {
      _ = runtime.actionDispatcher.dispatch(
        ActionRequest(id: "pane.toggle_maximize"),
        context: runtime.currentActionContext(focusedWindowID: "window-1"))
    }

    toggle()
    XCTAssertEqual(surface.performFocus(paneContentID: siblingID), .succeeded)
    XCTAssertEqual(store.selectedTab?.maximizedPaneContentID, siblingID)
    XCTAssertTrue(surface.controller.isSplitZoomed)

    toggle()
    XCTAssertNil(store.selectedTab?.maximizedPaneContentID)
    XCTAssertFalse(surface.controller.isSplitZoomed)
  }

  func testPaneRenameUsesContextWorkspaceWhenItIsNotSelected() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let channel = recordPaneTitleCommands(on: runtime)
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
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.first?.arguments, ["paneID": "pane-1", "title": "Base renamed"])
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
    let (runtime, _) = try Self.runtimeWithSplitSurface()
    let store = runtime.workspaceTabStore
    guard case .created(let foreignTabID) = store.createTab(),
      let foreignPaneID = store.tabs.first(where: { $0.id == foreignTabID })?.paneContents.first?.id
    else { return XCTFail("Expected foreign tab") }
    let foreignSlot: PaneSlotID = "slot-foreign"
    XCTAssertEqual(
      store.applyBonsplitLayoutSnapshot(
        .initial(slotID: foreignSlot, paneContentID: foreignPaneID, now: Date()),
        to: foreignTabID),
      .applied(foreignTabID))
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

    _ = store.movePaneContent("pane-1", to: "slot-2", in: "tab-1")
    XCTAssertNil(Self.slotRecord("slot-1", runtime: runtime))
    for actionID in actions {
      XCTAssertEqual(availability(actionID, slot: "slot-1"), invalidSlot)
    }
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
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    guard case .succeeded(let receipt) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(receipt.actionID, "ssh.connect_profile")
    let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try XCTUnwrap(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertNil(sshPane.terminalContext)
    XCTAssertNotNil(sshPane.sshTerminalContext)
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(surface.mappedTabCount, selectedTab.paneContents.count)
    let focusedPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let focusedTabID = try XCTUnwrap(surface.controller.selectedTab(inPane: focusedPaneID)?.id)
    XCTAssertEqual(surface.placeholderItem(for: focusedTabID)?.id, sshPane.id)
  }

  func testSSHProfileDispatchUsesContextTabAndLeavesFocusWhenItIsNotSelected() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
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

    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: targetContext
    )

    guard case .succeeded(let receipt) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(receipt.actionID, "ssh.connect_profile")
    let selectedTab = try XCTUnwrap(store.tabs.first { $0.id == selectedTabID })
    let targetTab = try XCTUnwrap(store.tabs.first { $0.id == targetTabID })
    XCTAssertNil(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    let sshPane = try XCTUnwrap(targetTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertNotEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(store.selectedTabID, selectedTabID)
  }

  func testSSHProfileDispatchCreatesWithoutRegisteredSurface() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    XCTAssertNotNil(projection.selectedBonsplitSurface())
    runtime.bonsplitWorkspaceTabSurfaceRegistry.unregisterMissing(activeTabIDs: [])

    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    guard case .succeeded(let receipt) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(receipt.actionID, "ssh.connect_profile")
    let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try XCTUnwrap(selectedTab.paneContents.first { $0.kind == .sshTerminal })
    XCTAssertNil(runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: selectedTab.id))
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, sshPane.id)
    XCTAssertEqual(selectedTab.focusState.selectedPaneContentID, sshPane.id)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      sshPane.id
    )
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
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(
      runtime.workspaceTabStore.splitTestPane(
        from: "pane-1", surface: surface,
        prepare: { runtime.terminalRuntimeBootstrap.prepare($0, in: $1) }))
    let rootPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface, adapter)
  }

  private static func runtimeWithSameSlotPaneStack() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    adapter: RecordingRuntimeMetadataTerminalAdapter
  ) {
    let (runtime, surface, adapter) = try runtimeWithSplitSurfaceAndTerminalAdapter()
    _ = runtime.workspaceTabStore.movePaneContent("pane-2", to: "slot-1", in: "tab-1")
    surface.installRestoredTab(try XCTUnwrap(runtime.workspaceTabStore.selectedTab))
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
