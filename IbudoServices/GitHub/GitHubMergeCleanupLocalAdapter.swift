import IbudoCore

public protocol GitHubMergeCleanupLocalAdapting: Sendable {
  func switchBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> Bool
  func deleteBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> Bool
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
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> Bool {
    let binding = GitHubMergeCleanupStepBinding.switchBranch(
      repositoryID: repositoryID, target: target)
    let result = await mutationService.switchBranch(
      repoRoot: repositoryID.root,
      target: GitLocalBranchTarget(
        repositoryID: repositoryID, fullRefName: target.fullRef),
      operationID: GitOperationID(operationID),
      authorization: { [validate] in await validate(binding) })
    return Self.succeeded(result)
  }

  public func deleteBranch(
    repositoryID: GitRepositoryID, target: GitHubLocalRefIdentity, operationID: String
  ) async -> Bool {
    let binding = GitHubMergeCleanupStepBinding.deleteLocalHead(
      repositoryID: repositoryID, head: target)
    let result = await mutationService.deleteBranch(
      repoRoot: repositoryID.root,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repositoryID, fullRefName: target.fullRef,
        objectID: target.objectID),
      operationID: GitOperationID(operationID),
      authorization: { [validate] in await validate(binding) })
    return Self.succeeded(result)
  }

  private static func succeeded(_ result: GitBranchMutationResult) -> Bool {
    guard case .commandStarted(.succeeded, _) = result else { return false }
    return true
  }
}
