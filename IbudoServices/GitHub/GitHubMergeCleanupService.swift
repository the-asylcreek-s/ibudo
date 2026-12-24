import Foundation
import IbudoCore

public actor GitHubMergeCleanupService {
  public typealias LiveRemoteHead =
    @Sendable (GitHubHeadRefIdentity) async throws -> GitHubHeadRefIdentity?
  public typealias PersistProgress =
    @Sendable (
      GitHubDurableUnresolvedMutation, GitHubDurableUnresolvedMutation
    ) async -> Bool

  private let githubService: GitHubService
  private let localAdapter: GitHubMergeCleanupLocalAdapting
  private let liveRemoteHead: LiveRemoteHead
  private let persistProgress: PersistProgress

  public init(
    executor: any GitHubHTTPExecuting, localAdapter: GitHubMergeCleanupLocalAdapting,
    liveRemoteHead: @escaping LiveRemoteHead,
    persistProgress: @escaping PersistProgress = { _, _ in true },
    timeout: TimeInterval = 30
  ) {
    self.githubService = GitHubService(executor: executor, timeout: timeout)
    self.localAdapter = localAdapter
    self.liveRemoteHead = liveRemoteHead
    self.persistProgress = persistProgress
  }

  public func run(_ record: GitHubDurableUnresolvedMutation) async
    -> GitHubMergeCleanupReport
  {
    guard case .merge(.immediate) = record.intendedConsequence,
      var progress = record.cleanup, let bindings = record.cleanupBindings
    else {
      let empty = (try? GitHubMergeCleanupProgress(requested: [], completed: []))!
      return GitHubMergeCleanupReport(progress: empty, steps: [])
    }
    let repositoryID = record.workingRepositoryID ?? bindings.localRepositoryID
    if !GitHubEnvironmentScope.contains(repositoryID) {
      return await GitHubEnvironmentScope.withRepository(repositoryID) {
        await self.run(record)
      }
    }
    var currentRecord = record
    var results = progress.completed.map {
      GitHubMergeCleanupStepResult(step: $0, status: .completed)
    }
    for step in progress.remaining {
      let result: GitHubMergeCleanupStepResult
      switch step {
      case .switchBranch:
        if let target = bindings.switchTarget {
          let fetchRepository = bindings.switchRemote?.repositoryID ?? record.repositoryID
          result = await GitHubEnvironmentScope.$allowedFetchRepositories.withValue([fetchRepository]) {
            await localAdapter.switchBranch(
              repositoryID: bindings.localRepositoryID, target: target,
              remote: bindings.switchRemote,
              operationID: "\(record.operationID)-cleanup-switch")
          }
        } else {
          result = Self.failed(
            step, code: "github_cleanup_switch_target_missing",
            message: "The selected switch target is no longer available.")
        }
      case .deleteLocalHead:
        if !progress.requested.contains(.switchBranch)
          || progress.completed.contains(.switchBranch),
          let localHead = bindings.localHead
        {
          result = await localAdapter.deleteBranch(
            repositoryID: bindings.localRepositoryID, target: localHead,
            operationID: "\(record.operationID)-cleanup-delete-local")
        } else if progress.requested.contains(.switchBranch)
          && !progress.completed.contains(.switchBranch)
        {
          result = GitHubMergeCleanupStepResult(
            step: step, status: .skipped,
            message: "Local deletion was skipped because the branch was not switched and updated.",
            diagnosticCode: "github_cleanup_local_delete_skipped")
        } else {
          result = Self.failed(
            step, code: "github_cleanup_local_head_missing",
            message: "The local branch is no longer available.")
        }
      case .deleteRemoteHead:
        guard let head = bindings.remoteHead else {
          result = Self.failed(
            step, code: "github_cleanup_remote_head_missing",
            message: "The remote branch is no longer available.")
          results.append(result)
          continue
        }
        let live: GitHubHeadRefIdentity?
        do { live = try await liveRemoteHead(head) } catch {
          result = Self.failed(
            step, code: "github_cleanup_remote_head_unreadable",
            message: "The remote branch was not deleted because GitHub could not be read.")
          results.append(result)
          continue
        }
        guard let live else {
          // GitHub can delete a merged branch by itself.
          result = GitHubMergeCleanupStepResult(step: step, status: .completed)
          break
        }
        guard live == head else {
          result = Self.failed(
            step, code: "github_cleanup_remote_head_changed",
            message: "The remote branch changed before deletion.")
          results.append(result)
          continue
        }
        let response = await githubService.deleteRemoteHead(
          repository: head.repositoryID, fullRef: head.fullRef)
        if response.succeeded {
          result = GitHubMergeCleanupStepResult(step: step, status: .completed)
        } else {
          result = Self.failed(
            step, code: "github_cleanup_remote_delete_failed",
            message: "Remote branch deletion was not confirmed. Refresh before retrying.")
        }
      }
      results.append(result)
      guard result.status == .completed else { continue }
      guard
        let advanced = try? GitHubMergeCleanupProgress(
          requested: progress.requested, completed: progress.completed + [step]),
        let updatedRecord = try? currentRecord.updatingCleanup(advanced)
      else { return GitHubMergeCleanupReport(progress: progress, steps: results) }
      let priorRecord = currentRecord
      progress = advanced
      currentRecord = updatedRecord
      guard await persistProgress(priorRecord, updatedRecord) else {
        return GitHubMergeCleanupReport(progress: progress, steps: results)
      }
    }
    return GitHubMergeCleanupReport(progress: progress, steps: results)
  }

  private static func failed(
    _ step: GitHubCleanupStep, code: String, message: String
  ) -> GitHubMergeCleanupStepResult {
    GitHubMergeCleanupStepResult(
      step: step, status: .failed, message: message, diagnosticCode: code)
  }

}
