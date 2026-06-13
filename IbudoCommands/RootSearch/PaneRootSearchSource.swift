import Foundation
import IbudoCore

public struct PaneRootSearchSource: Sendable {
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot)
      -> ActionAvailability = { _, _ in .available }
  ) {
    self.availability = availability
  }

  private func action(
    title: String,
    actionID: ActionID,
    payload: [String: ActionPayload],
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    RootSearchAction(
      title: title,
      actionID: actionID,
      payload: payload,
      enabled: availability(ActionRequest(id: actionID, payload: payload), context) == .available
    )
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    context.panes.map { pane in
      let payload = [
        "workspace_tab_id": ActionPayload.string(pane.workspaceTabID.rawValue),
        "pane_id": ActionPayload.string(pane.id.rawValue),
      ]
      return RootSearchRow(
        id: "pane:\(pane.id.rawValue)",
        kind: .pane,
        title: "Pane \(pane.index): \(pane.title)",
        subtitle: Self.label(for: pane.kind),
        category: "Navigation",
        typeLabel: RootSearchResultKind.pane.typeLabel,
        actionID: "pane.focus",
        context: .terminalPane,
        shortcutLabel: nil,
        primaryAction: action(
          title: "Focus Pane",
          actionID: "pane.focus",
          payload: payload,
          context: context.capturedActionContext
        ),
        secondaryActions: [
          action(
            title: "Close",
            actionID: "pane.close",
            payload: payload,
            context: context.capturedActionContext
          ),
          action(
            title: "Split Right",
            actionID: "pane.split_right",
            payload: payload,
            context: context.capturedActionContext
          ),
          action(
            title: "Split Down",
            actionID: "pane.split_down",
            payload: payload,
            context: context.capturedActionContext
          ),
          action(
            title: "Toggle Maximize",
            actionID: "pane.toggle_maximize",
            payload: payload,
            context: context.capturedActionContext
          ),
        ]
      )
    }
  }

  private static func label(for kind: PaneKind) -> String {
    switch kind {
    case .terminal:
      "Terminal"
    case .sshTerminal:
      "SSH"
    case .browser:
      "Browser"
    case .filePreview:
      "File Preview"
    case .changes:
      "Changes"
    case .capturedPanel:
      "Panel"
    }
  }
}
