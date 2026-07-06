import Foundation
import IbudoCore
import IbudoDiagnostics

struct ToolPaneNavigationTraceRecorder {
  private let runtimeTraceRecorder: RuntimeTraceRecorder?

  init(runtimeTraceRecorder: RuntimeTraceRecorder?) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func record(
    _ diagnosticCase: ToolPaneNavigationDiagnosticCase,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    result: ToolPaneNavigationResult,
    diagnosticCode: String? = nil
  ) {
    guard let runtimeTraceRecorder else {
      return
    }
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane.id": .string(paneID.rawValue),
      "navigation.direction": .string(direction.rawValue),
      "navigation.result": .string(result.rawValue),
    ]
    if let workspaceID {
      attributes["workspace.id"] = .string(workspaceID.rawValue)
    }
    if let workspaceTabID {
      attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: diagnosticCase.rawValue,
      category: .diagnostics,
      attributes: attributes
    )
    span.finish(status: result == .handledMovement ? .succeeded : .failed)
  }
}
