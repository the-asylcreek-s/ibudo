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
      rows.append(
        row(
          title: "Cancel Pull Request Checkout", actionID: "github.cancel_checkout",
          payload: ["target_id": .string(repositoryTargetID)], context: context))
    }
    if let currentPullRequestTargetID {
      rows.append(
        row(
          title: "Open Current Pull Request", actionID: "github.open_pull_request",
          payload: ["target_id": .string(currentPullRequestTargetID)], context: context))
      rows.append(
        row(
          title: "Copy Current Pull Request URL", actionID: "github.copy_pull_request_url",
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

  /// One "Open" row per pull request in the loaded list, identical for local and forwarded workspaces.
  public func pullRequestRows(
    _ pullRequests: [GitHubPullRequestSummary],
    targetIDs: [GitHubPullRequestID: String],
    idPrefix: String,
    context: RootSearchContext
  ) -> [RootSearchRow] {
    guard context.activeContexts.contains(.gitPanel) else { return [] }
    let action: ActionID = "github.open_pull_request"
    return pullRequests.compactMap { summary in
      guard let target = targetIDs[summary.id] else { return nil }
      let payload: [String: ActionPayload] = ["target_id": .string(target)]
      guard availability(ActionRequest(id: action, payload: payload), context.capturedActionContext)
        == .available
      else { return nil }
      return RootSearchRow(
        // The target ID is new on every projection, so the row ID names the pull request instead.
        id: "\(idPrefix):\(summary.id.repositoryID.host):\(summary.id.repositoryID.nameWithOwner):"
          + "\(summary.id.number)",
        kind: .pullRequest,
        title: "#\(summary.id.number) \(summary.title)", subtitle: "Pull request",
        category: "GitHub", typeLabel: RootSearchResultKind.pullRequest.typeLabel,
        actionID: action, context: .gitPanel,
        primaryAction: RootSearchAction(title: "Open", actionID: action, payload: payload, enabled: true),
        secondaryActions: secondaryActions(target: target, context: context),
        usageID: RootSearchRow.itemUsageID(
          "pull-request", summary.id.repositoryID.host, summary.id.repositoryID.nameWithOwner,
          String(summary.id.number)))
    }
  }

  private func secondaryActions(
    target: String, context: RootSearchContext
  ) -> [RootSearchAction] {
    let base: [String: ActionPayload] = ["target_id": .string(target)]
    func action(
      _ title: String, _ id: ActionID, extra: [String: ActionPayload] = [:]
    ) -> RootSearchAction {
      let payload = base.merging(extra) { $1 }
      return RootSearchAction(
        title: title, actionID: id, payload: payload,
        availability: availability(
          ActionRequest(id: id, payload: payload), context.capturedActionContext))
    }
    return [
      action(
        "Open in Browser Pane", "github.open_pull_request",
        extra: ["destination": .string(GitHubPullRequestOpenDestination.embeddedBrowser.rawValue)]),
      action(
        "Open in Default Browser", "github.open_pull_request",
        extra: ["destination": .string(GitHubPullRequestOpenDestination.systemBrowser.rawValue)]),
      action("Checkout", "github.checkout_pull_request"),
      action("Close Pull Request", "github.close_pull_request"),
      action("Merge…", "github.open_merge_pull_request_modal"),
      action("Copy URL", "github.copy_pull_request_url"),
    ]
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
        title: "Run", actionID: actionID, payload: payload, enabled: true),
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
      ],
      actionCategory: .git)
  }
}
