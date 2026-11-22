import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension ChangesPaneRuntimeModel {
  @discardableResult
  func invokeFileAction(_ actionID: DiffOpaqueActionID) -> Bool {
    guard isWorkingTreeSource, !nativeExecutionInvalidated, !isApplyingAutomaticRefresh, nativeBulkOperationIDs.isEmpty,
      presentedRequestID == currentSnapshot?.requestID,
      let action = currentSnapshot?.fileActionsByID[actionID],
      action.repositoryID == capturedRepositoryID,
      action.paneContentID == paneContentID,
      action.documentID == lastSafeDocument?.documentID,
      action.generation == generation,
      statusSnapshot?.workingTree.changedFiles.contains(action.status) == true,
      action.isEligible,
      !action.isPending
    else { return false }

    let operationID = GitOperationID(UUID().uuidString)
    let mutationRequestID = GitRequestID(operationID.rawValue)
    pendingFileOperations[operationID] = GitChangesPendingFileOperation(
      operationID: operationID,
      family: action.operation.operationFamily,
      paths: action.relatedPaths.isEmpty ? [action.path] : action.relatedPaths)
    projectPendingFileOperations(render: true)
    inlineFailure = nil
    recordDiagnostic(
      phase: .fileAction, result: .started, operationFamily: action.operation.operationFamily)
    let dependencies = dependencies
    let repositoryID = capturedRepositoryID
    let acceptedRequestID = requestID
    let previous = nativeActionTail
    mutationTasks[operationID] = Task { @MainActor [weak self] in
      defer {
        self?.isPublishingNativeMutationRefresh = false
        dependencies.fileOperationBoundary(operationID, nil)
        self?.mutationTasks[operationID] = nil
      }
      var executionGeneration = action.generation
      var executionRequestID = acceptedRequestID
      do {
        var executableAction = action
        if let previous {
          await previous.value
          guard let self, !self.isClosed, !Task.isCancelled,
            self.commentDependencies.commentSourceIsCurrent(),
            self.presentedRequestID == self.currentSnapshot?.requestID,
            let fresh = try self.freshQueuedFileAction(action),
            fresh.isEligible || fresh.pendingOperationID == operationID else { throw CancellationError() }
          executableAction = fresh
        }
        guard self?.isClosed == false, self?.nativeExecutionInvalidated == false, !Task.isCancelled else { throw CancellationError() }
        self?.cancelBackgroundRevalidation()
        self?.cancelFileDiffReads()
        executionRequestID = self?.requestID
        executionGeneration = executableAction.generation
        let completion = try await dependencies.mutateFile(
          executableAction, operationID, mutationRequestID)
        var ownsMutationPresentation = self?.requestID == executionRequestID && self?.generation == executableAction.generation
        var outcomeGeneration = self?.generation
        if let self, !self.isClosed,
          self.pendingFileOperations[operationID] != nil
        {
          if case .failed(let error) = completion.commandStartedDisposition {
            dependencies.recordFileActionFailure()
            self.recordDiagnostic(
              phase: .fileAction, result: .failed,
              operationFamily: action.operation.operationFamily, diagnosticCode: error.diagnosticCode)
          } else {
            self.recordDiagnostic(
              phase: .fileAction, result: .succeeded,
              operationFamily: action.operation.operationFamily)
          }
          self.projectPendingFileOperations(render: true)
        }
        self?.isPublishingNativeMutationRefresh = true
        if let submitSharedRefresh = dependencies.submitSharedRefresh,
          let bridge = dependencies.sharedRefreshBridge
        {
          let effect = GitRefreshRoutingPolicy.effect(
            for: completion.refreshDomains,
            operationID: operationID,
            operationFamily: action.operation.operationFamily
          )
          let prepared = await bridge.prepareForMutation(repositoryID: repositoryID, effect: effect)
          let receipt = prepared.first { $0.paneContentID == action.paneContentID }
          ownsMutationPresentation = ownsMutationPresentation && receipt != nil
          outcomeGeneration = receipt?.paneAcquisitionGeneration ?? outcomeGeneration
          await submitSharedRefresh(
            repositoryID,
            effect,
            []
          )
        } else if let self, !self.isClosed {
          self.startRefresh(operationID: operationID, trigger: .mutation)
          outcomeGeneration = self.generation
        }
        await self?.awaitNativeRefreshPublication()
        if let self, !self.isClosed, ownsMutationPresentation, self.generation == outcomeGeneration,
          case .failed(let error) = completion.commandStartedDisposition {
          self.inlineFailure = ChangesPaneInlineFailure(
            message: error.message, diagnosticCode: error.diagnosticCode)
          self.publishProjection()
        }
        if repositoryID.endpoint != .local {
          dependencies.recordRemoteFileMutation(action, operationID, completion, self?.inlineFailure?.diagnosticCode)
        }
      } catch is CancellationError {
        guard let self, !self.isClosed else { return }
        guard self.pendingFileOperations.removeValue(forKey: operationID) != nil else { return }
        if self.generation == action.generation && self.requestID == acceptedRequestID || previous != nil {
          self.projectPendingFileOperations(render: false)
          if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
            self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
          }
          self.synchronizeCurrentPresentation()
        }
        self.recordDiagnostic(
          phase: .fileAction, result: .cancelled,
          operationFamily: action.operation.operationFamily)
      } catch {
        if repositoryID.endpoint != .local {
          dependencies.recordRemoteFileMutation(action, operationID, nil,
            (error as? GitContractError)?.diagnosticCode ?? "git_changes_file_action_failed")
        }
        guard let self, !Task.isCancelled, !self.isClosed else { return }
        guard self.pendingFileOperations.removeValue(forKey: operationID) != nil else { return }
        guard self.generation == executionGeneration, self.requestID == executionRequestID else {
          self.projectPendingFileOperations(render: false)
          if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
            self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
          }
          self.synchronizeCurrentPresentation()
          return
        }
        self.projectPendingFileOperations(render: true)
        self.inlineFailure = ChangesPaneInlineFailure(
          message: "The file could not be updated.",
          diagnosticCode: "git_changes_file_action_failed")
        dependencies.recordFileActionFailure()
        self.recordDiagnostic(
          phase: .fileAction, result: .failed,
          operationFamily: action.operation.operationFamily,
          diagnosticCode: "git_changes_file_action_failed")
        self.presentationState =
          self.pendingFileOperations.isEmpty
          ? (self.lastSafeDocument == nil ? .failure : .ready) : .pending
        self.publishProjection()
      }
      if let self, !self.isClosed {
        await self.awaitNativeRefreshPublication()
        self.pendingFileOperations[operationID] = nil
        self.projectPendingFileOperations(render: false)
        if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
          self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
        }
        self.synchronizeCurrentPresentation()
        await self.pendingProjectionTask?.value
      }
    }
    if let task = mutationTasks[operationID] { nativeActionTail = Task { await task.value } }
    return true
  }

  private func freshQueuedFileAction(_ action: GitChangesFileAction) throws -> GitChangesFileAction? {
    guard let status = statusSnapshot, let requestID else { return nil }
    let request = GitChangesDiffRequest(repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
      paneContentID: paneContentID, requestID: requestID, documentID: action.documentID,
      generation: generation, sourceMode: action.operation == .stage ? .workingTree : .staged,
      workingTree: status.workingTree, statusIdentity: GitChangesStatusIdentity(requestID.rawValue),
      pendingOperations: orderedPendingFileOperations)
    let snapshot = try GitChangesDiffService().projectMetadata(request)
    return snapshot.fileActionsByID.values.first {
      $0.path == action.path && $0.operation == action.operation
        && $0.repositoryID == action.repositoryID && $0.paneContentID == action.paneContentID
    }
  }

  @discardableResult
  func invokeSelectedFileAction(_ operation: GitChangesFileActionOperation) -> Bool {
    guard let action = selectedFileAction(operation) else { return false }
    return invokeFileAction(action.actionID)
  }

  func selectedFileAction(
    _ operation: GitChangesFileActionOperation
  ) -> GitChangesFileAction? {
    guard let selectedFile = context.selectedFile else { return nil }
    return currentSnapshot?.fileActionsByID.values.first {
      $0.operation == operation && $0.path.rawValue == selectedFile
        && $0.isEligible && !$0.isPending
    }
  }

}
