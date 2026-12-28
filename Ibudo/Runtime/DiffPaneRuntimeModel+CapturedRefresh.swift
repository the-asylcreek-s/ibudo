import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension DiffPaneRuntimeModel {
  func manualCapturedUserReadIntent() -> CapturedDiffUserReadIntent? {
    let actionID: ActionID
    let sourceKind: String
    let sourceIdentity: String
    switch context.capturedSource {
    case .uncommitted, .branch:
      return nil
    case .commit(let objectID):
      actionID = "git.open_commit_diff"
      sourceKind = "commit"
      sourceIdentity = "commit:\(objectID.rawValue)"
    case .stash(_, let objectID):
      actionID = "git.open_stash_diff"
      sourceKind = "stash"
      sourceIdentity = "stash:\(objectID.rawValue)"
    }
    return CapturedDiffUserReadIntent(
      actionID: actionID,
      sourceKind: sourceKind,
      opaqueSourceFingerprint: DiffPaneRuntimeDiagnostic.repositoryIdentity(
        for: "\(capturedRepoRoot):\(sourceIdentity)"
      ),
      repositoryIdentity: opaqueRepositoryID,
      surfaceReceipt:
        "\(context.sourceWorkspaceTabID.rawValue):\(context.sourcePaneContentID.rawValue)",
      contextGeneration: canRevalidateCapturedPresentation ? generation : generation + 1,
      workspaceID: context.sourceWorkspaceID,
      workspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID
    )
  }

  func contextWithUpdatedCapturedDescriptor(
    from updated: DiffPaneContext
  ) -> DiffPaneContext {
    guard updated.capturedSource != context.capturedSource else { return context }
    return DiffPaneContext(
      repoRoot: context.repoRoot,
      repositoryID: context.repositoryID,
      sourceWorkspaceID: context.sourceWorkspaceID,
      sourceWorkspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      openedFromPanelMode: context.openedFromPanelMode,
      selectedFile: context.selectedFile,
      displayMode: context.displayMode,
      fileRailState: context.fileRailState,
      rendererRestoreState: context.rendererRestoreState,
      capturedSource: updated.capturedSource
    )
  }

  func acceptCapturedRepositoryRefresh(
    _ snapshot: GitRepositorySnapshot,
    slices: Set<GitRepositoryRefreshSlice>
  ) {
    guard !isClosed,
      snapshot.repositoryID == capturedRepositoryID,
      slices.contains(.stash),
      snapshot.availability.state == .available,
      case .stash(_, let objectID) = context.capturedSource
    else { return }
    if let current = snapshot.stashes.first(where: { $0.objectID == objectID }) {
      let updated = contextWithUpdatedCapturedDescriptor(
        from: context.replacingCapturedSource(.stash(ref: current.ref, objectID: objectID))
      )
      guard updated != context else { return }
      updateContext(updated)
      publishProjection()
      return
    }
    cancelCapturedRefreshWork()
    invalidateCapturedProjectionOwnership()
    generation += 1
    inlineFailure = DiffPaneInlineFailure(
      message: "The captured source is unavailable.",
      diagnosticCode: "git_captured_source_unavailable"
    )
    presentationState = .unavailable
    publishProjection()
  }

  private var canRevalidateCapturedPresentation: Bool {
    lastSafeDocument != nil && (presentationState == .ready || presentationState == .clean)
      && context.capturedSource.acquisitionIdentity == presentedCapturedSourceIdentity
  }

  func startCapturedRefresh(trigger: DiffPaneRefreshTrigger) {
    guard !isClosed, let source = capturedDiffSource else { return }
    var userReadIntent = pendingCapturedUserReadIntent
    pendingCapturedUserReadIntent = nil
    let isUserRead = userReadIntent != nil
    let effectiveTrigger: DiffPaneRefreshTrigger = isUserRead ? .userAction : trigger
    let retainsAcceptedPresentation = canRevalidateCapturedPresentation
    cancelCapturedRefreshWork()
    let refreshGeneration = retainsAcceptedPresentation ? generation : generation + 1
    let refreshRequestID = GitRequestID(UUID().uuidString)
    capturedRefreshRequestID = refreshRequestID
    if !retainsAcceptedPresentation {
      invalidateCapturedProjectionOwnership()
      generation = refreshGeneration
      requestID = refreshRequestID
      presentationState = lastSafeDocument == nil ? .loading : .refreshing
      inlineFailure = nil
      publishProjection(includeFileRail: true)
    }

    let request = GitCapturedDiffRequest(
      repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
      requestID: refreshRequestID,
      documentID: "diff-document:\(paneContentID.rawValue)",
      generation: refreshGeneration,
      source: source
    )
    let dependencies = dependencies.bindRefreshExecution?(nil, nil) ?? dependencies
    refreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        missedCapturedSource = true
        guard try await dependencies.validateCapturedContext(context) else {
          throw GitCapturedDiffError.objectUnavailable
        }
        try Task.checkCancellation()
        guard ownsCapturedRefresh(requestID: refreshRequestID) else { return }
        missedCapturedSource = false
        if case .stash(let objectID) = source {
          guard
            let entry = try await dependencies.resolveCurrentStashEntry(
              capturedRepoRoot,
              objectID,
              refreshRequestID
            )
          else {
            throw GitCapturedDiffError.objectUnavailable
          }
          try Task.checkCancellation()
          guard ownsCapturedRefresh(requestID: refreshRequestID) else { return }
          let updated = contextWithUpdatedCapturedDescriptor(
            from: context.replacingCapturedSource(
              .stash(ref: entry.ref, objectID: objectID)
            )
          )
          if updated != context {
            updateContext(updated)
            publishProjection()
          }
        }
        let acquired = try await dependencies.acquireCapturedDiff(request)
        try Task.checkCancellation()
        guard owns(acquired, request: request) else {
          recordCapturedUserRead(
            &userReadIntent,
            requestID: refreshRequestID,
            result: .cancelled,
            diagnosticCode: "git_captured_diff_cancelled"
          )
          return
        }
        commentDocumentDependencies = dependencies
        branchResolution = acquired.branch
        recordCapturedUserRead(
          &userReadIntent,
          requestID: refreshRequestID,
          result: .succeeded,
          diagnosticCode: nil
        )
        let snapshot = capturedWorkingSnapshot(acquired)
        let oldPaths = lastSafeDocument?.fileRail?.rows.map(\.path.rawValue) ?? []
        let newPaths = snapshot.document.fileRail?.rows.map(\.path.rawValue) ?? []
        reconcileSelection(oldPaths: oldPaths, newPaths: newPaths)
        let projectedSnapshot = applyingPaneRailState(to: snapshot)
        let restoreIntent: DiffRendererRestoreIntent =
          lastSafeDocument == nil
          ? .native(restoreHints(for: projectedSnapshot.document)) : .preserveSession
        if generation != refreshGeneration { generation = refreshGeneration }
        requestID = refreshRequestID
        inlineFailure = nil
        presentationState = newPaths.isEmpty ? .clean : .ready
        let projected = projectedDocument(
          projectedSnapshot.document, requestID: refreshRequestID)
        presentedCapturedProjectionIdentity = DiffRendererIdentity(
          requestID: refreshRequestID.rawValue,
          paneID: paneContentID.rawValue,
          documentID: projected.documentID,
          generation: projected.generation
        )
        presentedCapturedSourceIdentity = context.capturedSource.acquisitionIdentity
        presentedCapturedAcquisitionGeneration = refreshGeneration
        presentedRequestID = refreshRequestID
        baseSnapshot = projectedSnapshot
        currentSnapshot = projectedSnapshot
        lastSafeDocument = projectedSnapshot.document
        try await handle.render(
          projected,
          requestID: refreshRequestID.rawValue,
          restoreIntent: restoreIntent
        )
        guard owns(acquired, request: request) else { return }
        publishProjection()
        deliverPendingFileActivation()
      } catch is CancellationError {
        recordCapturedUserRead(
          &userReadIntent,
          requestID: refreshRequestID,
          result: .cancelled,
          diagnosticCode: "git_captured_diff_cancelled"
        )
      } catch GitCapturedDiffError.cancelled {
        recordCapturedUserRead(
          &userReadIntent,
          requestID: refreshRequestID,
          result: .cancelled,
          diagnosticCode: "git_captured_diff_cancelled"
        )
      } catch {
        recordCapturedUserRead(
          &userReadIntent,
          requestID: refreshRequestID,
          result: .failed,
          diagnosticCode: capturedFailureCode(error)
        )
        guard ownsCapturedRefresh(requestID: refreshRequestID) else { return }
        // Nobody asked for this read, and the diff on screen is still the one that was opened.
        if retainsAcceptedPresentation, effectiveTrigger == .automaticRestore {
          capturedRefreshRequestID = nil
          refreshTask = nil
          return
        }
        invalidateCapturedProjectionOwnership()
        generation = refreshGeneration
        requestID = refreshRequestID
        let unavailable = error as? GitCapturedDiffError == .objectUnavailable
        inlineFailure = DiffPaneInlineFailure(
          message: unavailable
            ? "The captured source is unavailable." : "The diff could not be refreshed.",
          diagnosticCode: capturedFailureCode(error)
        )
        presentationState = unavailable ? .unavailable : .failure
        publishProjection()
        if !isUserRead, effectiveTrigger.recordsFailureActivity(for: capturedRepositoryID) {
          dependencies.recordAcquisitionFailure()
        }
      }
      if ownsCapturedRefresh(requestID: refreshRequestID) {
        capturedRefreshRequestID = nil
        refreshTask = nil
      }
    }
  }

  private func recordCapturedUserRead(
    _ intent: inout CapturedDiffUserReadIntent?,
    requestID: GitRequestID,
    result: CapturedDiffUserReadResult,
    diagnosticCode: String?
  ) {
    guard let capturedIntent = intent else { return }
    let elapsed = capturedIntent.startedAt.duration(to: .now).components
    let durationMilliseconds = max(
      Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000,
      0.001
    )
    dependencies.recordCapturedUserRead(
      CapturedDiffUserReadOutcome(
        intent: capturedIntent,
        requestID: requestID,
        result: result,
        diagnosticCode: diagnosticCode,
        durationMilliseconds: durationMilliseconds
      )
    )
    intent = nil
  }

  var capturedDiffSource: GitCapturedDiffSource? {
    switch context.capturedSource {
    case .uncommitted:
      nil
    case .commit(let objectID):
      .commit(objectID: objectID)
    case .stash(_, let objectID):
      .stash(objectID: objectID)
    case .branch(let refs):
      .branch(refs, direct: comparesBranchDirectly)
    }
  }

  private func owns(
    _ snapshot: GitCapturedDiffSnapshot,
    request: GitCapturedDiffRequest
  ) -> Bool {
    ownsCapturedRefresh(requestID: request.requestID)
      && snapshot.repositoryID == capturedRepositoryID
      && snapshot.source == request.source
      && snapshot.requestID == request.requestID
      && snapshot.document.documentID == request.documentID
      && snapshot.document.generation == request.generation
      && capturedDiffSource == request.source
  }

  private func capturedWorkingSnapshot(
    _ snapshot: GitCapturedDiffSnapshot
  ) -> GitWorkingTreeDiffSnapshot {
    GitWorkingTreeDiffSnapshot(
      repoRoot: snapshot.repoRoot, repositoryID: snapshot.repositoryID,
      requestID: snapshot.requestID,
      statusIdentity: GitWorkingTreeStatusIdentity(snapshot.requestID.rawValue),
      classification: .complete,
      document: snapshot.document,
      fileActionsByID: [:]
    )
  }

  private func ownsCapturedRefresh(requestID: GitRequestID) -> Bool {
    !isClosed && capturedRefreshRequestID == requestID
  }

  private func cancelCapturedRefreshWork() {
    capturedRefreshRequestID = nil
    refreshTask?.cancel()
    refreshTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    cancelFileDiffReads()
    currentDiffRequest = nil
    currentDiffDependencies = nil
    pendingProjectionTask?.cancel()
    cancelPendingFileUpdateTasks()
  }

  private func capturedFailureCode(_ error: Error) -> String {
    switch error as? GitCapturedDiffError {
    case .objectUnavailable: "git_captured_source_unavailable"
    case .timeout: "git_captured_diff_timeout"
    case .gitUnavailable: "git_captured_git_unavailable"
    case .outputBound: "git_captured_diff_output_bound"
    case .parseFailure, .invalidFileRail: "git_captured_diff_parse_failed"
    case .commandFailure: "git_captured_diff_command_failed"
    case .cancelled: "git_captured_diff_cancelled"
    case nil: "git_captured_diff_failed"
    }
  }
}
