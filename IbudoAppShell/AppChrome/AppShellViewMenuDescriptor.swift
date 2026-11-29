import IbudoCommands
import IbudoCore

public struct AppShellViewMenuDescriptor: Equatable, Sendable {
  public struct Item: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let actionID: ActionID
    public let payload: [String: ActionPayload]

    public var request: ActionRequest {
      ActionRequest(id: actionID, payload: payload)
    }

    public init(
      id: String? = nil,
      title: String,
      actionID: ActionID,
      payload: [String: ActionPayload] = [:]
    ) {
      self.id = id ?? actionID.rawValue
      self.title = title
      self.actionID = actionID
      self.payload = payload
    }
  }

  public struct Section: Equatable, Sendable {
    public let title: String
    public let items: [Item]
  }

  public static let sections: [Section] = [
    Section(
      title: "Focus Pane",
      items: [
        Item(title: "Focus Left Split", actionID: "pane.focus_left"),
        Item(title: "Focus Right Split", actionID: "pane.focus_right"),
        Item(title: "Focus Up Split", actionID: "pane.focus_up"),
        Item(title: "Focus Down Split", actionID: "pane.focus_down"),
      ]),
    Section(
      title: "Move Pane",
      items: [
        Item(title: "Move to Left Split", actionID: "pane.move_left"),
        Item(title: "Move to Right Split", actionID: "pane.move_right"),
        Item(title: "Move to Up Split", actionID: "pane.move_up"),
        Item(title: "Move to Down Split", actionID: "pane.move_down"),
      ]),
    Section(
      title: "Split Pane",
      items: [
        Item(title: "Split Right", actionID: "pane.split_right"),
        Item(title: "Split Down", actionID: "pane.split_down"),
      ]),
    Section(
      title: "Maximize Pane",
      items: [
        Item(title: "Toggle Maximize", actionID: "pane.toggle_maximize")
      ]),
    Section(
      title: "Rename Pane",
      items: [
        Item(title: "Rename Pane...", actionID: "pane.rename"),
        Item(title: "Rename Tab...", actionID: "workspace_tab.rename"),
        Item(title: "Clear Pane Title", actionID: "pane.clear_title"),
      ]),
    Section(
      title: "Close Pane",
      items: [
        Item(title: "Close Pane", actionID: "pane.close")
      ]),
    Section(
      title: "Browser",
      items: [
        Item(title: "Back", actionID: "browser.back"),
        Item(title: "Forward", actionID: "browser.forward"),
        Item(title: "Reload", actionID: "browser.reload"),
        Item(title: "Copy URL", actionID: "browser.copy_url"),
        Item(title: "Focus Address Bar", actionID: "browser.focus_address_bar"),
        Item(title: "Focus WebView", actionID: "browser.focus_webview"),
        Item(title: "Open Externally", actionID: "browser.open_externally"),
      ]),
    Section(
      title: "Workspace Tab",
      items: numberedWorkspaceTabItems + [
        Item(
          id: "workspace_tab.goto.last",
          title: "Go to Last Tab",
          actionID: "workspace_tab.goto",
          payload: ["index": .number(0)]
        )
      ]),
  ]

  public static var paneOperations: [Item] {
    sections.flatMap(\.items)
  }

  private static let numberedWorkspaceTabItems = (1...9).map { index in
    Item(
      id: "workspace_tab.goto.\(index)",
      title: "Go to Tab \(index)",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(Double(index))]
    )
  }
}
