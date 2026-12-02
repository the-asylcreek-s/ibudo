import Foundation
import IbudoCore
import IbudoServices

extension ChangesPaneRuntimeDependencies {
  @MainActor
  func bindingExecution(for paneID: PaneContentID, context: ChangesPaneContext) -> Self {
    guard let bindExecution else { return self }
    let initialBundle = bindExecution(paneID, context)
    let resolve: @MainActor @Sendable () async -> GitRepositoryServiceBundle? = {
      if let resolveExecution { return await resolveExecution(paneID) }
      return bindExecution(paneID, context)
    }
    guard initialBundle != nil || context.repositoryID.endpoint != .local else { return self }
    return usingExecution(for: paneID, context: context, commentBundle: initialBundle, resolve: resolve, bindRefresh: { operationID, receipt in
      let captured = if let operationID { operationExecution?(operationID) }
        else { bindExecution(paneID, context) }
      let binding = ChangesPaneRefreshExecution {
        if operationID != nil {
          return receipt == nil || captured?.receipt == receipt ? captured : nil
        }
        if let receipt {
          guard receipt.endpoint == context.repositoryID.endpoint,
            receipt.repositoryRoot == context.repositoryID.root else { return nil }
        }
        // Shared status can arrive through another connection to the same repository.
        return await resolve()
      }
      return usingExecution(for: paneID, context: context, commentBundle: captured, resolve: { await binding.resolve() })
    })
  }

  @MainActor
  private func usingExecution(
    for paneID: PaneContentID, context: ChangesPaneContext,
    commentBundle: GitRepositoryServiceBundle?,
    resolve: @escaping @MainActor @Sendable () async -> GitRepositoryServiceBundle?,
    bindRefresh: (@MainActor @Sendable (GitOperationID?, GitRemoteExecutionReceipt?) -> Self)? = nil
  ) -> Self {
    let commentSource = ChangesPaneCommentExecution(bundle: commentBundle)
    let failureRecorder: RecordFileActionFailure
    if context.repositoryID.endpoint == .local { failureRecorder = recordFileActionFailure }
    else { failureRecorder = {} }
    return Self(
      allowsViewerFiles: allowsViewerFiles,
      fileOperationBoundary: fileOperationBoundary, recordRemoteFileMutation: recordRemoteFileMutation,
      recordNativeMutationOutcome: recordNativeMutationOutcome,
      commentTarget: { commentSource.bundle?.receipt?.terminalTarget },
      commentSourceIsCurrent: {
        guard context.repositoryID.endpoint != .local else { return true }
        guard let bundle = commentSource.bundle else { return false }
        return executionIsCurrent(bundle)
      },
      isExecutionStarting: isExecutionStarting,
      executionIsCurrent: executionIsCurrent,
      bindRefreshExecution: bindRefresh,
      resolveNativeExecution: {
        guard let bundle = await resolve(), executionIsCurrent(bundle),
          bundle.repositoryID == context.repositoryID else { return nil }
        return bundle
      },
      refreshStatus: { root, operationID in
        guard let bundle = await resolve(), await executionIsCurrent(bundle), bundle.repositoryID == context.repositoryID else { throw GitRemoteTransportError.staleContext }
        let outcome = await bundle.refresh.refresh(repoRoot: root, slices: [.workingTree], operationID: operationID)
        if let error = outcome.error { throw error }
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        guard let snapshot = outcome.snapshot else { throw GitChangesDiffError.commandFailed }
        return snapshot
      },
      acquireDiff: { request in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let result = try await bundle.changesDiff.acquireMetadata(request)
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        await commentSource.capture(bundle)
        return result
      },
      acquireCapturedDiff: { request in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let result = try await bundle.capturedDiff.acquire(request)
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        await commentSource.capture(bundle)
        return result
      },
      readRecentHistory: { root, requestID in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let entries = try await bundle.refresh.recentHistory(repoRoot: root, requestID: requestID).get()
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        return entries
      },
      readBranches: { root, requestID in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let entries = try await bundle.refresh.branches(repoRoot: root, requestID: requestID).get()
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        return entries
      },
      validateCapturedContext: { request in
        guard let bundle = await resolve(), executionIsCurrent(bundle), request.repositoryID == bundle.repositoryID else { return false }
        do { _ = try await bundle.files.markerExists(repositoryID: bundle.repositoryID, marker: .mergeHead, requestID: GitRequestID(UUID().uuidString)); return executionIsCurrent(bundle) }
        catch { return false }
      },
      resolveCurrentStashEntry: { root, objectID, requestID in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let entry = try await bundle.capturedDiff.currentStashEntry(repoRoot: root, objectID: objectID, requestID: requestID)
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        return entry
      },
      acquireFileDiff: { request, path in
        guard let bundle = await resolve(), await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        let result = try await bundle.changesDiff.acquireFiles(request, path: path)
        guard await executionIsCurrent(bundle) else { throw GitRemoteTransportError.staleContext }
        return result
      },
      mutateFile: { action, operationID, requestID in
        guard let bundle = await resolve(), await executionIsCurrent(bundle), action.repositoryID == bundle.repositoryID else { throw GitRemoteTransportError.staleContext }
        await fileOperationBoundary(operationID, bundle)
        switch action.operation {
        case .stage:
          return try await bundle.mutation.stageFile(repoRoot: action.repoRoot, file: action.status,
            operationID: operationID, requestID: requestID)
        case .unstage:
          return try await bundle.mutation.unstageFile(repoRoot: action.repoRoot, file: action.status,
            operationID: operationID, requestID: requestID)
        }
      },
      sharedRefreshBridge: sharedRefreshBridge, reconcileSharedDemands: reconcileSharedDemands,
      submitSharedRefresh: submitSharedRefresh, copyText: copyText,
      recordFileActionFailure: failureRecorder, recordAcquisitionFailure: recordAcquisitionFailure,
      recordCapturedUserRead: recordCapturedUserRead, recordDiagnostic: recordDiagnostic)
  }
}

@MainActor
private final class ChangesPaneRefreshExecution {
  private let acquire: @MainActor @Sendable () async -> GitRepositoryServiceBundle?
  private var task: Task<GitRepositoryServiceBundle?, Never>?

  init(acquire: @escaping @MainActor @Sendable () async -> GitRepositoryServiceBundle?) {
    self.acquire = acquire
  }

  func resolve() async -> GitRepositoryServiceBundle? {
    if let task { return await task.value }
    let task = Task { await acquire() }
    self.task = task
    return await task.value
  }
}

@MainActor
private final class ChangesPaneCommentExecution {
  var bundle: GitRepositoryServiceBundle?
  init(bundle: GitRepositoryServiceBundle?) { self.bundle = bundle }
  func capture(_ bundle: GitRepositoryServiceBundle) { self.bundle = bundle }
}
