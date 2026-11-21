import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testDuplicateWorkspaceDeletionPreservesUIReceiptAndReportsSocketFailure() async throws {
    let runtime = try Self.runtime()
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let tabStore = runtime.selectedWorkspaceTabStore
    let panes = Set(tabStore.tabs.flatMap(\.paneContents).map(\.id))
    tabStore.managedSSHCloseState.begin(.workspace, covering: panes, managedPaneIDs: panes)
    defer {
      tabStore.managedSSHCloseState.end(.workspace, covering: panes, managedPaneIDs: panes)
    }

    let dispatcher = runtime.commandRoutingRuntime.dispatcher
    let request = ActionRequest(
      id: "workspace.delete", payload: ["workspace_id": .string(workspaceID.rawValue)])
    let context = runtime.currentActionContext()
    let ui = try await dispatcher.dispatchAsync(request, context: context)
    guard case .succeeded = ui else {
      return XCTFail("Expected the UI to acknowledge the existing close")
    }
    let socket = try await WorkspaceDeletionDispatch.$reportsInProgress.withValue(true) {
      try await dispatcher.dispatchAsync(request, context: context)
    }
    let response = LocalControlResponse.localControlDispatchResponse(requestID: nil, result: socket)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "close_in_progress")
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, workspaceID)
  }

  func testWorkspaceDeletionRejectsBaseBeforeCleanupStarts() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    let result: WorkspaceDeletionRuntimeResult =
      runtime.deleteWorkspace(WorkspaceStore.defaultWorkspaceID)

    XCTAssertEqual(
      result,
      .protectedDefault(WorkspaceStore.defaultWorkspaceID)
    )
    XCTAssertTrue(adapter.closeRequests.isEmpty)
    XCTAssertEqual(
      runtime.workspaceStore.workspaces.map { $0.id }, [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
  }

  func testWorkspaceDeletionBlockedByTerminalConfirmationDoesNotMutateWorkspaces() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let beforeIDs = runtime.workspaceStore.workspaces.map { $0.id }
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    adapter.onClose = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
      XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
    }

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    guard case .requiresConfirmation(let confirmation) = result else {
      return XCTFail("Expected terminal close confirmation")
    }
    XCTAssertEqual(confirmation.message, prompt.message)
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_blocked"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(attributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace.name"] as? String, "Feature")
    XCTAssertEqual(attributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(attributes["workspace.selected_tab_id"] as? String, "tab-2")
    XCTAssertEqual(
      attributes["diagnostic.code"] as? String,
      "terminal_close_requires_confirmation"
    )
  }

  func testWorkspaceDeletionBlockedBySSHTerminalConfirmationDoesNotMutateWorkspaces() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
    let beforeIDs = runtime.workspaceStore.workspaces.map(\.id)
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    guard case .requiresConfirmation(let confirmation) = result else {
      return XCTFail("Expected terminal close confirmation")
    }
    XCTAssertEqual(confirmation.message, prompt.message)
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), beforeIDs)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
  }

  func testWorkspaceDeletionRejectsStalePlanBeforeTerminalEffects() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceSSHTerminal(in: runtime, host: "prod")
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)

    guard case .requiresConfirmation(let confirmation) = runtime.deleteWorkspace(workspaceID) else {
      return XCTFail("Expected terminal close confirmation")
    }
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [paneID])

    _ = runtime.selectedWorkspaceTabStore.createTab()
    let tabsAfterMutation = runtime.selectedWorkspaceTabStore.tabs
    let selectedTabAfterMutation = runtime.selectedWorkspaceTabStore.selectedTabID
    let processStateAfterMutation = runtime.terminalRuntimeRegistry
      .sshProcessSnapshot(for: paneID)?.state
    let ownerAfterMutation = try XCTUnwrap(runtime.paneOwner(for: paneID))

    let result = runtime.deleteWorkspace(
      workspaceID,
      confirmation: .confirmed(confirmation.id)
    )

    XCTAssertEqual(result, .stalePlan(workspaceID))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [paneID])
    XCTAssertTrue(adapter.cancelledPaneContentIDs.isEmpty)
    XCTAssertTrue(adapter.terminatedPaneContentIDs.isEmpty)
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", workspaceID])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, workspaceID)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.tabs, tabsAfterMutation)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTabID, selectedTabAfterMutation)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: paneID)?.state,
      processStateAfterMutation
    )
    let ownerAfterRetry = try XCTUnwrap(runtime.paneOwner(for: paneID))
    XCTAssertEqual(ownerAfterRetry.workspaceID, ownerAfterMutation.workspaceID)
    XCTAssertEqual(ownerAfterRetry.workspaceTabID, ownerAfterMutation.workspaceTabID)
    XCTAssertEqual(ownerAfterRetry.paneContentID, ownerAfterMutation.paneContentID)
  }

  func testWorkspaceDeletionBlockedByTerminalCloseFailureEmitsTrace() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let failure = TerminalRuntimeFailure(code: .terminalHandleMismatch, paneContentID: paneID)
    adapter.closeResults[paneID] = .failed(failure)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .failed(failure))
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_blocked"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(attributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace.name"] as? String, "Feature")
    XCTAssertEqual(attributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(attributes["workspace.selected_tab_id"] as? String, "tab-2")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "terminal_close_failed")
  }

  func testAsyncWorkspaceSwitcherDeletionReportsTerminalCloseFailure() async throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    adapter.closeResults[paneID] = .failed(
      TerminalRuntimeFailure(code: .terminalHandleMismatch, paneContentID: paneID))

    let feedback = expectation(description: "async close presents its failure")
    var messages: [String] = []
    let result = dispatchCloseActionIfAsync(
      ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string(workspaceID.rawValue)]),
      context: runtime.currentActionContext(), runtime: runtime,
      source: "workspace_switcher", tracing: ActionDispatchTraceContext(),
      refresh: {},
      showFailure: {
        messages.append($0)
        feedback.fulfill()
      }
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    await fulfillment(of: [feedback], timeout: 2)
    XCTAssertEqual(messages, ["Terminal close failed."])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, workspaceID)
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
  }

  func testWorkspaceDeletionClosesDestroysOwnedTerminalsBeforeCommit() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseID = runtime.workspaceStore.selectedWorkspaceID
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let firstPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let beforeIDs = runtime.workspaceStore.workspaces.map { $0.id }
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    adapter.onClose = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
      XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
    }

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .deleted(workspaceID, selectedWorkspaceID: baseID))
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [firstPaneID, secondPaneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [firstPaneID, secondPaneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, [baseID])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, baseID)
    XCTAssertNil(runtime.paneOwner(for: firstPaneID))
    XCTAssertNil(runtime.paneOwner(for: secondPaneID))
  }

  func testWorkspaceDeletionCleansUpNonTerminalPaneLifecycleAndDestroysTerminals() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let terminalPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let browserPaneID = PaneContentID("pane-browser")
    let browserPane = PaneContentRecord(
      id: browserPaneID,
      displayIndex: 2,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    let applyResult = runtime.selectedWorkspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(firstPaneID: terminalPaneID, secondPaneID: browserPaneID),
      appendingPaneContent: browserPane
    )
    XCTAssertEqual(applyResult, .applied("tab-2"))

    let result = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .deleted(workspaceID, selectedWorkspaceID: "base"))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [terminalPaneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [terminalPaneID])
    XCTAssertNil(runtime.paneOwner(for: terminalPaneID))
    XCTAssertNil(runtime.paneOwner(for: browserPaneID))

    let closeKinds = try Self.parseTraceObjects(from: lines.lines, named: "pane.lifecycle.close")
      .compactMap { record -> String? in
        let attributes = record["attributes"] as? [String: Any]
        return attributes?["pane.kind"] as? String
      }
    XCTAssertEqual(closeKinds, ["terminal", "browser"])
  }

  func testSelectedWorkspaceDeletionRefreshesProjectionToFallbackWorkspace() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceDeletionTerminalAdapter() },
      workspaceProjectionInvalidationObserver: {
        projection?.refresh()
      },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let baseSurfaceBeforeCreate = try XCTUnwrap(projection?.selectedBonsplitSurface())
    _ = runtime.createWorkspace(name: "Feature")
    let featureSurface = try XCTUnwrap(projection?.selectedBonsplitSurface())

    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertFalse(baseSurfaceBeforeCreate.controller.isInteractive)
    XCTAssertTrue(featureSurface.controller.isInteractive)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace("workspace-1")

    XCTAssertEqual(result, .deleted("workspace-1", selectedWorkspaceID: "base"))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection?.actionContext().workspaceTab?.id, "tab-1")
    XCTAssertFalse(featureSurface.controller.isInteractive)
    let fallbackSurface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    XCTAssertEqual(fallbackSurface.workspaceTabID, "tab-1")
    XCTAssertEqual(runtime.selectedBonsplitSurface()?.workspaceTabID, "tab-1")
  }

  func testRuntimeCreateWorkspacePreparesSelectedDefaultTerminal() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    let result = runtime.createWorkspace(name: "Feature")

    XCTAssertEqual(result, .created("workspace-1"))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-2")
  }

  func testRuntimeDispatchesWorkspaceActionsThroughActionDispatcher() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceDeletionTerminalAdapter() },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.rename"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces[1].name, "Renamed")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.next"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.previous"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
  }

  func testWorkspaceCreateUsesGeneratedNamesForMissingEmptyAndWhitespaceNames() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    for request in [
      ActionRequest(id: "workspace.create"),
      ActionRequest(id: "workspace.create", payload: ["name": .string("")]),
      ActionRequest(id: "workspace.create", payload: ["name": .string("   ")]),
    ] {
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
        .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
      )
    }

    XCTAssertEqual(
      runtime.workspaceStore.workspaces.map(\.name),
      ["base", "Workspace 2", "Workspace 3", "Workspace 4"]
    )
  }

  func testWorkspaceDeleteDispatchConfirmationUsesTerminalPromptID() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let request = ActionRequest(
      id: "workspace.delete",
      payload: ["workspace_id": .string("workspace-1")]
    )
    let firstResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let confirmation) = firstResult else {
      return XCTFail("Expected terminal close confirmation")
    }
    adapter.closeResults[paneID] = .closed(paneID)
    let retryResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(confirmation.id)
    )

    XCTAssertEqual(retryResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userConfirmed(prompt.id)]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [paneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")
  }

  func testWorkspaceDeleteDispatchPromptsForMultipleTerminalsBeforeDeleting() throws {
    let adapter = ConfirmingWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let firstPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let firstPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(firstPaneID.rawValue)")
    let secondPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(secondPaneID.rawValue)")
    let request = ActionRequest(
      id: "workspace.delete",
      payload: ["workspace_id": .string("workspace-1")]
    )
    adapter.onPreflight = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", "workspace-1"])
    }
    adapter.onTerminate = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    }

    let firstResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let firstConfirmation) = firstResult else {
      return XCTFail("Expected first terminal close confirmation")
    }
    let secondResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(firstConfirmation.id)
    )
    guard case .requiresConfirmation(let secondConfirmation) = secondResult else {
      return XCTFail("Expected second terminal close confirmation")
    }
    let destroyedBeforeFinalConfirmation = adapter.destroyedPaneContentIDs
    let workspaceIDsBeforeFinalConfirmation = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBeforeFinalConfirmation = runtime.workspaceStore.selectedWorkspaceID
    let finalResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(secondConfirmation.id)
    )

    XCTAssertTrue(destroyedBeforeFinalConfirmation.isEmpty)
    XCTAssertEqual(workspaceIDsBeforeFinalConfirmation, ["base", "workspace-1"])
    XCTAssertEqual(selectedWorkspaceBeforeFinalConfirmation, "workspace-1")
    XCTAssertEqual(finalResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.paneContentID),
      [
        firstPaneID,
        secondPaneID,
        firstPaneID,
        secondPaneID,
        secondPaneID,
      ]
    )
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [
        .userRequested,
        .userRequested,
        .userConfirmed(firstPrompt.id),
        .userRequested,
        .userConfirmed(secondPrompt.id),
      ]
    )
    XCTAssertEqual(adapter.cancelledPaneContentIDs, [])
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [firstPaneID, secondPaneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [firstPaneID, secondPaneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")
  }

  func testWorkspaceDeletionDoesNotCloseConfirmedSSHPaneBeforeLaterConfirmation() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let firstPaneID = try prepareSelectedWorkspaceSSHTerminal(in: runtime, host: "first")
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceSSHTerminal(in: runtime, host: "second")
    let firstPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(firstPaneID.rawValue)")
    let secondPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(secondPaneID.rawValue)")
    adapter.closeResults[firstPaneID] = .requiresConfirmation(firstPrompt)
    adapter.closeResults[secondPaneID] = .requiresConfirmation(secondPrompt)
    let processStatesBefore = [firstPaneID, secondPaneID].map {
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: $0)?.state
    }

    guard case .requiresConfirmation(let firstConfirmation) = runtime.deleteWorkspace(workspaceID)
    else {
      return XCTFail("Expected first terminal close confirmation")
    }
    adapter.closeResults[firstPaneID] = .closed(firstPaneID)
    let secondResult = runtime.deleteWorkspace(
      workspaceID, confirmation: .confirmed(firstConfirmation.id))

    guard case .requiresConfirmation(let secondConfirmation) = secondResult else {
      return XCTFail("Expected second terminal close confirmation")
    }
    XCTAssertEqual(secondConfirmation.message, secondPrompt.message)
    XCTAssertEqual(
      adapter.closeRequests.map(\.paneContentID),
      [firstPaneID, secondPaneID, firstPaneID, secondPaneID]
    )
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userRequested, .userConfirmed(firstPrompt.id), .userRequested]
    )
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      [firstPaneID, secondPaneID].map {
        runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: $0)?.state
      },
      processStatesBefore
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")
  }

  func testWorkspaceTabCreateUsesContextWorkspaceWhenItIsNotSelected() throws {
    let runtime = try Self.runtime()
    let selectedWorkspaceID = runtime.workspaceStore.selectedWorkspaceID
    guard
      case .created(let targetWorkspaceID) = runtime.workspaceStore.createWorkspace(name: "Feature")
    else {
      return XCTFail("Expected workspace creation to succeed")
    }
    let targetWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == targetWorkspaceID }
    )
    let targetTab = try XCTUnwrap(targetWorkspace.tabStore.selectedTab)
    let targetContext = ActionContextSnapshot(
      workspace: WorkspaceActionContext(
        id: targetWorkspace.id,
        index: targetWorkspace.displayIndex,
        name: targetWorkspace.name
      ),
      workspaceTab: WorkspaceTabContext(
        id: targetTab.id,
        index: targetTab.displayIndex,
        title: targetTab.actionContextTitle
      )
    )
    XCTAssertEqual(
      runtime.workspaceStore.selectWorkspace(selectedWorkspaceID),
      .selected(selectedWorkspaceID)
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: targetContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let selectedWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == selectedWorkspaceID }
    )
    let updatedTargetWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == targetWorkspaceID }
    )
    XCTAssertEqual(selectedWorkspace.tabStore.tabs.count, 1)
    XCTAssertEqual(updatedTargetWorkspace.tabStore.tabs.count, 2)
  }
}

@MainActor
private func prepareSelectedWorkspaceTerminal(in runtime: IbudoRuntime) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
  return pane.id
}

@MainActor
private func prepareSelectedWorkspaceSSHTerminal(
  in runtime: IbudoRuntime,
  host: String
) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  let sshPane = PaneContentRecord(
    id: pane.id,
    displayIndex: pane.displayIndex,
    kind: .sshTerminal,
    sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: host)),
    fallbackTitle: "ssh \(host)"
  )
  XCTAssertEqual(
    runtime.selectedWorkspaceTabStore.replacePaneContent(pane.id, with: sshPane, in: tab.id),
    .replaced(oldPaneContentID: pane.id, newPaneContentID: pane.id)
  )
  runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
  return pane.id
}

private func workspaceDeletionClosePrompt(id: ActionConfirmationID) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: id,
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

@MainActor
final class WorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter, TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter, TerminalCloseCancellationAdapter
{
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var onClose: (() -> Void)?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var cancelledPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    onClose?()
    closeRequests.append((paneContentID, reason))
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    onClose?()
    closeRequests.append((paneContentID, reason))
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func terminateChild(_ paneContentID: PaneContentID) {
    terminatedPaneContentIDs.append(paneContentID)
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    cancelledPaneContentIDs.append(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}

@MainActor
private final class ConfirmingWorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter,
  TerminalCloseCancellationAdapter, TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter
{
  var onPreflight: (() -> Void)?
  var onTerminate: (() -> Void)?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var cancelledPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []
  private var closingHandles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    guard handles.contains(paneContentID) else {
      return .notRunning(paneContentID)
    }

    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneContentID.rawValue)")
    switch reason {
    case .userRequested:
      return .requiresConfirmation(prompt)
    case .userConfirmed(let confirmationID) where confirmationID == prompt.id:
      closingHandles.insert(paneContentID)
      return .closed(paneContentID)
    case .userConfirmed:
      return .requiresConfirmation(prompt)
    case .paneDestroyed, .runtimeFailed:
      closingHandles.insert(paneContentID)
      return .closed(paneContentID)
    }
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    onPreflight?()
    closeRequests.append((paneContentID, reason))
    guard handles.contains(paneContentID) else {
      return .notRunning(paneContentID)
    }

    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneContentID.rawValue)")
    switch reason {
    case .userRequested:
      return .requiresConfirmation(prompt)
    case .userConfirmed(let confirmationID) where confirmationID == prompt.id:
      return .closed(paneContentID)
    case .userConfirmed:
      return .requiresConfirmation(prompt)
    case .paneDestroyed, .runtimeFailed:
      return .closed(paneContentID)
    }
  }

  func terminateChild(_ paneContentID: PaneContentID) {
    onTerminate?()
    terminatedPaneContentIDs.append(paneContentID)
    closingHandles.insert(paneContentID)
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    guard closingHandles.remove(paneContentID) != nil else {
      return
    }
    cancelledPaneContentIDs.append(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
    closingHandles.remove(paneContentID)
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
