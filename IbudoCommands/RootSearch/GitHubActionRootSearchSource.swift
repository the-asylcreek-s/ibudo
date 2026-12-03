import IbudoCore

public struct GitHubActionRootSearchSource: Sendable {
  private let repositoryTargetID: String?
  private let currentPullRequestTargetID: String?
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    repositoryTargetID: String?,
    currentPullRequestTargetID: String?,
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.repositoryTargetID = repositoryTargetID
    self.currentPullRequestTargetID = currentPullRequestTargetID
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard context.activeContexts.contains(.gitPanel) else { return [] }
    var rows: [RootSearchRow?] = []
    if let repositoryTargetID {
      rows.append(
        row(
          title: "Sync Pull Requests", actionID: "github.refresh_pull_requests",
          payload: ["target_id": .string(repositoryTargetID)], context: context))
      rows.append(
        row(
          title: "Create Pull Request", actionID: "github.open_create_pull_request_modal",
          payload: ["target_id": .string(repositoryTargetID)], context: context))
    }
    if let currentPullRequestTargetID {
      rows.append(
        row(
          title: "Open Current Pull Request", actionID: "github.open_pull_request",
          payload: ["target_id": .string(currentPullRequestTargetID)], context: context))
      rows.append(
        row(
          title: "Checkout Current Pull Request", actionID: "github.checkout_pull_request",
          payload: ["target_id": .string(currentPullRequestTargetID)], context: context))
      rows.append(
        row(
          title: "Close Current Pull Request", actionID: "github.close_pull_request",
          payload: ["target_id": .string(currentPullRequestTargetID)], context: context))
      rows.append(
        row(
          title: "Merge Current Pull Request",
          actionID: "github.open_merge_pull_request_modal",
          payload: ["target_id": .string(currentPullRequestTargetID)], context: context))
    }
    return rows.compactMap { $0 }
  }

  private func row(
    title: String,
    actionID: ActionID,
    payload: [String: ActionPayload],
    context: RootSearchContext
  ) -> RootSearchRow? {
    let request = ActionRequest(id: actionID, payload: payload)
    guard availability(request, context.capturedActionContext) == .available else { return nil }
    return RootSearchRow(
      id: "action:\(actionID.rawValue)", kind: .action, title: title,
      subtitle: "git", category: "Navigation", typeLabel: "Command",
      actionID: actionID, context: .gitPanel,
      primaryAction: RootSearchAction(
        title: "Open Command", actionID: actionID, payload: payload, enabled: true),
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
      ],
      actionCategory: .git)
  }
}
