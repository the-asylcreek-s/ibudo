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
      return row(
        for: branch, resolved: (policy, index), context: context.capturedActionContext)
    }
  }

  /// Why a row's primary action is unavailable.
  private enum UnavailableReason {
    case current
    case otherWorktree(path: String)
    case onCurrentBranch(name: String)
    case nameTaken
  }

  /// `resolved` is nil for search candidates; they are always materialized before display.
  func row(
    for branch: GitBranchEntry,
    resolved: (policy: GitBranchRowPolicy, index: GitBranchPolicyIndex)?,
    context: ActionContextSnapshot
  ) -> RootSearchRow {
    let policy = resolved?.policy
    let reason = resolved.flatMap { unavailableReason(for: branch, $0.policy, index: $0.index) }
    return RootSearchRow(
      id: "git-branch:\(branch.fullRefName)",
      kind: .gitBranch,
      title: branch.remoteQualifiedDisplayName,
      subtitle: reason.map { subtitle($0) } ?? subtitle(branch),
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitBranch.typeLabel,
      actionID: nil,
      context: .gitPanel,
      primaryAction: policy.map { primaryAction($0.primary, reason: reason, context: context) }
        ?? unavailablePrimaryAction(title: "Unavailable"),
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

  private func unavailableReason(
    for branch: GitBranchEntry,
    _ policy: GitBranchRowPolicy,
    index: GitBranchPolicyIndex
  ) -> UnavailableReason? {
    guard case .unavailable = policy.primary else { return nil }
    switch policy.availability {
    case .current:
      return .current
    case .checkedOutInOtherWorktree(let path):
      return .otherWorktree(path: path)
    case .available, .unavailable:
      if branch.kind == .remoteTracking,
        case .sameUpstream(let localFullRefName) = index.derivedLocalState(for: branch),
        !status.isDetached, let current = status.currentName,
        localFullRefName == "refs/heads/\(current)"
      {
        return .onCurrentBranch(name: current)
      }
      return .nameTaken
    }
  }

  private func subtitle(_ reason: UnavailableReason) -> String {
    switch reason {
    case .current:
      "Current branch"
    case .otherWorktree(let path):
      "Checked out in \(URL(fileURLWithPath: path).lastPathComponent)"
    case .onCurrentBranch:
      "Remote branch · current upstream"
    case .nameTaken:
      "Remote branch · local name taken"
    }
  }

  private func title(_ reason: UnavailableReason?) -> String {
    switch reason {
    case .current: "Current Branch"
    case .otherWorktree: "In Another Worktree"
    case .onCurrentBranch(let name): "On \(name)"
    case .nameTaken: "Name Taken: Use ⌘K"
    case nil: "Unavailable"
    }
  }

  /// Shown as feedback when the user presses Enter on the disabled primary action.
  private func explanation(_ reason: UnavailableReason?) -> String? {
    switch reason {
    case .current: "This is the current branch."
    case .otherWorktree(let path):
      "Checked out in another worktree: \(URL(fileURLWithPath: path).lastPathComponent)."
    case .onCurrentBranch(let name): "The local branch \(name) is already checked out."
    case .nameTaken:
      "A local branch with this name exists. Use ⌘K → Checkout Branch As."
    case nil: nil
    }
  }

  private func primaryAction(
    _ action: GitBranchPrimaryAction,
    reason: UnavailableReason?,
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    switch action {
    case .unavailable:
      RootSearchAction(
        title: title(reason), actionID: nil, enabled: false,
        unavailableReason: explanation(reason))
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
    return RootSearchAction(
      title: title, actionID: request.id, payload: payload,
      availability: availability(request, context))
  }

  private func unavailablePrimaryAction(title: String) -> RootSearchAction {
    RootSearchAction(
      title: title,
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
      title: title, actionID: request.id, payload: payload,
      availability: availability(request, context))
  }
}
