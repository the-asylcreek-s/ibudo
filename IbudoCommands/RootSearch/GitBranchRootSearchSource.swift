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
    self.repositoryID = GitRepositoryID(root: repositoryID.root)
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

    return branches.map { branch in
      let policy = GitBranchRowPolicy.policy(
        for: branch,
        branches: branches,
        status: status,
        repositoryID: repositoryID
      )
      return RootSearchRow(
        id: "git-branch:\(branch.fullRefName)",
        kind: .gitBranch,
        title: branch.remoteQualifiedDisplayName,
        subtitle: subtitle(branch),
        category: ActionCategory.git.rawValue,
        typeLabel: RootSearchResultKind.gitBranch.typeLabel,
        actionID: nil,
        context: .gitPanel,
        shortcutLabel: nil,
        primaryAction: primaryAction(
          policy.primary,
          context: context.capturedActionContext
        ),
        secondaryActions: secondaryActions(
          policy.secondary,
          context: context.capturedActionContext
        ),
        searchableText: [
          branch.displayName,
          branch.remoteQualifiedDisplayName,
          branch.upstreamDisplayName,
          branch.upstreamFullRefName,
        ].compactMap { $0 }.joined(separator: " ")
      )
    }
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
          title: "Open Rename Current Branch Modal",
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
          title: "Open Checkout Remote Branch Modal",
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
