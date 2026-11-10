import Foundation
import IbudoCore

public struct GitBranchRootSearchSource: Sendable {
  private let repositoryID: GitRepositoryID
  private let branches: [GitBranchEntry]?
  private let status: GitBranchSnapshot
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    repositoryID: GitRepositoryID,
    branches: [GitBranchEntry]?,
    status: GitBranchSnapshot,
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.repositoryID = repositoryID
    self.branches = branches
    self.status = status
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let branches,
      let repo = context.capturedActionContext.repo,
      repo.contextGeneration != nil,
      GitRepositoryPath.canonicalRoot(repo.root) == repositoryID.root
    else {
      return []
    }

    let index = GitBranchPolicyIndex(branches: branches, checkCancellation: {})
    return branches.map { branch in
      let policy = GitBranchRowPolicy.policy(
        for: branch,
        index: index,
        status: status,
        repositoryID: repositoryID
      )
      return row(for: branch, policy: policy, context: context.capturedActionContext)
    }
  }

  func row(
    for branch: GitBranchEntry,
    policy: GitBranchRowPolicy?,
    context: ActionContextSnapshot
  ) -> RootSearchRow {
    RootSearchRow(
      id: "git-branch:\(branch.fullRefName)",
      kind: .gitBranch,
      title: branch.remoteQualifiedDisplayName,
      subtitle: subtitle(branch),
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitBranch.typeLabel,
      actionID: nil,
      context: .gitPanel,
      shortcutLabel: nil,
      primaryAction: policy.map { primaryAction($0.primary, context: context) }
        ?? unavailablePrimaryAction(),
      secondaryActions: policy.map { secondaryActions($0.secondary, context: context) } ?? [],
      searchableText: [
        branch.displayName,
        branch.remoteQualifiedDisplayName,
        branch.upstreamDisplayName,
        branch.upstreamFullRefName,
      ].compactMap { $0 }.joined(separator: " "),
      usageID: RootSearchRow.itemUsageID(
        "git-branch", RootSearchRow.usageScope(for: repositoryID.endpoint), repositoryID.root,
        branch.fullRefName)
    )
  }

  private func subtitle(_ branch: GitBranchEntry) -> String {
    switch branch.kind {
    case .local:
      branch.upstreamDisplayName ?? "Local branch"
    case .remoteTracking:
      "Remote branch"
    }
  }

  private func primaryAction(
    _ action: GitBranchPrimaryAction,
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    switch action {
    case .unavailable:
      unavailablePrimaryAction()
    case .switchLocal(let target):
      availablePrimaryAction(
        title: "Switch Branch",
        actionID: .switchBranch,
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "full_ref_name": .string(target.fullRefName),
        ],
        context: context
      )
    case .checkoutRemote(let target):
      availablePrimaryAction(
        title: "Checkout Branch",
        actionID: .checkoutRemoteBranch,
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "remote_full_ref_name": .string(target.remoteFullRefName),
          "local_name": .string(target.localName),
        ],
        context: context
      )
    }
  }

  private func availablePrimaryAction(
    title: String,
    actionID: GitBranchActionID,
    payload: [String: ActionPayload],
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    let request = ActionRequest(id: ActionID(actionID.rawValue), payload: payload)
    let enabled = availability(request, context) == .available
    return RootSearchAction(
      title: title,
      actionID: enabled ? request.id : nil,
      payload: payload,
      enabled: enabled
    )
  }

  private func unavailablePrimaryAction() -> RootSearchAction {
    RootSearchAction(
      title: "Unavailable",
      actionID: nil,
      enabled: false
    )
  }

  private func secondaryActions(
    _ action: GitBranchSecondaryAction,
    context: ActionContextSnapshot
  ) -> [RootSearchAction] {
    switch action {
    case .none:
      []
    case .openRenameCurrentBranchModal(let target):
      [
        secondaryAction(
          title: "Rename Branch",
          actionID: .openRenameCurrentBranchModal,
          payload: [
            "repository_id": .string(target.repositoryID.root),
            "current_full_ref_name": .string(target.fullRefName),
          ],
          context: context
        )
      ]
    case .openCheckoutRemoteBranchModal(let target):
      [
        secondaryAction(
          title: "Checkout Branch As",
          actionID: .openCheckoutRemoteBranchModal,
          payload: [
            "repository_id": .string(target.repositoryID.root),
            "remote_full_ref_name": .string(target.fullRefName),
            "proposed_local_name": .string(target.proposedLocalName),
          ],
          context: context
        )
      ]
    case .deleteLocal(let target):
      [
        secondaryAction(
          title: "Delete Branch",
          actionID: .deleteBranch,
          payload: [
            "repository_id": .string(target.repositoryID.root),
            "full_ref_name": .string(target.fullRefName),
            "object_id": .string(target.objectID.rawValue),
          ],
          context: context
        )
      ]
    }
  }

  private func secondaryAction(
    title: String,
    actionID: GitBranchActionID,
    payload: [String: ActionPayload],
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    let request = ActionRequest(id: ActionID(actionID.rawValue), payload: payload)
    return RootSearchAction(
      title: title,
      actionID: request.id,
      payload: payload,
      enabled: availability(request, context) == .available
    )
  }
}
