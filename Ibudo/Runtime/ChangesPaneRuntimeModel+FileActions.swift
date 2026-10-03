import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension ChangesPaneRuntimeModel {
  @discardableResult
  func invokeFileAction(_ actionID: DiffOpaqueActionID) -> Bool {
    guard isWorkingTreeSource, !isApplyingAutomaticRefresh,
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
    mutationTasks[operationID] = Task { @MainActor [weak self] in
      defer {
        dependencies.fileOperationBoundary(operationID, nil)
        self?.mutationTasks[operationID] = nil
      }
      do {
        let completion = try await dependencies.mutateFile(
          action, operationID, mutationRequestID)
        if let self, !self.isClosed,
          self.pendingFileOperations.removeValue(forKey: operationID) != nil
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
        if let submitSharedRefresh = dependencies.submitSharedRefresh,
          let bridge = dependencies.sharedRefreshBridge
        {
          let effect = GitRefreshRoutingPolicy.effect(
            for: completion.refreshDomains,
            operationID: operationID,
            operationFamily: action.operation.operationFamily
          )
          await bridge.prepareForMutation(repositoryID: repositoryID, effect: effect)
          await submitSharedRefresh(
            repositoryID,
            effect
          )
        } else if let self, !self.isClosed {
          self.startRefresh(operationID: operationID, trigger: .userAction)
        }
        if let self, !self.isClosed, case .failed(let error) = completion.commandStartedDisposition {
          self.inlineFailure = ChangesPaneInlineFailure(
            message: error.message, diagnosticCode: error.diagnosticCode)
          self.publishProjection()
        }
        if repositoryID.endpoint != .local {
          dependencies.recordRemoteFileMutation(action, operationID, completion, self?.inlineFailure?.diagnosticCode)
        }
      } catch is CancellationError {
        guard let self, !self.isClosed else { return }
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
    }
    return true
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
