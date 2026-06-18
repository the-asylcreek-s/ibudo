import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

enum WorkspaceTabGotoTarget {
  enum Resolution {
    case success(WorkspaceTabRecord)
    case failure(ActionUnavailable)
  }

  static func resolve(
    request: ActionRequest,
    tabs: [WorkspaceTabRecord]
  ) -> Resolution {
    guard let index = validIndex(in: request) else {
      return .failure(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    }

    guard !tabs.isEmpty else {
      return .failure(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }

    if index == 0 {
      return .success(tabs[tabs.count - 1])
    }

    guard let tab = tabs.first(where: { $0.displayIndex == index }) else {
      return .failure(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        ))
    }

    return .success(tab)
  }

  private static func validIndex(in request: ActionRequest) -> Int? {
    guard case .number(let value)? = request.payload["index"] else {
      return nil
    }
    guard value.isFinite,
      value.rounded(.towardZero) == value,
      (0.0...9.0).contains(value)
    else {
      return nil
    }
    return Int(value)
  }
}
