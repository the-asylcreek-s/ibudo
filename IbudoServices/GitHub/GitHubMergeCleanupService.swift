import Foundation
import IbudoCore

public actor GitHubMergeCleanupService {
  public typealias LiveRemoteHead =
    @Sendable (GitHubHeadRefIdentity) async throws -> GitHubHeadRefIdentity?
  public typealias PersistProgress =
    @Sendable (
      GitHubDurableUnresolvedMutation, GitHubDurableUnresolvedMutation
    ) async -> Bool

  private let runner: GitHubCommandRunning
  private let githubService: GitHubService
  private let localAdapter: GitHubMergeCleanupLocalAdapting
  private let liveRemoteHead: LiveRemoteHead
  private let persistProgress: PersistProgress

  public init(
    runner: GitHubCommandRunning, localAdapter: GitHubMergeCleanupLocalAdapting,
    liveRemoteHead: @escaping LiveRemoteHead,
    persistProgress: @escaping PersistProgress = { _, _ in true },
    timeout: TimeInterval = 30
  ) {
    self.runner = runner
    self.githubService = GitHubService(commandRunner: runner, timeout: timeout)
    self.localAdapter = localAdapter
    self.liveRemoteHead = liveRemoteHead
    self.persistProgress = persistProgress
  }

  public func run(_ record: GitHubDurableUnresolvedMutation) async
    -> GitHubMergeCleanupProgress
  {
    guard case .merge(.immediate) = record.intendedConsequence,
      var progress = record.cleanup, let bindings = record.cleanupBindings
    else { return (try? GitHubMergeCleanupProgress(requested: [], completed: []))! }
    var currentRecord = record
    for step in progress.remaining {
      let succeeded: Bool
      switch step {
      case .switchBranch:
        guard let target = bindings.switchTarget else { return progress }
        succeeded = await localAdapter.switchBranch(
          repositoryID: bindings.localRepositoryID, target: target,
          operationID: "\(record.operationID)-cleanup-switch")
      case .deleteLocalHead:
        guard let localHead = bindings.localHead else { return progress }
        succeeded = await localAdapter.deleteBranch(
          repositoryID: bindings.localRepositoryID, target: localHead,
          operationID: "\(record.operationID)-cleanup-delete-local")
      case .deleteRemoteHead:
        guard let head = bindings.remoteHead,
          (try? await liveRemoteHead(head)) == head,
          let request = try? githubService.deleteRemoteHeadRequest(
            repository: head.repositoryID, fullRef: head.fullRef,
            currentDirectory: bindings.localRepositoryID.root)
        else { return progress }
        let result = await runner.run(request)
        succeeded = result.didStart && result.succeeded
      }
      guard succeeded,
        let advanced = try? GitHubMergeCleanupProgress(
          requested: progress.requested, completed: progress.completed + [step]),
        let updatedRecord = try? currentRecord.updatingCleanup(advanced)
      else { return progress }
      let priorRecord = currentRecord
      progress = advanced
      currentRecord = updatedRecord
      guard await persistProgress(priorRecord, updatedRecord) else { return progress }
    }
    return progress
  }

}
