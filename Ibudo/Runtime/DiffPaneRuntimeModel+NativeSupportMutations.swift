import Foundation
import IbudoCore
import IbudoServices

enum NativeDiffMutation {
  case hunk(DiffFile, DiffHunk, anchorLine: DiffLine? = nil)
  case revert([GitChangedFile])
  case all(DiffLaneIdentity)

  var family: GitOperationFamily {
    switch self {
    case .hunk(let file, _, _): file.lane == .staged ? .unstage : .stage
    case .revert: .discard
    case .all(let lane): lane == .staged ? .unstage : .stage
    }
  }
}

extension DiffPaneRuntimeModel {
  /// Whether a bulk action (stage, unstage or revert all) can start now and has something to act on.
  func nativeBulkActionAvailable(hasChanges: (GitWorkingTreeSnapshot) -> Bool) -> Bool {
    guard let identity = try? currentNativeActionIdentity(), canMutateNative(identity),
      nativeBulkOperationIDs.isEmpty,
      !pendingFileOperations.values.contains(where: { $0.family != .resolve }),
      let workingTree = statusSnapshot?.workingTree else { return false }
    return hasChanges(workingTree)
  }

  /// Stages every unstaged change, or unstages every staged one. Returns a failure message, or nil once started.
  func startNativeStageAll(_ stages: Bool) -> String? {
    guard let identity = try? currentNativeActionIdentity() else {
      return "The Diff pane is busy or stale. Refresh and try again."
    }
    return startNativeMutation(.all(stages ? .unstaged : .staged), identity: identity)
  }

  func startNativeMutation(_ mutation: NativeDiffMutation, identity: DiffRendererIdentity) -> String? {
    guard canMutateNative(identity), nativeBulkOperationIDs.isEmpty,
      let status = statusSnapshot else {
      return "The Diff pane is busy or stale. Refresh and try again."
    }
    let isBulk: Bool
    if case .hunk = mutation { isBulk = false } else { isBulk = true }
    guard !isBulk || !pendingFileOperations.values.contains(where: { $0.family != .resolve }) else {
      return "An operation is already queued for this selection."
    }
    let files: [GitChangedFile]
    switch mutation {
    case .hunk(let file, let hunk, let anchorLine):
      guard lastSafeDocument?.files.contains(file) == true, file.hunks?.contains(hunk) == true,
      anchorLine.map({ hunk.lines.contains($0) && ($0.kind == .addition || $0.kind == .deletion) }) ?? true,
        let row = status.workingTree.changedFiles.first(where: { $0.path == file.displayPath }),
        row.status != .untracked, row.canDiscardChanges, file.status != .typeChanged else {
        return "The hunk changed. Refresh and try again."
      }
      files = [row]
    case .revert(let selection):
      guard !selection.isEmpty, selection.allSatisfy({
        $0.canDiscardChanges && $0.hasUnstagedChanges && status.workingTree.changedFiles.contains($0)
      }) else { return "The selection changed. Refresh and confirm Revert again." }
      files = selection
    case .all(let lane):
      files = status.workingTree.changedFiles.filter { lane == .staged ? $0.stagedState != .none : $0.hasUnstagedChanges }
      guard !files.isEmpty else { return "There are no changes in this view." }
    }
    let selectedPaths = Set(files.flatMap { [$0.path] })
    guard !pendingFileOperations.values.contains(where: { pending in
      pending.paths.contains { selectedPaths.contains($0.rawValue) }
    }) else { return "An operation is already queued for this selection." }
    let operationID = GitOperationID(UUID().uuidString)
    let requestID = GitRequestID(operationID.rawValue)
    let paths = files.compactMap { RepositoryRelativePath(rawValue: $0.path) }
    pendingFileOperations[operationID] = GitWorkingTreePendingFileOperation(
      operationID: operationID, family: mutation.family, paths: paths)
    inlineFailure = nil
    projectPendingFileOperations(render: true)
    recordDiagnostic(phase: .fileAction, result: .started, operationFamily: mutation.family)
    let dependencies = dependencies
    let repositoryID = capturedRepositoryID
    let paneID = paneContentID
    let previous = nativeActionTail
    if isBulk { nativeBulkOperationIDs.insert(operationID) }
    mutationTasks[operationID] = Task { @MainActor [weak self] in
      defer {
        self?.isPublishingNativeMutationRefresh = false
        self?.nativeBulkOperationIDs.remove(operationID)
        dependencies.fileOperationBoundary(operationID, nil)
        self?.mutationTasks[operationID] = nil
        if let self, self.pendingFileOperations.removeValue(forKey: operationID) != nil, !self.isClosed {
          self.projectPendingFileOperations(render: false)
          if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
            self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
          }
          self.synchronizeCurrentPresentation()
        }
        if let self, self.nativeMutationOperationID == operationID {
          self.nativeMutationOperationID = nil
          if !self.isClosed { self.synchronizeCurrentPresentation() }
        }
      }
      var executionIdentity = identity
      do {
        await previous?.value
        guard let self, !self.isClosed, !Task.isCancelled else { throw CancellationError() }
        self.cancelBackgroundRevalidation()
        self.cancelFileDiffReads()
        self.nativeMutationOperationID = operationID
        executionIdentity = try self.currentNativeActionIdentity()
        let bundle = try await self.nativeMutationBundle()
        guard self.pendingFileOperations[operationID] != nil else { throw CancellationError() }
        dependencies.fileOperationBoundary(operationID, bundle)
        let completion: GitOperationCompletion
        switch mutation {
        case .hunk(let file, let hunk, let anchorLine):
          completion = try await bundle.mutation.applyHunk(repoRoot: repositoryID.root,
            file: file, hunk: hunk, operationID: operationID, requestID: requestID, anchorLine: anchorLine)
        case .revert(let files):
          completion = try await bundle.mutation.discardFiles(repoRoot: repositoryID.root,
            files: files, operationID: operationID, requestID: requestID, repositoryFiles: bundle.files)
        case .all(let lane):
          completion = lane == .staged
            ? try await bundle.mutation.unstageAll(repoRoot: repositoryID.root, operationID: operationID, requestID: requestID)
            : try await bundle.mutation.stageAll(repoRoot: repositoryID.root, operationID: operationID, requestID: requestID, repositoryFiles: bundle.files)
        }
        var ownsMutationPresentation = self.ownsNativeIdentity(executionIdentity)
        dependencies.recordNativeMutationOutcome(mutation, paneID, repositoryID, operationID, completion, nil)
        if !self.isClosed { self.projectPendingFileOperations(render: true) }
        var outcomeGeneration = self.generation
        self.isPublishingNativeMutationRefresh = true
        if let submit = dependencies.submitSharedRefresh, let bridge = dependencies.sharedRefreshBridge {
          let effect = GitRefreshRoutingPolicy.effect(for: completion.refreshDomains,
            operationID: operationID, operationFamily: mutation.family)
          let prepared = await bridge.prepareForMutation(repositoryID: repositoryID, effect: effect)
          let receipt = prepared.first { $0.paneContentID == paneID }
          ownsMutationPresentation = ownsMutationPresentation && receipt != nil
          outcomeGeneration = receipt?.paneAcquisitionGeneration ?? outcomeGeneration
          await submit(repositoryID, effect, [])
        } else if !self.isClosed {
          self.startRefresh(operationID: operationID, trigger: .mutation)
          outcomeGeneration = self.generation
        }
        await self.awaitNativeRefreshPublication()
        guard !self.isClosed else { return }
        if case .failed(let error) = completion.commandStartedDisposition {
          guard ownsMutationPresentation, self.generation == outcomeGeneration else { return }
          self.inlineFailure = DiffPaneInlineFailure(message: error.message, diagnosticCode: error.diagnosticCode)
          self.recordDiagnostic(phase: .fileAction, result: .failed,
            operationFamily: mutation.family, diagnosticCode: error.diagnosticCode)
          self.publishProjection()
        } else {
          self.recordDiagnostic(phase: .fileAction, result: .succeeded, operationFamily: mutation.family)
        }
      } catch {
        dependencies.recordNativeMutationOutcome(mutation, paneID, repositoryID, operationID, nil, error)
        guard let self, !self.isClosed,
          self.pendingFileOperations.removeValue(forKey: operationID) != nil else { return }
        guard self.ownsNativeIdentity(executionIdentity) else {
          if self.baseSnapshot?.requestID == self.requestID {
            self.projectPendingFileOperations(render: false)
            if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
              self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
            }
            self.publishProjection()
          }
          return
        }
        self.projectPendingFileOperations(render: false)
        self.presentationState = self.pendingFileOperations.isEmpty ? .ready : .pending
        if error is CancellationError {
          self.recordDiagnostic(phase: .fileAction, result: .cancelled, operationFamily: mutation.family)
        } else {
          let error = error as? GitContractError
          self.inlineFailure = DiffPaneInlineFailure(message: error?.message ?? "The Git operation failed.",
            diagnosticCode: error?.diagnosticCode ?? "git_diff_native_mutation_failed")
          self.recordDiagnostic(phase: .fileAction, result: .failed, operationFamily: mutation.family,
            diagnosticCode: self.inlineFailure?.diagnosticCode)
        }
        self.synchronizeCurrentPresentation()
      }
      if let self, !self.isClosed {
        await self.awaitNativeRefreshPublication()
        self.pendingFileOperations[operationID] = nil
        self.nativeBulkOperationIDs.remove(operationID)
        self.projectPendingFileOperations(render: false)
        if self.presentationState == .pending, self.pendingFileOperations.isEmpty,
            self.baseSnapshot?.requestID == self.requestID {
          self.presentationState = self.lastSafeDocument?.files.isEmpty == true ? .clean : .ready
        }
        if self.nativeMutationOperationID == operationID { self.nativeMutationOperationID = nil }
        self.synchronizeCurrentPresentation()
        await self.pendingProjectionTask?.value
      }
    }
    if let task = mutationTasks[operationID] { nativeActionTail = Task { await task.value } }
    return nil
  }
}
