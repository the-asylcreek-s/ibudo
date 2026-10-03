import IbudoCore

public protocol GitHubMergeCleanupLocalAdapting: Sendable {
  func switchBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity,
    remote: GitHubMergeSwitchRemote?, operationID: String
  ) async -> GitHubMergeCleanupStepResult
  func deleteBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> GitHubMergeCleanupStepResult
}

public final class GitHubMergeCleanupLocalAdapter: GitHubMergeCleanupLocalAdapting,
  @unchecked Sendable
{
  public typealias Validate = @Sendable (GitHubMergeCleanupStepBinding) async -> Bool

  private let mutationService: GitRepositoryMutationService
  private let validate: Validate

  public init(mutationService: GitRepositoryMutationService, validate: @escaping Validate) {
    self.mutationService = mutationService
    self.validate = validate
  }

  public func switchBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity,
    remote: GitHubMergeSwitchRemote? = nil, operationID: String
  ) async -> GitHubMergeCleanupStepResult {
    let binding = GitHubMergeCleanupStepBinding.switchBranch(
      repositoryID: repositoryID, target: target, remote: remote)
    let result = await mutationService.switchAndFastForwardBranch(
      repoRoot: repositoryID.root,
      target: GitLocalBranchFastForwardTarget(
        repositoryID: repositoryID, fullRefName: target.fullRef,
        objectID: target.objectID, remoteName: remote?.remoteName,
        remoteFullRefName: remote?.fullRef),
      operationID: GitOperationID(operationID),
      authorization: { [validate] in await validate(binding) })
    return Self.result(for: .switchBranch, from: result)
  }

  public func deleteBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> GitHubMergeCleanupStepResult {
    let binding = GitHubMergeCleanupStepBinding.deleteLocalHead(
      repositoryID: repositoryID, head: target)
    let result = await mutationService.deleteExactBranch(
      repoRoot: repositoryID.root,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repositoryID, fullRefName: target.fullRef,
        objectID: target.objectID),
      operationID: GitOperationID(operationID),
      authorization: { [validate] in await validate(binding) })
    return Self.result(for: .deleteLocalHead, from: result)
  }

  private static func result(
    for step: GitHubCleanupStep,
    from result: GitBranchMutationResult
  ) -> GitHubMergeCleanupStepResult {
    switch result {
    case .commandStarted(.succeeded, _), .possiblyDispatched(.succeeded, _):
      GitHubMergeCleanupStepResult(step: step, status: .completed)
    case .commandStarted(.failed(let error), _), .possiblyDispatched(.failed(let error), _), .refused(let error):
      GitHubMergeCleanupStepResult(
        step: step, status: .failed, message: error.message,
        diagnosticCode: error.diagnosticCode)
    }
  }
}
