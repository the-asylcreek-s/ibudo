import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension FocusTransitionCoordinatorTests {
  static func context(focusedPaneKind kind: PaneKind) -> ActionContextSnapshot {
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: kind,
      title: "Pane"
    )
    return context(
      tabID: "tab-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )
  }

  static func context(
    tabID: WorkspaceTabID,
    keyboardOwnerPane: PaneActionContext?,
    selectedPane: PaneActionContext? = nil,
    deliveryTargetPane: PaneActionContext? = nil,
    lastTerminalLikePane: TerminalLikeActionContext? = nil
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: "window-1",
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Tab"),
      keyboardOwnerPane: keyboardOwnerPane,
      selectedPane: selectedPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: lastTerminalLikePane
    )
  }
  class TrackingWindow: NSWindow {
    var requestedResponders: [NSResponder?] = []

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
      requestedResponders.append(responder)
      return super.makeFirstResponder(responder)
    }
  }

  final class RejectingRestoreWindow: TrackingWindow {
    var rejectNonNilResponders = false

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
      if rejectNonNilResponders, responder != nil {
        requestedResponders.append(responder)
        return false
      }
      return super.makeFirstResponder(responder)
    }
  }

  final class FocusTransitionTraceLineSink: @unchecked Sendable {
    private(set) var lines: [String] = []

    func enqueue(_ line: String) {
      lines.append(line)
    }

    func attributes(named name: String) throws -> [String: Any] {
      try attributes(named: name, diagnosticCode: nil)
    }

    func attributes(named name: String, diagnosticCode: String?) throws -> [String: Any] {
      try record(named: name, diagnosticCode: diagnosticCode).attributes
    }

    func record(named name: String, diagnosticCode: String?) throws -> (
      status: String?,
      attributes: [String: Any]
    ) {
      let entries = try lines.map { line in
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      }
      let entry = try XCTUnwrap(
        entries.first {
          guard $0["name"] as? String == name else {
            return false
          }
          guard let diagnosticCode else {
            return true
          }
          let attributes = $0["attributes"] as? [String: Any]
          return attributes?["diagnostic.code"] as? String == diagnosticCode
        })
      return (
        entry["status"] as? String,
        try XCTUnwrap(entry["attributes"] as? [String: Any])
      )
    }
  }
}
