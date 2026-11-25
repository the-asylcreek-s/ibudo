import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@MainActor
extension TerminalRuntimeClosePolicyTests {
  func testRestoredManagedSSHWithoutResourcePublishesFailureWithoutConnecting() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    runtime.terminalRuntimeRegistry.destroy("pane-1")
    // Restore starts with a fresh registry, independent of the fixture's preparation history.
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    XCTAssertNil(registry.sshProcessSnapshot(for: "pane-1"))
    let localLaunches = adapter.prepareRequests.count
    let directSSHLaunches = adapter.sshPrepareRequests.count
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let transport = ManagedSSHCloseUnavailableTransport()
    let finished = expectation(description: "Restored connection failure published")
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: registry, workspaceStore: { runtime.workspaceStore },
      persist: {
        XCTFail("Restoration must not launch a replacement")
        return false
      },
      didUpdate: { pane, _ in
        guard pane.sshTerminalContext?.processState == .launchFailed else { return }
        finished.fulfill()
      })
    managed.prepare(pane, in: "tab-1", isRestored: true, configuration: nil)
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(
      registry.sshStartupProgress(for: "pane-1")?.phase,
      .stopped(.connectionFailed))
    let calls = await transport.calls
    XCTAssertEqual(calls, 0)
    XCTAssertNil(registry.managedSSHResource(for: "pane-1"))

    XCTAssertEqual(adapter.prepareRequests.count, localLaunches)
    XCTAssertEqual(adapter.sshPrepareRequests.count, directSSHLaunches)
  }

  func testManagedSSHPaneCloseWaitsForOwnerAcknowledgment() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    _ = store.createTab()
    _ = store.selectTab("tab-1")
    let before = store.selectedTab
    let destroyedBefore = adapter.destroyedPaneContentIDs
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let target = PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true)
    var ownerCloses = 0
    var layoutRemovals = 0
    var acknowledged = false
    let result = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: target, context: context,
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { ids in
        ownerCloses += 1
        XCTAssertEqual(ids, ["pane-1"])
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        XCTAssertEqual(store.selectedTab, before)
        XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBefore)

        for _ in 0..<6 {
          let duplicate = await PaneActionHandlers.dispatchCloseAcknowledged(
            target: target, context: context,
            store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
            managedSSHPaneIDs: ["pane-1"],
            closeManagedSSH: { _ in XCTFail("Duplicate reached the owner") },
            onPaneClosed: { _ in XCTFail("Duplicate removed the pane") },
            surfaceForTab: { _ in surface })
          XCTAssertEqual(duplicate, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
        }
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        XCTAssertEqual(store.selectedTab, before)
        acknowledged = true
      },
      onPaneClosed: { _ in
        XCTAssertTrue(acknowledged)
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        layoutRemovals += 1
      },
      surfaceForTab: { _ in surface })
    XCTAssertEqual(ownerCloses, 1)
    XCTAssertEqual(layoutRemovals, 1)
    XCTAssertTrue(store.managedSSHCloseState.paneIDs.isEmpty)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBefore + ["pane-1"])
  }

  func testBroaderCloseCanBeRetriedAfterManagedSSHPaneClose() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    _ = runtime.workspaceStore.createWorkspace(name: "Managed SSH")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let store = runtime.workspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: paneID), .succeeded)
    try Self.replacePaneWithSSHTerminal(paneID, in: runtime)
    _ = store.createTab()
    _ = store.selectTab(tab.id)

    let result = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: PaneActionTarget(tabID: tab.id, paneID: paneID, paneIDWasRequested: true),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: [paneID],
      closeManagedSSH: { _ in
        let tabClose = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
          tab.id, store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          managedSSHPaneIDs: [paneID],
          closeManagedSSH: { _ in XCTFail("Blocked tab close reached the owner") })
        guard case .unavailable(let unavailable) = tabClose else {
          return XCTFail("Expected the tab close to request a retry")
        }
        XCTAssertEqual(unavailable.diagnosticCode, "close_in_progress")
        let deletion = try await runtime.actionDispatcher.dispatchAsync(
          ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string(workspaceID.rawValue)]),
          context: runtime.currentActionContext(focusedWindowID: "window-1"))
        XCTAssertEqual(deletion, tabClose)
      }, surfaceForTab: { _ in surface })
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(store.selectedTab?.paneContents.count, 1)
    let retry = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
      tab.id, store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: [], closeManagedSSH: nil)
    XCTAssertEqual(retry, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
  }

  func testTabCloseAfterSplitDuringSolePaneCloseRequestsRetry() async throws {
    let runtime = try Self.runtime(
      adapter: RecordingClosePolicyTerminalRuntimeAdapter(), lastPaneExitPolicy: .closeWorkspaceTab)
    let store = runtime.workspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let surface = try Self.selectedSurface(runtime)
    try Self.replacePaneWithSSHTerminal(paneID, in: runtime)
    _ = store.createTab()
    _ = store.selectTab(tab.id)

    _ = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: PaneActionTarget(tabID: tab.id, paneID: paneID, paneIDWasRequested: true),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      lastPaneExitPolicy: .closeWorkspaceTab, managedSSHPaneIDs: [paneID],
      closeManagedSSH: { _ in
        XCTAssertEqual(surface.performSplitRight(targetPaneContentID: paneID), .succeeded)
        let tabClose = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
          tab.id, store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          managedSSHPaneIDs: [paneID],
          closeManagedSSH: { _ in XCTFail("Blocked tab close reached the owner") })
        guard case .unavailable(let unavailable) = tabClose else {
          return XCTFail("A tab with panes outside the running close must request a retry")
        }
        XCTAssertEqual(unavailable.diagnosticCode, "close_in_progress")
      }, surfaceForTab: { _ in surface })
    XCTAssertTrue(store.managedSSHCloseState.coveredPaneIDs.isEmpty)
  }

  func testWorkspaceDeleteAfterSplitDuringRunningDeletionRequestsRetry() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    _ = runtime.workspaceStore.createWorkspace(name: "Managed SSH")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let store = runtime.workspaceTabStore
    let paneID = try XCTUnwrap(store.selectedTab?.paneContents.first?.id)
    let request = ActionRequest(
      id: "workspace.delete", payload: ["workspace_id": .string(workspaceID.rawValue)])
    func deleteAgain() async throws -> ActionDispatchResult {
      try await runtime.actionDispatcher.dispatchAsync(
        request, context: runtime.currentActionContext(focusedWindowID: "window-1"))
    }
    // Stands in for a deletion that is waiting on the SSH owner.
    store.managedSSHCloseState.begin(.workspace, covering: [paneID], managedPaneIDs: [paneID])

    let duplicate = try await deleteAgain()
    XCTAssertEqual(duplicate, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: paneID), .succeeded)
    guard case .unavailable(let unavailable) = try await deleteAgain() else {
      return XCTFail("A workspace with panes outside the running deletion must request a retry")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "close_in_progress")
    XCTAssertTrue(runtime.workspaceStore.workspaces.contains { $0.id == workspaceID })
  }

  func testManagedSSHTabCloseCoversLocalPaneWhileWaitingForOwner() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    _ = store.createTab()
    _ = store.selectTab("tab-1")
    let before = store.selectedTab

    let result = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
      "tab-1", store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { ids in
        XCTAssertEqual(ids, ["pane-1"])
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        let repeatedTabClose = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
          "tab-1", store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          managedSSHPaneIDs: ["pane-1"],
          closeManagedSSH: { _ in XCTFail("Repeated tab close reached the owner") })
        XCTAssertEqual(
          repeatedTabClose, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))

        let localClose = await PaneActionHandlers.dispatchCloseAcknowledged(
          target: PaneActionTarget(tabID: "tab-1", paneID: "pane-2", paneIDWasRequested: true),
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          managedSSHPaneIDs: [], closeManagedSSH: nil,
          onPaneClosed: { _ in XCTFail("Local close changed the batch layout") },
          surfaceForTab: { _ in surface })
        XCTAssertEqual(localClose, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
        XCTAssertEqual(store.selectedTab, before)
      })
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertFalse(store.tabs.contains { $0.id == "tab-1" })
    XCTAssertTrue(store.managedSSHCloseState.coveredPaneIDs.isEmpty)
  }

  func testManagedSSHUncertainPaneClosePreservesLayoutAndResources() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    let before = store.selectedTab
    let destroyedBefore = adapter.destroyedPaneContentIDs
    let target = PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let result = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: target, context: context,
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { _ in
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        throw URLError(.networkConnectionLost)
      },
      onPaneClosed: { _ in XCTFail("An uncertain close must keep the pane") },
      surfaceForTab: { _ in surface })
    guard case .failed(let failure) = result else { return XCTFail("Expected unconfirmed close") }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "managed_ssh_close_unconfirmed")
    XCTAssertEqual(store.selectedTab, before)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBefore)
    XCTAssertTrue(store.managedSSHCloseState.paneIDs.isEmpty)

    var retried = false
    let retry = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: target, context: context,
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { _ in
        XCTAssertEqual(store.managedSSHCloseState.paneIDs, ["pane-1"])
        retried = true
      },
      surfaceForTab: { _ in surface })
    XCTAssertTrue(retried)
    XCTAssertEqual(retry, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertTrue(store.managedSSHCloseState.paneIDs.isEmpty)
  }

  func testManagedSSHExitDuringExplicitCloseWaitsForAcknowledgement() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    let result = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: store, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { _ in
        XCTAssertTrue(store.updateSSHClosePending(true, for: "pane-1"))
        adapter.emitProcessExit("pane-1", status: .exited(code: 0))
        XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
        await Task.yield()
      }, surfaceForTab: { _ in surface })
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-2"])
  }

  func testManagedSSHBusyPaneCloseDoesNotContactOwnerBeforeConfirmation() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    let prompt = Self.prompt(id: "managed-close")
    adapter.closeResults["pane-1"] = .requiresConfirmation(prompt)
    let before = runtime.workspaceTabStore.selectedTab
    let result = await PaneActionHandlers.dispatchCloseAcknowledged(
      target: PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: runtime.workspaceTabStore, terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: ["pane-1"],
      closeManagedSSH: { _ in XCTFail("Confirmation has not been accepted") },
      surfaceForTab: { _ in surface })
    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab, before)
  }

  func testManagedSSHTabCloseRequiresAcknowledgmentAndRejectsChangedContext() async throws {
    for mode in 0...2 {
      let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
      let runtime = try Self.runtime(adapter: adapter)
      _ = runtime.workspaceTabStore.createTab()
      let before = runtime.workspaceTabStore.tabs
      let destroyedBefore = adapter.destroyedPaneContentIDs
      let result = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
        "tab-1", store: runtime.workspaceTabStore,
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
        managedSSHPaneIDs: ["pane-1"],
        closeManagedSSH: { _ in
          XCTAssertEqual(runtime.workspaceTabStore.tabs, before)
          if mode == 0 { throw URLError(.networkConnectionLost) }
          if mode == 1 { _ = runtime.workspaceTabStore.selectTab("tab-1") }
        })
      if mode == 2 {
        XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
        XCTAssertFalse(runtime.workspaceTabStore.tabs.contains { $0.id == "tab-1" })
      } else {
        XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), before.map(\.id))
        XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBefore)
        if mode == 0 {
          guard case .failed = result else { return XCTFail("Expected unconfirmed close") }
        } else {
          guard case .unavailable = result else { return XCTFail("Expected stale context") }
        }
      }
    }
  }

  func testPersistedManagedSSHTabCannotCloseWithoutOwnerRuntime() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let pending = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    XCTAssertTrue(
      runtime.workspaceTabStore.updateSSHServerConnection(
        resource: nil, pending: pending, for: "pane-1"))
    _ = runtime.workspaceTabStore.createTab()
    let before = runtime.workspaceTabStore.tabs
    let result = await WorkspaceTabActionHandlers.closeWorkspaceTabAcknowledged(
      "tab-1", store: runtime.workspaceTabStore,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      managedSSHPaneIDs: [], closeManagedSSH: nil)
    guard case .failed = result else { return XCTFail("Expected unavailable owner") }
    XCTAssertEqual(runtime.workspaceTabStore.tabs, before)
  }

  func testManagedSSHWorkspaceCloseFailurePreservesWorkspaceAndQuitDoesNotCloseOwner() async throws
  {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.workspaceStore.createWorkspace(name: "Managed SSH")
    let store = runtime.workspaceTabStore
    let tabID = try XCTUnwrap(store.selectedTab?.id)
    let paneID = try XCTUnwrap(store.selectedTab?.paneContents.first?.id)
    try Self.replacePaneWithSSHTerminal(paneID, in: runtime)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    XCTAssertTrue(store.updateSSHServerConnection(resource: nil, pending: operation, for: paneID))
    let transport = ManagedSSHCloseUnavailableTransport()
    runtime.terminalRuntimeBootstrap.managedSSHRuntime = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: { true }, didUpdate: { _, _ in })
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let before = store.tabs
    let destroyedBefore = adapter.destroyedPaneContentIDs
    let result = await runtime.deleteWorkspaceAcknowledged(workspaceID)
    guard case .failed = result else { return XCTFail("Expected unconfirmed close") }
    XCTAssertEqual(store.tabs.map(\.id), before.map(\.id))
    XCTAssertEqual(store.tabs.first?.layoutState, before.first?.layoutState)
    XCTAssertEqual(store.tabs.first?.paneContents.first?.sshTerminalContext?.closePending, true)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, destroyedBefore)
    XCTAssertTrue(runtime.workspaceStore.workspaces.contains { $0.id == workspaceID })
    let afterFailedClose = store.tabs
    let callsBeforeQuit = await transport.calls
    XCTAssertGreaterThan(callsBeforeQuit, 0)
    let quitAccepted = await runtime.applicationWillTerminate(confirmQuit: { true }).value
    XCTAssertTrue(quitAccepted)
    let callsAfterQuit = await transport.calls
    XCTAssertEqual(callsAfterQuit, callsBeforeQuit)
    XCTAssertEqual(store.tabs.first?.id, tabID)
    XCTAssertEqual(store.tabs, afterFailedClose)
  }

  func testManagedSSHClosePersistsIntentBeforeOwnerContactAndKeepsOriginalReference() async throws {
    for hasResource in [false, true] {
      let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
      try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
      let operation = ServerSSHPendingConnection(
        owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
      let resource = ServerSSHConnectionResource(
        owner: operation.owner, connectionID: UUID().uuidString, generation: UUID().uuidString,
        terminalID: "terminal", profileID: UUID().uuidString, profileRevision: 1)
      XCTAssertTrue(
        runtime.workspaceTabStore.updateSSHServerConnection(
          resource: hasResource ? resource : nil, pending: hasResource ? nil : operation,
          for: "pane-1"))
      let transport = ManagedSSHCloseUnavailableTransport()
      var persistedContext: SSHTerminalPaneContext?
      let managed = ManagedSSHConnectionRuntime(
        service: ServerSSHService(client: ServerServiceClient(transport: transport)),
        registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
        persist: {
          persistedContext =
            runtime.workspaceTabStore.selectedTab?.paneContents.first?
            .sshTerminalContext
          return true
        }, didUpdate: { _, _ in })
      do {
        try await managed.close(paneIDs: ["pane-1"])
        XCTFail("Expected unavailable owner")
      } catch {}
      let calls = await transport.calls
      XCTAssertGreaterThan(calls, 0)
      XCTAssertEqual(persistedContext?.closePending, true)
      XCTAssertEqual(persistedContext?.serverResource, hasResource ? resource : nil)
      XCTAssertEqual(persistedContext?.pendingServerConnection, hasResource ? nil : operation)
      XCTAssertEqual(
        runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext,
        persistedContext)
    }
  }

  func testManagedSSHClosePersistenceFailureDoesNotContactOwner() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    XCTAssertTrue(
      runtime.workspaceTabStore.updateSSHServerConnection(
        resource: nil, pending: operation, for: "pane-1"))
    let before = runtime.workspaceTabStore.tabs
    let transport = ManagedSSHCloseUnavailableTransport()
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: { false }, didUpdate: { _, _ in XCTFail("Unpersisted intent was published") })
    do {
      try await managed.close(paneIDs: ["pane-1"])
      XCTFail("Expected persistence failure")
    } catch {}
    let calls = await transport.calls
    XCTAssertEqual(calls, 0)
    XCTAssertEqual(runtime.workspaceTabStore.tabs, before)
  }

  func testManagedSSHCloseWaitsForLayoutRejectionBeforeReturningFailure() async throws {
    let sessionTransport = SessionPersistenceTransport(replies: [.conflict], pauseFirstSubmit: true)
    let database = try StorageTestFixture.migratedDatabase()
    let writer = ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: sessionTransport), identity: sessionTransport.identity),
      revision: "first", owner: .local(removedTabCleanup: database.requestFileSearchCleanup))
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/close-policy-ibudo-test.sock"),
      configuration: nil, database: database, serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let store = runtime.workspaceTabStore
    XCTAssertTrue(store.updateSSHServerConnection(resource: nil, pending: operation, for: "pane-1"))

    let sshTransport = ManagedSSHCloseUnavailableTransport()
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: sshTransport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: {
        await runtime.sessionPersistenceCoordinator?.writeNowAndWait(reason: "ssh.connection") == true
      },
      didUpdate: { _, _ in XCTFail("Unpersisted intent was published") })

    let close = Task { try await managed.close(paneIDs: ["pane-1"]) }
    await sessionTransport.waitForFirstSubmit()
    let before = await sshTransport.calls
    XCTAssertEqual(before, 0)
    await sessionTransport.resumeFirstSubmit()
    do {
      try await close.value
      XCTFail("Expected the rejected save to prevent close")
    } catch ManagedSSHConnectionRuntime.CloseFailure.persistenceUnavailable {}
    let after = await sshTransport.calls
    XCTAssertEqual(after, 0)
    XCTAssertTrue(writer.failed)
    XCTAssertEqual(store.selectedTab?.paneContents.first?.sshTerminalContext?.closePending, false)
    XCTAssertEqual(store.selectedTab?.paneContents.first?.sshTerminalContext?.pendingServerConnection, operation)
  }

  func testRestoredPendingManagedSSHCloseResumesReleaseWithoutAttaching() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let store = runtime.workspaceTabStore
    XCTAssertTrue(store.updateSSHServerConnection(resource: nil, pending: operation, for: "pane-1"))
    XCTAssertTrue(store.updateSSHClosePending(true, for: "pane-1"))
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first)
    let transport = ManagedSSHPendingCloseRestoreTransport(operation: operation)
    let finished = expectation(description: "Restored close acknowledged")
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: {
        XCTFail("Restoration must use the persisted operation")
        return false
      },
      didUpdate: { pane, _ in
        XCTAssertEqual(pane.sshTerminalContext?.processState, .exited)
        finished.fulfill()
      })
    managed.prepare(pane, in: "tab-1", isRestored: true, configuration: nil)
    await fulfillment(of: [finished], timeout: 2)
    let methods = await transport.methods
    XCTAssertEqual(methods.filter { $0 == "ssh.connections.operation" }.count, 1)
    XCTAssertEqual(methods.filter { $0 == "ssh.exchange.release" }.count, 1)
    XCTAssertFalse(methods.contains("ssh.connections.read"))
    XCTAssertFalse(methods.contains("ssh.exchange.begin"))
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.first?.sshTerminalContext?.closePending, true)
  }

  func testRestoredManagedSSHResourceCloseDoesNotReadOrAttachAfterUncertainClose() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: UUID().uuidString,
      generation: UUID().uuidString, terminalID: "terminal", profileID: UUID().uuidString,
      profileRevision: 1)
    let store = runtime.workspaceTabStore
    XCTAssertTrue(store.updateSSHServerConnection(resource: resource, pending: nil, for: "pane-1"))
    XCTAssertTrue(store.updateSSHClosePending(true, for: "pane-1"))
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first)
    let transport = ManagedSSHPendingCloseRestoreTransport(operation: nil)
    let finished = expectation(description: "Uncertain restored close remains visible")
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: {
        XCTFail("Restoration must use the persisted resource")
        return false
      },
      didUpdate: { pane, _ in
        XCTAssertEqual(pane.sshTerminalContext?.processState, .launchFailed)
        finished.fulfill()
      })
    managed.prepare(pane, in: "tab-1", isRestored: true, configuration: nil)
    await fulfillment(of: [finished], timeout: 2)
    let methods = await transport.methods
    XCTAssertTrue(methods.contains("ssh.exchange.begin"))
    XCTAssertFalse(methods.contains("ssh.connections.read"))
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.first?.sshTerminalContext?.closePending, true)
    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.sshTerminalContext?.serverResource, resource)
  }

  func testManagedSSHCloseDuringReceiptReleaseCannotAttachLate() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    runtime.terminalRuntimeRegistry.destroy("pane-1")
    let store = runtime.workspaceTabStore
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first)
    guard case .profile(let profileID, let revision, _) = pane.sshTerminalContext?.launchIdentity
    else { return XCTFail("Expected profile identity") }
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let connectionID = UUID().uuidString
    let resource = ServerSSHConnectionResource(
      owner: operation.owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: profileID.uuidString,
      profileRevision: revision.rawValue, operationID: operation.operationID)
    XCTAssertTrue(store.updateSSHServerConnection(resource: nil, pending: operation, for: "pane-1"))
    let restoredPane = try XCTUnwrap(store.selectedTab?.paneContents.first)
    let transport = ManagedSSHBlockedReceiptReleaseTransport(
      resource: resource, operation: operation)
    let intentPersisted = expectation(description: "Close intent persisted during release")
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: {
        if store.selectedTab?.paneContents.first?.sshTerminalContext?.closePending == true {
          intentPersisted.fulfill()
        }
        return true
      }, didUpdate: { _, _ in })
    managed.prepare(restoredPane, in: "tab-1", isRestored: true, configuration: nil)
    await transport.waitForRelease()
    let close = Task { try await managed.close(paneIDs: ["pane-1"]) }
    await fulfillment(of: [intentPersisted], timeout: 2)
    await transport.finishRelease()
    do {
      try await close.value
      XCTFail("Expected unavailable owner close")
    } catch {}
    XCTAssertNotEqual(
      runtime.terminalRuntimeRegistry.sshStartupProgress(for: "pane-1")?.phase,
      .stopped(.remoteServicesUnavailable(nil)))
    XCTAssertNotEqual(
      store.selectedTab?.paneContents.first?.sshTerminalContext?.processState, .launchFailed)
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.first?.sshTerminalContext?.closePending, true)
    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.sshTerminalContext?.serverResource, resource)
  }
}

private actor ManagedSSHCloseUnavailableTransport: ServerServiceTransport {
  var calls = 0

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    calls += 1
    throw URLError(.networkConnectionLost)
  }
}

private actor ManagedSSHPendingCloseRestoreTransport: ServerServiceTransport {
  let operation: ServerSSHPendingConnection?
  var methods: [String] = []

  init(operation: ServerSSHPendingConnection?) { self.operation = operation }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    methods.append(method)
    var reply: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(call["id"] as? String),
      "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0,
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    } else if method == "ssh.connections.operation" {
      reply["error"] = ["code": "missing_connection", "message": "Missing"]
    } else if let operation {
      XCTAssertTrue(["ssh.exchange.status", "ssh.exchange.release"].contains(method))
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      XCTAssertEqual(payload["id"] as? String, operation.operationID)
      reply["result"] = [
        "id": operation.operationID, "state": "staging", "received": 2, "size": 2, "revision": 0,
      ]
    } else {
      XCTAssertEqual(method, "ssh.exchange.begin")
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      XCTAssertEqual(payload["method"] as? String, "ssh.close")
      throw URLError(.networkConnectionLost)
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}

private actor ManagedSSHBlockedReceiptReleaseTransport: ServerServiceTransport {
  let resource: ServerSSHConnectionResource
  let operation: ServerSSHPendingConnection
  private var releaseStarted = false
  private var releaseObserver: CheckedContinuation<Void, Never>?
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  init(resource: ServerSSHConnectionResource, operation: ServerSSHPendingConnection) {
    self.resource = resource
    self.operation = operation
  }

  func waitForRelease() async {
    if releaseStarted { return }
    await withCheckedContinuation { releaseObserver = $0 }
  }

  func finishRelease() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    let result: [String: Any]
    switch method {
    case "server.info":
      result = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    case "ssh.connections.operation":
      let encodedResource = try JSONSerialization.jsonObject(with: JSONEncoder().encode(resource))
      result = ["resource": encodedResource, "state": "connected", "closed": false]
    case "ssh.exchange.release":
      releaseStarted = true
      releaseObserver?.resume()
      releaseObserver = nil
      await withCheckedContinuation { releaseContinuation = $0 }
      result = [
        "id": operation.operationID, "state": "completed", "received": 2, "size": 2,
        "revision": 0,
      ]
    default:
      XCTAssertEqual(method, "ssh.exchange.begin")
      throw URLError(.networkConnectionLost)
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try XCTUnwrap(call["id"] as? String),
        "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0, "result": result,
      ],
    ])
  }
}
