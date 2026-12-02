import AppKit
import IbudoCommands
import IbudoCore
import IbudoServices

struct CapturedChangesUserReadIntent: Sendable, Equatable {
  let actionID: ActionID
  let sourceKind: String
  let opaqueSourceFingerprint: String
  let repositoryIdentity: String
  let surfaceReceipt: String
  let contextGeneration: Int
  let workspaceID: WorkspaceID?
  let workspaceTabID: WorkspaceTabID?
  let sourcePaneContentID: PaneContentID?
  let startedAt: ContinuousClock.Instant

  init(
    actionID: ActionID,
    sourceKind: String,
    opaqueSourceFingerprint: String,
    repositoryIdentity: String,
    surfaceReceipt: String,
    contextGeneration: Int,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    sourcePaneContentID: PaneContentID? = nil,
    startedAt: ContinuousClock.Instant = .now
  ) {
    self.actionID = actionID
    self.sourceKind = sourceKind
    self.opaqueSourceFingerprint = opaqueSourceFingerprint
    self.repositoryIdentity = repositoryIdentity
    self.surfaceReceipt = surfaceReceipt
    self.contextGeneration = contextGeneration
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.startedAt = startedAt
  }
}

enum CapturedChangesUserReadResult: String, Sendable, Equatable {
  case succeeded
  case failed
  case cancelled
}

struct CapturedChangesUserReadOutcome: Sendable, Equatable {
  let intent: CapturedChangesUserReadIntent
  let requestID: GitRequestID
  let result: CapturedChangesUserReadResult
  let diagnosticCode: String?
  let durationMilliseconds: Double
}

@MainActor
protocol ChangesPaneSharedRefreshRuntime: AnyObject {
  func reconcileSharedChangesDemands()
  func requestSharedRefresh(for paneID: PaneContentID, trigger: GitRepositoryRefreshTrigger) -> Task<Void, Never>?
  func prepareForSharedMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async -> Set<GitChangesPaneRefreshReceipt>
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

  func reconcileDemands() {
    runtime?.reconcileSharedChangesDemands()
  }

  @discardableResult
  func requestRefresh(for paneID: PaneContentID, trigger: GitRepositoryRefreshTrigger) -> Task<Void, Never>? {
    runtime?.requestSharedRefresh(for: paneID, trigger: trigger)
  }

  @discardableResult
  func prepareForMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async -> Set<GitChangesPaneRefreshReceipt> {
    await runtime?.prepareForSharedMutation(repositoryID: repositoryID, effect: effect) ?? []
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
  /// HEAD's recent commits for the scope menu of a pane that takes no shared refreshes.
  typealias RecentHistoryRead =
    @Sendable (String, GitRequestID) async throws -> [GitHistoryEntry]
  /// Branches for a branch pane's ref picker, read through the pane's execution.
  typealias BranchesRead =
    @Sendable (String, GitRequestID) async throws -> [GitBranchEntry]
  typealias CapturedDiffAcquisition =
    @Sendable (GitCapturedDiffRequest) async throws -> GitCapturedDiffSnapshot
  typealias CapturedContextValidation =
    @MainActor @Sendable (ChangesPaneContext) async -> Bool
  typealias CurrentStashEntryResolution =
    @Sendable (String, GitObjectID, GitRequestID) async throws -> GitStashEntry?
  /// Every uncommitted lane of one path, staged first.
  typealias FileDiffAcquisition =
    @Sendable (GitChangesDiffRequest, RepositoryRelativePath) async throws -> [DiffFile]
  typealias FileMutation =
    @Sendable (GitChangesFileAction, GitOperationID, GitRequestID) async throws
    -> GitOperationCompletion
  typealias ReconcileSharedDemands =
    @MainActor @Sendable (Set<GitRepositoryDemand>, Bool) async -> Void
  typealias SubmitSharedRefresh =
    @MainActor @Sendable (
      GitRepositoryID, GitRepositoryRefreshEffect, Set<GitRefreshConsumerReceipt>
    ) async -> Void
  typealias CopyText = @Sendable (String) -> Bool
  typealias RecordFileActionFailure = @Sendable () -> Void
  typealias RecordAcquisitionFailure = @Sendable () -> Void
  typealias RecordCapturedUserRead = @Sendable (CapturedChangesUserReadOutcome) -> Void
  typealias RecordDiagnostic = @Sendable (ChangesPaneRuntimeDiagnostic) -> Void
  typealias RecordNativeMutationOutcome = @MainActor @Sendable (
    NativeChangesMutation, PaneContentID, GitRepositoryID, GitOperationID, GitOperationCompletion?, Error?
  ) -> Void

  let allowsViewerFiles: Bool
  let fileOperationBoundary: @MainActor @Sendable (GitOperationID, GitRepositoryServiceBundle?) -> Void
  let recordRemoteFileMutation: @Sendable (GitChangesFileAction, GitOperationID, GitOperationCompletion?, String?) -> Void
  let recordNativeMutationOutcome: RecordNativeMutationOutcome
  let commentTarget: @MainActor @Sendable () -> TerminalContextTarget?
  let commentSourceIsCurrent: @MainActor @Sendable () -> Bool
  let isExecutionStarting: @MainActor @Sendable (ChangesPaneContext) -> Bool
  let executionIsCurrent: @MainActor @Sendable (GitRepositoryServiceBundle) -> Bool
  let bindRefreshExecution: (@MainActor @Sendable (GitOperationID?, GitRemoteExecutionReceipt?) -> Self)?
  let operationExecution: (@MainActor @Sendable (GitOperationID) -> GitRepositoryServiceBundle?)?
  let resolveExecution: (@MainActor @Sendable (PaneContentID) async -> GitRepositoryServiceBundle?)?
  let bindExecution: (@MainActor @Sendable (PaneContentID, ChangesPaneContext) -> GitRepositoryServiceBundle?)?
  let resolveNativeExecution: (@MainActor @Sendable () async -> GitRepositoryServiceBundle?)?
  let refreshStatus: StatusRefresh
  let acquireDiff: DiffAcquisition
  let acquireCapturedDiff: CapturedDiffAcquisition
  let readRecentHistory: RecentHistoryRead
  let readBranches: BranchesRead
  let validateCapturedContext: CapturedContextValidation
  let resolveCurrentStashEntry: CurrentStashEntryResolution
  let acquireFileDiff: FileDiffAcquisition
  let mutateFile: FileMutation
  let sharedRefreshBridge: ChangesPaneSharedRefreshBridge?
  let reconcileSharedDemands: ReconcileSharedDemands?
  let submitSharedRefresh: SubmitSharedRefresh?
  let copyText: CopyText
  let recordFileActionFailure: RecordFileActionFailure
  let recordAcquisitionFailure: RecordAcquisitionFailure
  let recordCapturedUserRead: RecordCapturedUserRead
  let recordDiagnostic: RecordDiagnostic

  init(
    allowsViewerFiles: Bool = true,
    fileOperationBoundary: @escaping @MainActor @Sendable (GitOperationID, GitRepositoryServiceBundle?) -> Void = { _, _ in },
    recordRemoteFileMutation: @escaping @Sendable (GitChangesFileAction, GitOperationID, GitOperationCompletion?, String?) -> Void = { _, _, _, _ in },
    recordNativeMutationOutcome: @escaping RecordNativeMutationOutcome = { _, _, _, _, _, _ in },
    commentTarget: @escaping @MainActor @Sendable () -> TerminalContextTarget? = { nil },
    commentSourceIsCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
    isExecutionStarting: @escaping @MainActor @Sendable (ChangesPaneContext) -> Bool = { _ in false },
    executionIsCurrent: @escaping @MainActor @Sendable (GitRepositoryServiceBundle) -> Bool = { _ in true },
    bindRefreshExecution: (@MainActor @Sendable (GitOperationID?, GitRemoteExecutionReceipt?) -> Self)? = nil,
    operationExecution: (@MainActor @Sendable (GitOperationID) -> GitRepositoryServiceBundle?)? = nil,
    resolveExecution: (@MainActor @Sendable (PaneContentID) async -> GitRepositoryServiceBundle?)? = nil,
    bindExecution: (@MainActor @Sendable (PaneContentID, ChangesPaneContext) -> GitRepositoryServiceBundle?)? = nil,
    resolveNativeExecution: (@MainActor @Sendable () async -> GitRepositoryServiceBundle?)? = nil,
    refreshStatus: @escaping StatusRefresh,
    acquireDiff: @escaping DiffAcquisition,
    acquireCapturedDiff: @escaping CapturedDiffAcquisition = { _ in
      throw GitCapturedDiffError.objectUnavailable
    },
    readRecentHistory: @escaping RecentHistoryRead = { _, _ in throw GitChangesDiffError.commandFailed },
    readBranches: @escaping BranchesRead = { _, _ in throw GitChangesDiffError.commandFailed },
    validateCapturedContext: @escaping CapturedContextValidation = { _ in true },
    resolveCurrentStashEntry: @escaping CurrentStashEntryResolution = { _, _, _ in nil },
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
    recordCapturedUserRead: @escaping RecordCapturedUserRead = { _ in },
    recordDiagnostic: @escaping RecordDiagnostic = { _ in }
  ) {
    self.allowsViewerFiles = allowsViewerFiles
    self.fileOperationBoundary = fileOperationBoundary
    self.recordRemoteFileMutation = recordRemoteFileMutation
    self.recordNativeMutationOutcome = recordNativeMutationOutcome
    self.isExecutionStarting = isExecutionStarting
    self.executionIsCurrent = executionIsCurrent
    self.commentTarget = commentTarget
    self.commentSourceIsCurrent = commentSourceIsCurrent
    self.bindExecution = bindExecution
    self.resolveExecution = resolveExecution
    self.bindRefreshExecution = bindRefreshExecution
    self.operationExecution = operationExecution
    self.resolveNativeExecution = resolveNativeExecution
    self.refreshStatus = refreshStatus
    self.acquireDiff = acquireDiff
    self.acquireCapturedDiff = acquireCapturedDiff
    self.readRecentHistory = readRecentHistory
    self.readBranches = readBranches
    self.validateCapturedContext = validateCapturedContext
    self.resolveCurrentStashEntry = resolveCurrentStashEntry
    self.acquireFileDiff = acquireFileDiff
    self.mutateFile = mutateFile
    self.sharedRefreshBridge = sharedRefreshBridge
    self.reconcileSharedDemands = reconcileSharedDemands
    self.submitSharedRefresh = submitSharedRefresh
    self.copyText = copyText
    self.recordFileActionFailure = recordFileActionFailure
    self.recordAcquisitionFailure = recordAcquisitionFailure
    self.recordCapturedUserRead = recordCapturedUserRead
    self.recordDiagnostic = recordDiagnostic
  }
}
