import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

enum GitBranchWorkflowTarget: Sendable, Equatable {
  case create(GitCreateBranchTarget)
  case rename(GitRenameCurrentBranchTarget)
  case checkoutRemote(GitRemoteBranchCheckoutTarget)
  case switchLocal(GitLocalBranchTarget)
  case delete(GitLocalBranchDeleteTarget)
  case fastForward(GitLocalBranchTarget)
  case setUpstream(GitSetBranchUpstreamTarget)
  case unsetUpstream(GitLocalBranchTarget)

  var activityDisplayName: String {
    switch self {
    case .create(let target): target.name
    case .rename(let target): "\(target.currentFullRefName) → \(target.newName)"
    case .checkoutRemote(let target): "\(target.remoteFullRefName) → \(target.localName)"
    case .switchLocal(let target): target.fullRefName
    case .delete(let target): target.fullRefName
    case .fastForward(let target): target.fullRefName
    case .setUpstream(let target): "\(target.fullRefName) → \(target.upstreamFullRefName)"
    case .unsetUpstream(let target): target.fullRefName
    }
  }

  var repositoryID: GitRepositoryID {
    switch self {
    case .create(let target): target.repositoryID
    case .rename(let target): target.repositoryID
    case .checkoutRemote(let target): target.repositoryID
    case .switchLocal(let target): target.repositoryID
    case .delete(let target): target.repositoryID
    case .fastForward(let target): target.repositoryID
    case .setUpstream(let target): target.repositoryID
    case .unsetUpstream(let target): target.repositoryID
    }
  }
}

struct GitBranchDeleteConfirmationBinding: Sendable, Equatable {
  let id: ActionConfirmationID
  let repositoryID: GitRepositoryID
  let fullRefName: String
  let objectID: GitObjectID
  let actionID: ActionID
  let workspaceTabID: WorkspaceTabID
  let contextGeneration: Int
}

@MainActor
final class GitBranchWorkflowCoordinator {
  private let mutationService: GitRepositoryMutationService
  private var operations: [GitRepositoryID: GitOperationID] = [:]
  private var confirmations: [ActionConfirmationID: GitBranchDeleteConfirmationBinding] = [:]

  init(mutationService: GitRepositoryMutationService) {
    self.mutationService = mutationService
  }

  func isPending(_ repositoryID: GitRepositoryID) -> Bool {
    operations[repositoryID] != nil
  }

  func operationID(for repositoryID: GitRepositoryID) -> GitOperationID? {
    operations[repositoryID]
  }

  func claim(_ repositoryID: GitRepositoryID, operationID: GitOperationID) -> Bool {
    guard operations[repositoryID] == nil else { return false }
    operations[repositoryID] = operationID
    return true
  }

  func release(_ repositoryID: GitRepositoryID, operationID: GitOperationID) {
    guard operations[repositoryID] == operationID else { return }
    operations[repositoryID] = nil
  }

  func issueDeleteConfirmation(
    target: GitLocalBranchDeleteTarget,
    actionID: ActionID,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) -> GitBranchDeleteConfirmationBinding {
    let id = UUID().uuidString
    let binding = GitBranchDeleteConfirmationBinding(
      id: id,
      repositoryID: target.repositoryID,
      fullRefName: target.fullRefName,
      objectID: target.objectID,
      actionID: actionID,
      workspaceTabID: workspaceTabID,
      contextGeneration: contextGeneration
    )
    confirmations[id] = binding
    return binding
  }

  func consumeDeleteConfirmation(
    _ id: ActionConfirmationID,
    target: GitLocalBranchDeleteTarget,
    actionID: ActionID,
    workspaceTabID: WorkspaceTabID,
    contextGeneration: Int
  ) -> Bool {
    guard let binding = confirmations.removeValue(forKey: id) else { return false }
    return binding.repositoryID == target.repositoryID
      && binding.fullRefName == target.fullRefName
      && binding.objectID == target.objectID
      && binding.actionID == actionID
      && binding.workspaceTabID == workspaceTabID
      && binding.contextGeneration == contextGeneration
  }

  func cancelDeleteConfirmation(_ id: ActionConfirmationID) {
    confirmations[id] = nil
  }

  func cancelDeleteConfirmations() {
    confirmations.removeAll()
  }

  func perform(
    _ target: GitBranchWorkflowTarget,
    repoRoot: String,
    operationID: GitOperationID,
    boundService: GitRepositoryMutationService? = nil,
    authorization: @escaping @Sendable () async -> Bool
  ) async -> GitBranchMutationResult {
    let mutationService = boundService ?? mutationService
    let requestID = GitRequestID(UUID().uuidString)
    switch target {
    case .create(let target):
      return await mutationService.createBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .rename(let target):
      return await mutationService.renameCurrentBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .checkoutRemote(let target):
      return await mutationService.checkoutRemoteBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .switchLocal(let target):
      return await mutationService.switchBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .delete(let target):
      return await mutationService.deleteBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .fastForward(let target):
      return await mutationService.fastForwardBranch(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .setUpstream(let target):
      return await mutationService.setBranchUpstream(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    case .unsetUpstream(let target):
      return await mutationService.unsetBranchUpstream(
        repoRoot: repoRoot,
        target: target,
        operationID: operationID,
        requestID: requestID,
        authorization: authorization
      )
    }
  }

}
