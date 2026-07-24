import AppKit
import IbudoCore
import IbudoServices

@MainActor
protocol ChangesPaneSharedRefreshRuntime: AnyObject {
  func requestSharedRefresh(for paneID: PaneContentID, trigger: GitRepositoryRefreshTrigger)
  func prepareForSharedMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async
  func publishSharedRefresh(
    _ result: GitCoalescedRefreshResult,
    receipts: Set<GitRefreshConsumerReceipt>
  )
}

@MainActor
final class ChangesPaneSharedRefreshBridge {
  weak var runtime: (any ChangesPaneSharedRefreshRuntime)?

  func bind(_ runtime: any ChangesPaneSharedRefreshRuntime) {
    self.runtime = runtime
  }

  func requestRefresh(for paneID: PaneContentID, trigger: GitRepositoryRefreshTrigger) {
    runtime?.requestSharedRefresh(for: paneID, trigger: trigger)
  }

  func prepareForMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async {
    await runtime?.prepareForSharedMutation(repositoryID: repositoryID, effect: effect)
  }

  func publish(
    _ result: GitCoalescedRefreshResult,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {
    runtime?.publishSharedRefresh(result, receipts: receipts)
  }
}

struct ChangesPaneRuntimeDependencies: Sendable {
  typealias StatusRefresh =
    @Sendable (String, GitOperationID?) async throws -> GitRepositorySnapshot
  typealias DiffAcquisition =
    @Sendable (GitChangesDiffRequest) async throws -> GitChangesDiffSnapshot
  typealias FileDiffAcquisition =
    @Sendable (GitChangesDiffRequest, RepositoryRelativePath) async throws -> DiffFile
  typealias FileMutation =
    @Sendable (GitChangesFileAction, GitOperationID, GitRequestID) async throws
    -> GitOperationCompletion
  typealias ReconcileSharedDemands =
    @MainActor @Sendable (Set<GitRepositoryDemand>, Bool) async -> Void
  typealias SubmitSharedRefresh =
    @MainActor @Sendable (
      GitRepositoryID, GitRepositoryRefreshEffect
    ) async -> Void
  typealias CopyText = @Sendable (String) -> Bool
  typealias RecordFileActionFailure = @Sendable () -> Void
  typealias RecordAcquisitionFailure = @Sendable () -> Void
  typealias RecordDiagnostic = @Sendable (ChangesPaneRuntimeDiagnostic) -> Void

  let refreshStatus: StatusRefresh
  let acquireDiff: DiffAcquisition
  let acquireFileDiff: FileDiffAcquisition
  let mutateFile: FileMutation
  let sharedRefreshBridge: ChangesPaneSharedRefreshBridge?
  let reconcileSharedDemands: ReconcileSharedDemands?
  let submitSharedRefresh: SubmitSharedRefresh?
  let copyText: CopyText
  let recordFileActionFailure: RecordFileActionFailure
  let recordAcquisitionFailure: RecordAcquisitionFailure
  let recordDiagnostic: RecordDiagnostic

  init(
    refreshStatus: @escaping StatusRefresh,
    acquireDiff: @escaping DiffAcquisition,
    acquireFileDiff: @escaping FileDiffAcquisition = { _, _ in
      throw GitChangesDiffError.commandFailed
    },
    mutateFile: @escaping FileMutation,
    sharedRefreshBridge: ChangesPaneSharedRefreshBridge? = nil,
    reconcileSharedDemands: ReconcileSharedDemands? = nil,
    submitSharedRefresh: SubmitSharedRefresh? = nil,
    copyText: @escaping CopyText = { text in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(text, forType: .string)
    },
    recordFileActionFailure: @escaping RecordFileActionFailure = {},
    recordAcquisitionFailure: @escaping RecordAcquisitionFailure = {},
    recordDiagnostic: @escaping RecordDiagnostic = { _ in }
  ) {
    self.refreshStatus = refreshStatus
    self.acquireDiff = acquireDiff
    self.acquireFileDiff = acquireFileDiff
    self.mutateFile = mutateFile
    self.sharedRefreshBridge = sharedRefreshBridge
    self.reconcileSharedDemands = reconcileSharedDemands
    self.submitSharedRefresh = submitSharedRefresh
    self.copyText = copyText
    self.recordFileActionFailure = recordFileActionFailure
    self.recordAcquisitionFailure = recordAcquisitionFailure
    self.recordDiagnostic = recordDiagnostic
  }
}
