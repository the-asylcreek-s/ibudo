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
      subtitle: reason.map { subtitle($0, for: branch) }
        ?? resolved.flatMap { worktreeSubtitle($0.policy, index: $0.index) } ?? subtitle(branch),
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitBranch.typeLabel,
      actionID: nil,
      context: .gitPanel,
      primaryAction: policy.map { primaryAction($0.primary, reason: reason, context: context) }
        ?? unavailablePrimaryAction(title: "Unavailable"),
      secondaryActions: resolved.map {
        allSecondaryActions(for: branch, policy: $0.policy, index: $0.index, context: context)
      } ?? [],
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

  private func worktreeSubtitle(
    _ policy: GitBranchRowPolicy, index: GitBranchPolicyIndex
  ) -> String? {
    guard case .openWorktree(let target) = policy.primary else { return nil }
    let name = GitRepositoryPath.distinctName(
      target.path, among: index.worktreePaths + [repositoryID.root])
    return "Checked out in \(name)"
  }

  private func subtitle(_ branch: GitBranchEntry) -> String {
    switch branch.kind {
    case .local:
      relation(branch) ?? "Local branch"
    case .remoteTracking:
      "Remote branch"
    }
  }

  /// The upstream and how far the branch is from it, as of the last fetch. Nil without an upstream.
  private func relation(_ branch: GitBranchEntry) -> String? {
    guard let upstream = branch.upstreamDisplayName else { return nil }
    switch branch.upstreamTrack {
    case .gone: return "upstream gone"
    case .upToDate: return "\(upstream) · up to date"
    case .ahead(let count): return "\(upstream) · \(count) ahead"
    case .behind(let count): return "\(upstream) · \(count) behind"
    case .diverged(let ahead, let behind): return "\(upstream) · \(ahead) ahead, \(behind) behind"
    case nil: return upstream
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
    case .checkedOutInOtherWorktree, .available, .unavailable:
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

  private func subtitle(_ reason: UnavailableReason, for branch: GitBranchEntry) -> String {
    switch reason {
    case .current:
      relation(branch).map { "Current branch · \($0)" } ?? "Current branch"
    case .onCurrentBranch:
      "Remote branch · current upstream"
    case .nameTaken:
      "Remote branch · local name taken"
    }
  }

  private func title(_ reason: UnavailableReason?) -> String {
    switch reason {
    case .current: "Current Branch"
    case .onCurrentBranch(let name): "On \(name)"
    case .nameTaken: "Name Taken: Use ⌘K"
    case nil: "Unavailable"
    }
  }

  /// Shown as feedback when the user presses Enter on the disabled primary action.
  private func explanation(_ reason: UnavailableReason?) -> String? {
    switch reason {
    case .current: "This is the current branch."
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
    case .openWorktree(let target):
      availablePrimaryAction(
        title: "Open Terminal", request: target.openTerminalRequest, context: context)
    }
  }

  private func availablePrimaryAction(
    title: String,
    actionID: GitBranchActionID,
    payload: [String: ActionPayload],
    context: ActionContextSnapshot
  ) -> RootSearchAction {
    availablePrimaryAction(
      title: title, request: ActionRequest(id: ActionID(actionID.rawValue), payload: payload),
      context: context)
  }

  private func availablePrimaryAction(
    title: String, request: ActionRequest, context: ActionContextSnapshot
  ) -> RootSearchAction {
    RootSearchAction(
      title: title, actionID: request.id, payload: request.payload,
      availability: availability(request, context))
  }

  private func unavailablePrimaryAction(title: String) -> RootSearchAction {
    RootSearchAction(
      title: title,
      actionID: nil,
      enabled: false
    )
  }

  /// Branch-specific ⌘K entries lead on local rows; on remote rows they follow Checkout As.
  private func allSecondaryActions(
    for branch: GitBranchEntry,
    policy: GitBranchRowPolicy,
    index: GitBranchPolicyIndex,
    context: ActionContextSnapshot
  ) -> [RootSearchAction] {
    let existing = policy.secondaries.flatMap { secondaryActions($0, context: context) }
    let extras = GitBranchPaletteOption.options(
      for: branch, index: index, status: status, repositoryID: repositoryID
    ).compactMap { paletteOption($0, context: context) }
    return branch.kind == .local ? extras + existing : existing + extras
  }

  private func paletteOption(
    _ option: GitBranchPaletteOption, context: ActionContextSnapshot
  ) -> RootSearchAction? {
    func payload(_ ref: String, _ extra: [String: ActionPayload] = [:]) -> [String: ActionPayload] {
      ["repository_id": .string(repositoryID.root), "full_ref_name": .string(ref)].merging(extra) {
        $1
      }
    }
    switch option {
    case .fastForward(let target, let upstream):
      // Shown only while it can run: the live check also covers the worktree and the snapshot.
      let action = secondaryAction(
        title: "Fast-forward to \(upstream)", actionID: .fastForwardBranch,
        payload: payload(target.fullRefName), context: context)
      return action.enabled ? action : nil
    case .pullCurrent:
      return runnableAction(title: "Pull", id: "git.pull", payload: [:], context: context)
    case .pushCurrent:
      return runnableAction(title: "Push", id: "git.push", payload: [:], context: context)
    case .setUpstream(let target, let upstream):
      return secondaryAction(
        title: "Set Upstream to \(upstream)", actionID: .setUpstream,
        payload: payload(
          target.fullRefName, ["upstream_full_ref_name": .string(target.upstreamFullRefName)]),
        context: context)
    case .unsetUpstream(let target):
      return secondaryAction(
        title: "Unset Upstream", actionID: .unsetUpstream, payload: payload(target.fullRefName),
        context: context)
    case .setAsUpstreamOfCurrent(let target, let branchName):
      return secondaryAction(
        title: "Set as Upstream of \(branchName)", actionID: .setUpstream,
        payload: payload(
          target.fullRefName, ["upstream_full_ref_name": .string(target.upstreamFullRefName)]),
        context: context)
    case .deleteOnRemote(let target):
      return secondaryAction(
        title: "Delete on Remote", actionID: .deleteRemoteBranch,
        payload: payload(
          target.fullRefName, ["object_id": .string(target.objectID.rawValue)]),
        context: context)
    }
  }

  /// Pull and Push of the current branch; shown only while they can run.
  private func runnableAction(
    title: String, id: ActionID, payload: [String: ActionPayload], context: ActionContextSnapshot
  ) -> RootSearchAction? {
    let request = ActionRequest(id: id, payload: payload)
    let current = availability(request, context)
    guard current == .available else { return nil }
    return RootSearchAction(title: title, actionID: id, payload: payload, availability: current)
  }

  private func secondaryActions(
    _ action: GitBranchSecondaryAction,
    context: ActionContextSnapshot
  ) -> [RootSearchAction] {
    switch action {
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

extension GitWorktreeTarget {
  /// Opens a terminal pane in the folder, on the host the repository is on.
  public var openTerminalRequest: ActionRequest {
    switch repositoryID.endpoint {
    case .local:
      return ActionRequest(id: "terminal.new_pane", payload: ["cwd": .string(path)])
    case .ssh(.profile(let profileID, _, _)):
      return ActionRequest(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string(profileID.uuidString), "cwd": .string(path)])
    }
  }
}
