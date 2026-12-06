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
  func testRuntimeDispatchesWorkspaceNavigationThroughActionDispatcher() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceDeletionTerminalAdapter() },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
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
  }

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
