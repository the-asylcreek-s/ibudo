import AppKit
import Combine
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

enum DiffPanePresentationState: Equatable {
  case loading
  case clean
  case ready
  case refreshing
  case pending
  case unavailable
  case failure
  case degraded
}

struct DiffPaneInlineFailure: Equatable {
  let message: String
  let diagnosticCode: String
}

@MainActor
final class DiffPaneRuntimeModel: ObservableObject {
  @Published private(set) var context: DiffPaneContext
  @Published var presentationState: DiffPanePresentationState = .loading
  @Published var lastSafeDocument: DiffDocument?
  var commentOwner: () -> DiffPaneCommentOwner? = { nil }
  var cancelCommentObservation: (() -> Void)?
  var pendingSharedCommentMutations: Set<String> = []
  var commentMutationResult: DiffCommentMutationResult?
  var isCommentEditorFocused = false
  @Published var inlineFailure: DiffPaneInlineFailure?
  @Published private(set) var hostView: NSView?
  @Published var generation = 0 {
    didSet {
      isCommentEditorFocused = false
      commentMutationResult = nil
    }
  }
  @Published private(set) var statusSnapshot: GitRepositorySnapshot?

  let paneContentID: PaneContentID
  let handle: DiffRendererRuntimeHandle

  let capturedRepoRoot: String
  let capturedRepositoryID: GitRepositoryID
  let dependencies: DiffPaneRuntimeDependencies
  private let contextDidChange: @MainActor (DiffPaneContext) -> Void
  var currentSnapshot: GitWorkingTreeDiffSnapshot?
  var baseSnapshot: GitWorkingTreeDiffSnapshot?
  var refreshTask: Task<Void, Never>?
  var automaticRefreshTask: Task<Void, Never>?
  var backgroundStatusRefreshID: UUID?
  var automaticRefreshID: UUID?
  var isApplyingAutomaticRefresh = false
  var deferredFileDiffPaths: Set<RepositoryRelativePath> = []
  var pendingAutomaticRefresh: DiffPaneAutomaticRefresh?
  /// Set when a refresh that named its files was dropped or failed: the next one re-reads every file.
  var unscopedNextRefresh = false
  /// An untracked image's diff never changes, so its open row reads again when this names it.
  var contentChanges = GitContentChangeLog()
  var fileActivationTask: Task<Void, Never>?
  var fileActivationTaskID: UUID?
  private var pendingFileActivations: [String] = []
  var pendingCommentReveal: ComposerSourceCommentID?
  var commentRevealActivationCompleted = false
  var fileDiffRequestIDs: [RepositoryRelativePath: UUID] = [:]
  var fileDiffTasks: [RepositoryRelativePath: Task<Void, Never>] = [:]
  var currentDiffRequest: GitWorkingTreeDiffRequest?
  var projectedCommentSourceIsCurrent = true
  var commentDocumentDependencies: DiffPaneRuntimeDependencies?
  var currentDiffDependencies: DiffPaneRuntimeDependencies?
  var nativeExecutionInvalidated = false
  var nativeBulkOperationIDs: Set<GitOperationID> = []
  var isPublishingNativeMutationRefresh = false
  var isExecutingQueuedManualRefresh = false
  var queuedManualRefreshTask: Task<Void, Never>?
  var nativeActionTail: Task<Void, Never>?
  var nativeConflictTask: Task<GitSidebarConflictPresentation?, Error>?
  var nativeMutationOperationID: GitOperationID?
  var mutationTasks: [GitOperationID: Task<Void, Never>] = [:]
  var pendingFileOperations: [GitOperationID: GitWorkingTreePendingFileOperation] = [:]
  var pendingProjectionTask: Task<Void, Never>?
  var pendingFileUpdateTasks: [String: Task<Void, Never>] = [:]
  var requestID: GitRequestID?
  var presentedRequestID: GitRequestID?
  var presentedCapturedProjectionIdentity: DiffRendererIdentity?
  var presentedCapturedSourceIdentity: CapturedDiffSourceIdentity?
  var presentedCapturedAcquisitionGeneration: Int?
  var capturedRefreshRequestID: GitRequestID?
  /// The last read of a commit, branch or stash diff found no connection to its repository.
  var missedCapturedSource = false
  private var stateObservation: DiffRendererRuntimeStateObservation?
  var hasLoaded = false
  var isClosed = false {
    didSet { if isClosed { isCommentEditorFocused = false } }
  }
  var isWaitingForExecution = false
  var isVisible = false { didSet { if !isVisible { isWaitingForExecution = false } } }
  var projectionRevision = 0
  private var latestSelectionRevision = 0
  private var latestFilterRevision = 0
  private var latestVisibilityRevision = 0
  var pendingCapturedUserReadIntent: CapturedDiffUserReadIntent?
  /// A commit pane's scope menu history; nil for panes that read it from shared refreshes.
  var scopeHistory: GitDiffScopeHistory?
  var scopeHistoryTask: Task<Void, Never>?
  /// Branch scope: what the last read resolved, the cached ref list, and whether the user chose to
  /// compare snapshots directly. Direct is not persisted; a new source starts a new model.
  var branchResolution: GitBranchDiffResolution?
  var branchRefList: GitBranchScopeRefList?
  var comparesBranchDirectly = false
  let opaqueRepositoryID: String

  var isWorkingTreeSource: Bool {
    if case .uncommitted = context.capturedSource { return true }
    return false
  }

  init(
    paneContentID: PaneContentID,
    capturedContext: DiffPaneContext,
    handle: DiffRendererRuntimeHandle,
    initialUserReadIntent: CapturedDiffUserReadIntent? = nil,
    dependencies: DiffPaneRuntimeDependencies,
    contextDidChange: @escaping @MainActor (DiffPaneContext) -> Void = { _ in }
  ) {
    self.paneContentID = paneContentID
    context = capturedContext
    capturedRepoRoot = capturedContext.repoRoot
    capturedRepositoryID = capturedContext.repositoryID
    opaqueRepositoryID = DiffPaneProjectionBuilder.opaqueRepositoryID(
      for: capturedContext.repoRoot)
    self.handle = handle
    pendingCapturedUserReadIntent = initialUserReadIntent
    self.dependencies = dependencies.bindingExecution(for: paneContentID, context: capturedContext)
    self.contextDidChange = contextDidChange
    hostView = handle.hostView
    stateObservation = handle.observeState { [weak self] state in
      guard let self else { return }
      self.hostView = handle.hostView
      if case .degraded = state {
        self.presentationState = .degraded
      }
    }
  }

  func applyPersistedIntent(_ updated: DiffPaneContext) {
    guard updated.repoRoot == capturedRepoRoot,
      updated.repositoryID == capturedRepositoryID,
      updated.capturedSource.hasSameStableIdentity(as: context.capturedSource)
    else { return }
    let fileRailChanged = updated.fileRailState != context.fileRailState
    var next = contextWithUpdatedCapturedDescriptor(from: updated)
    if updated.selectedFile != context.selectedFile {
      next = next.replacingSelectedFile(updated.selectedFile)
      if let selectedFile = updated.selectedFile,
        let document = lastSafeDocument,
        let fileID = document.files.first(where: { $0.displayPath == selectedFile })?.fileID
      {
        next = context(next, focusing: fileID, hunkID: nil)
      }
    }
    if updated.fileRailState != context.fileRailState {
      next = next.replacingFileRailState(updated.fileRailState)
    }
    if next != context {
      updateContext(next)
      applyPaneRailState(render: false)
      if fileRailChanged { synchronizeCurrentPresentation() }
    }
  }

  func activateFile(_ path: String, commentID: ComposerSourceCommentID? = nil) {
    if let commentID, pendingCommentReveal == commentID { return }
    if commentID != nil { pendingFileActivations.removeAll() }
    pendingCommentReveal = commentID
    commentRevealActivationCompleted = false
    guard !isClosed else { return }
    var updated = context.replacingSelectedFile(path)
    if let fileID = lastSafeDocument?.files.first(where: { $0.displayPath == path })?.fileID {
      updated = context(updated, focusing: fileID, hunkID: nil)
    }
    if updated != context {
      updateContext(updated)
      applyPaneRailState(render: false)
    }
    pendingFileActivations.append(path)
    deliverPendingFileActivation()
  }

  func toggleFileRail() {
    _ = setFileRailVisible(!context.fileRailState.isVisible)
  }

  @discardableResult
  func setFileRailVisible(_ isVisible: Bool, synchronize: Bool = true) -> Bool {
    guard
      let state = try? DiffPaneFileRailState(
        isVisible: isVisible, filterText: context.fileRailState.filterText)
    else { return false }
    guard state != context.fileRailState else { return true }
    updateContext(context.replacingFileRailState(state))
    applyPaneRailState(render: synchronize)
    return true
  }

  @discardableResult
  func selectFile(_ path: RepositoryRelativePath, origin: DiffFileRailSelectionOrigin) -> Bool {
    pendingCommentReveal = nil
    guard origin == .tree || origin == .native,
      currentSnapshot?.document.fileRail?.rows.contains(where: { $0.path == path }) == true
    else { return false }
    if origin == .native {
      guard context.selectedFile != path.rawValue else { return true }
      updateContext(context.replacingSelectedFile(path.rawValue))
      applyPaneRailState(render: true)
    } else {
      activateFile(path.rawValue)
    }
    return true
  }

  @discardableResult
  func updateFileRailFilter(_ state: DiffFileRailFilterState) -> Bool {
    guard state.origin == .tree,
      let railState = try? DiffPaneFileRailState(
        isVisible: context.fileRailState.isVisible,
        filterText: state.filterText)
    else { return false }
    guard railState != context.fileRailState else { return true }
    updateContext(context.replacingFileRailState(railState))
    applyPaneRailState(render: false)
    return true
  }

  @discardableResult
  func navigate(_ target: DiffNavigationTarget) -> Bool {
    switch target {
    case .previousFile:
      navigateFile(offset: -1)
    case .nextFile:
      navigateFile(offset: 1)
    case .previousHunk:
      navigateHunk(offset: -1)
    case .nextHunk:
      navigateHunk(offset: 1)
    }
  }

  @discardableResult
  func consumeRendererIntent(
    _ intent: DiffRendererIntent,
    identity: DiffRendererIdentity
  ) -> Bool {
    switch intent {
    case .navigate(let navigation):
      guard ownsPresentation(identity: identity) else { return false }
      return navigate(navigation.target)
    case .copy(let copy):
      guard ownsPresentation(identity: identity) else { return false }
      guard let range = copy.range, let text = copiedText(in: range) else { return false }
      return dependencies.copyText(text)
    case .selectFile(let selection):
      guard ownsPresentation(identity: identity) else { return false }
      guard selection.origin == .tree || selection.origin == .native else { return false }
      guard selection.revision == 0 || selection.revision > latestSelectionRevision else {
        return false
      }
      latestSelectionRevision = max(latestSelectionRevision, selection.revision)
      return selectFile(selection.path, origin: selection.origin)
    case .changeFileRailFilter(let state):
      guard ownsPresentation(identity: identity) else { return false }
      guard state.revision == 0 || state.revision > latestFilterRevision else { return false }
      latestFilterRevision = max(latestFilterRevision, state.revision)
      return updateFileRailFilter(state)
    case .invokeFileAction(let action):
      guard owns(identity: identity) else { return false }
      return invokeFileAction(action.actionID)
    case .requestFileDiff(let request):
      guard owns(identity: identity) else { return false }
      return requestFileDiff(request.path)
    case .refreshDiffPane:
      guard ownsPresentation(identity: identity), canRefresh else { return false }
      refresh()
      return true
    case .setDiffPaneFileRailVisibility(let intent):
      guard ownsPresentation(identity: identity) else { return false }
      guard intent.revision == 0 || intent.revision > latestVisibilityRevision else {
        return false
      }
      latestVisibilityRevision = max(latestVisibilityRevision, intent.revision)
      return setFileRailVisible(intent.isVisible, synchronize: false)
    case .retryDiffPane:
      guard ownsPresentation(identity: identity), canRetry else { return false }
      retry()
      return true
    case .setCommentEditorFocus(let isFocused):
      guard ownsPresentation(identity: identity) else { return false }
      isCommentEditorFocused = isFocused
      return true
    case .requestCommentChip(let intent):
      return createComment(intent, identity: identity)
    case .updateCommentChip(let intent):
      return updateComment(intent, identity: identity)
    case .removeCommentChip(let intent):
      return removeComment(intent, identity: identity)
    case .discardHunk:
      return false
    }
  }

  func fileAction(_ actionID: DiffOpaqueActionID) -> GitWorkingTreeFileAction? {
    currentSnapshot?.fileActionsByID[actionID]
  }

  func isActionAvailable(_ kind: DiffPaneActionKind) -> Bool {
    guard !isClosed else { return false }
    switch kind {
    case .refresh, .toggleFileRail:
      return true
    case .toggleAllFiles:
      return lastSafeDocument?.files.isEmpty == false
    case .showUncommitted, .showBranchChanges:
      if case .stash = context.capturedSource { return false }
      return true
    case .selectFile:
      return currentSnapshot?.document.fileRail?.rows.isEmpty == false
    case .stageSelectedFile:
      return selectedFileAction(.stage) != nil
    case .unstageSelectedFile:
      return selectedFileAction(.unstage) != nil
    case .stageAll, .revertAll:
      return nativeBulkActionAvailable { $0.hasUnstagedChanges }
    case .unstageAll:
      return nativeBulkActionAvailable { $0.hasStagedChanges }
    case .previousFile, .nextFile:
      return currentSnapshot?.document.fileRail?.rows.isEmpty == false
    case .previousHunk, .nextHunk:
      return lastSafeDocument?.files.contains { $0.hunks?.isEmpty == false } == true
    }
  }

  func cancel() {
    isWaitingForExecution = false
    pendingCommentReveal = nil
    cancelCommentObservation?()
    cancelCommentObservation = nil
    guard !isClosed else { return }
    recordDiagnostic(phase: .cleanup, result: .cancelled)
    isClosed = true
    cancelAutomaticRefresh()
    refreshTask?.cancel()
    refreshTask = nil
    scopeHistoryTask?.cancel()
    scopeHistoryTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    pendingFileActivations.removeAll()
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    fileDiffRequestIDs.removeAll()
    currentDiffRequest = nil
    currentDiffDependencies = nil
    pendingFileOperations.removeAll()
    pendingProjectionTask?.cancel()
    pendingProjectionTask = nil
    cancelPendingFileUpdateTasks()
    currentSnapshot = nil
    baseSnapshot = nil
    requestID = nil
    presentedRequestID = nil
    presentedCapturedProjectionIdentity = nil
    presentedCapturedSourceIdentity = nil
    presentedCapturedAcquisitionGeneration = nil
    handle.cancelDocumentRequest()
    stateObservation?.cancel()
    stateObservation = nil
  }

  deinit {
    automaticRefreshTask?.cancel()
    refreshTask?.cancel()
    scopeHistoryTask?.cancel()
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    fileDiffTasks.values.forEach { $0.cancel() }
    pendingProjectionTask?.cancel()
    pendingFileUpdateTasks.values.forEach { $0.cancel() }
  }

  func startRefresh(
    operationID: GitOperationID?,
    trigger: DiffPaneRefreshTrigger,
    acceptedStatus: GitRepositorySnapshot? = nil,
    executionReceipt: GitRemoteExecutionReceipt? = nil
  ) {
    guard !isClosed else { return }
    if canRevalidateAcceptedSnapshot, operationID == nil || isPublishingNativeMutationRefresh {
      startBackgroundRevalidation(status: acceptedStatus, executionReceipt: executionReceipt, userInitiated: trigger == .userAction, operationID: operationID,
        recordsFailureActivity: trigger.recordsFailureActivity(for: capturedRepositoryID))
      return
    }
    isWaitingForExecution = trigger != .mutation && executionStartupIsPending
    cancelAutomaticRefresh()
    refreshTask?.cancel()
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    fileDiffRequestIDs.removeAll()
    currentDiffRequest = nil
    currentDiffDependencies = nil
    pendingProjectionTask?.cancel()
    cancelPendingFileUpdateTasks()
    let isInitialLoad = lastSafeDocument == nil
    if acceptedStatus == nil {
      generation += 1
    }
    let refreshGeneration = generation
    let refreshRequestID = GitRequestID(UUID().uuidString)
    requestID = refreshRequestID
    markRetainedContentStale()
    presentationState =
      pendingFileOperations.isEmpty
      ? (lastSafeDocument == nil ? .loading : .refreshing) : .pending
    inlineFailure = nil
    if acceptedStatus == nil {
      publishProjection(includeFileRail: true)
    }
    recordDiagnostic(
      phase: .acquisition, result: .started,
      requestID: refreshRequestID,
      documentID: "diff-document:\(paneContentID.rawValue)",
      generation: refreshGeneration)
    let dependencies = dependencies.bindRefreshExecution?(operationID, executionReceipt) ?? dependencies
    refreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let status =
          if let acceptedStatus {
            acceptedStatus
          } else {
            try await dependencies.refreshStatus(capturedRepoRoot, operationID)
          }
        try Task.checkCancellation()
        guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
        guard status.repositoryID == capturedRepositoryID,
          status.availability.state == .available
        else {
          throw DiffPaneRuntimeError.unavailableRepository
        }
        let request = GitWorkingTreeDiffRequest(
          repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
          paneContentID: paneContentID,
          requestID: refreshRequestID,
          documentID: "diff-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          workingTree: status.workingTree,
          statusIdentity: GitWorkingTreeStatusIdentity(refreshRequestID.rawValue),
          pendingOperations: orderedPendingFileOperations)
        let metadata = try await dependencies.acquireDiff(request)
        try Task.checkCancellation()
        guard owns(snapshot: metadata, request: request) else { return }
        let acquiredSnapshot = try await hydrateRetainedFiles(in: metadata, request: request, dependencies: dependencies)
        currentDiffRequest = request
        currentDiffDependencies = dependencies
        commentDocumentDependencies = dependencies
        recordDiagnostic(
          phase: .parsingFallback, result: .succeeded,
          requestID: refreshRequestID,
          documentID: request.documentID,
          generation: refreshGeneration,
          diagnosticCode: acquiredSnapshot.diffPaneDiagnosticCode)
        let oldPaths = lastSafeDocument?.fileRail?.rows.map(\.path.rawValue) ?? []
        let newPaths = acquiredSnapshot.document.fileRail?.rows.map(\.path.rawValue) ?? []
        reconcileSelection(oldPaths: oldPaths, newPaths: newPaths)
        let snapshot = applyingPaneRailState(to: acquiredSnapshot)
        let restoreIntent: DiffRendererRestoreIntent =
          isInitialLoad
          ? .native(restoreHints(for: snapshot.document)) : .preserveSession
        do {
          try await handle.render(
            projectedDocument(snapshot.document, requestID: refreshRequestID),
            requestID: refreshRequestID.rawValue,
            restoreIntent: restoreIntent)
        } catch is CancellationError {
          throw CancellationError()
        } catch DiffRendererBridgeError.superseded {
          throw CancellationError()
        } catch {
          guard owns(snapshot: snapshot, request: request) else { return }
          inlineFailure = DiffPaneInlineFailure(
            message: "The renderer is unavailable.", diagnosticCode: "renderer_failed")
          presentationState = pendingFileOperations.isEmpty ? .degraded : .pending
          recordDiagnostic(phase: .refresh, result: .failed, requestID: refreshRequestID,
            documentID: request.documentID, generation: refreshGeneration, diagnosticCode: "renderer_failed")
          if trigger.recordsFailureActivity(for: capturedRepositoryID) { dependencies.recordAcquisitionFailure() }
          return
        }
        guard owns(snapshot: snapshot, request: request) else { return }
        presentedRequestID = refreshRequestID
        resetRendererIntentRevisions()
        // A full refresh re-reads every file, so nothing is left for the next one to widen. A
        // failed one keeps the old snapshot, so the flag stays set until this point.
        unscopedNextRefresh = false
        accept(snapshot: snapshot, status: status)
        deliverPendingFileActivation()
        recordDiagnostic(
          phase: .refresh, result: .succeeded,
          requestID: refreshRequestID, documentID: request.documentID,
          generation: refreshGeneration)
      } catch is CancellationError {
        recordDiagnostic(
          phase: .acquisition, result: .cancelled,
          requestID: refreshRequestID,
          documentID: "diff-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          diagnosticCode: "git_diff_diff_cancelled")
      } catch GitWorkingTreeDiffError.cancelled {
        recordDiagnostic(
          phase: .acquisition, result: .cancelled,
          requestID: refreshRequestID,
          documentID: "diff-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          diagnosticCode: "git_diff_diff_cancelled")
      } catch GitWorkingTreeDiffError.timeout {
        handleAcquisitionFailure(
          code: "git_diff_diff_timeout", generation: refreshGeneration,
          requestID: refreshRequestID, trigger: trigger)
      } catch GitWorkingTreeDiffError.commandFailed {
        handleAcquisitionFailure(
          code: "git_diff_diff_command_failed", generation: refreshGeneration,
          requestID: refreshRequestID, trigger: trigger)
      } catch DiffPaneRuntimeError.unavailableRepository {
        handleUnavailableRepository(
          generation: refreshGeneration, requestID: refreshRequestID, trigger: trigger)
      } catch let error as GitContractError
        where error.code == .pathMissing || error.code == .notARepository
      {
        handleUnavailableRepository(
          generation: refreshGeneration, requestID: refreshRequestID, trigger: trigger)
      } catch {
        guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
        if !waitForExecutionStartup(error: error, isMutation: trigger == .mutation) {
          handleAcquisitionFailure(
            code: "git_diff_refresh_failed", generation: refreshGeneration,
            requestID: refreshRequestID, trigger: trigger)
        }
      }
      if owns(generation: refreshGeneration, requestID: refreshRequestID) {
        refreshTask = nil
      }
    }
  }

  private func handleAcquisitionFailure(
    code: String,
    generation refreshGeneration: Int,
    requestID refreshRequestID: GitRequestID,
    trigger: DiffPaneRefreshTrigger
  ) {
    guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
    isWaitingForExecution = false
    inlineFailure = DiffPaneInlineFailure(
      message: "The diff could not be refreshed.", diagnosticCode: code)
    presentationState = pendingFileOperations.isEmpty ? .failure : .pending
    publishProjection()
    if trigger.recordsFailureActivity(for: capturedRepositoryID) { dependencies.recordAcquisitionFailure() }
    recordDiagnostic(
      phase: .acquisition, result: .failed,
      requestID: refreshRequestID,
      documentID: "diff-document:\(paneContentID.rawValue)",
      generation: refreshGeneration,
      diagnosticCode: code)
  }

  private func handleUnavailableRepository(
    generation refreshGeneration: Int,
    requestID refreshRequestID: GitRequestID,
    trigger: DiffPaneRefreshTrigger
  ) {
    guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
    isWaitingForExecution = false
    inlineFailure = DiffPaneInlineFailure(
      message: "The captured repository is unavailable.",
      diagnosticCode: "git_diff_repository_unavailable")
    presentationState = pendingFileOperations.isEmpty ? .unavailable : .pending
    publishProjection()
    if trigger.recordsFailureActivity(for: capturedRepositoryID) { dependencies.recordAcquisitionFailure() }
    recordDiagnostic(
      phase: .acquisition, result: .failed,
      requestID: refreshRequestID,
      documentID: "diff-document:\(paneContentID.rawValue)",
      generation: refreshGeneration,
      diagnosticCode: "git_diff_repository_unavailable")
  }

  func recordDiagnostic(
    phase: DiffPaneRuntimeDiagnosticPhase,
    result: DiffPaneRuntimeDiagnosticResult,
    requestID: GitRequestID? = nil,
    documentID: String? = nil,
    generation: Int? = nil,
    operationFamily: GitOperationFamily? = nil,
    diagnosticCode: String? = nil,
    fileIdentity: String? = nil
  ) {
    dependencies.recordDiagnostic(
      DiffPaneRuntimeDiagnostic(
        phase: phase,
        result: result,
        paneID: paneContentID,
        repoRoot: capturedRepoRoot,
        requestID: requestID ?? self.requestID,
        documentID: documentID ?? lastSafeDocument?.documentID,
        generation: generation ?? self.generation,
        operationFamily: operationFamily,
        diagnosticCode: diagnosticCode, fileIdentity: fileIdentity))
  }

  func owns(identity: DiffRendererIdentity) -> Bool {
    return !isClosed
      && identity.paneID == paneContentID.rawValue
      && identity.requestID == presentedRequestID?.rawValue
      && identity.documentID == lastSafeDocument?.documentID
      && identity.generation == lastSafeDocument?.generation
  }

  private func navigateFile(offset: Int) -> Bool {
    guard let paths = currentSnapshot?.document.fileRail?.rows.map(\.path.rawValue),
      !paths.isEmpty
    else { return false }
    let currentIndex = context.selectedFile.flatMap(paths.firstIndex(of:))
    let fallback = offset > 0 ? 0 : paths.count - 1
    let targetIndex = currentIndex.map { min(max($0 + offset, 0), paths.count - 1) } ?? fallback
    focus(path: paths[targetIndex], hunkID: nil)
    return true
  }

  private func navigateHunk(offset: Int) -> Bool {
    guard let document = lastSafeDocument else { return false }
    let hunks = document.files.flatMap { file in
      (file.hunks ?? []).map { (path: file.displayPath, fileID: file.fileID, hunkID: $0.hunkID) }
    }
    guard !hunks.isEmpty else { return false }
    let focused = context.rendererRestoreState.values
    let currentIndex =
      hunks.firstIndex {
        $0.fileID == focused["focused_file"] && $0.hunkID == focused["focused_hunk"]
      }
      ?? context.selectedFile.flatMap { selected in
        hunks.firstIndex { $0.path == selected }
      }
    let fallback = offset > 0 ? 0 : hunks.count - 1
    let targetIndex = currentIndex.map { min(max($0 + offset, 0), hunks.count - 1) } ?? fallback
    let target = hunks[targetIndex]
    let railPaths = currentSnapshot?.document.fileRail?.rows.map(\.path.rawValue) ?? []
    let durablePath =
      railPaths.contains(target.path) ? target.path : context.selectedFile ?? target.path
    focus(path: durablePath, fileID: target.fileID, hunkID: target.hunkID)
    return true
  }

  private func focus(
    path: String,
    fileID: String? = nil,
    hunkID: String?,
    synchronize: Bool = true
  ) {
    guard let document = lastSafeDocument else { return }
    let resolvedFileID =
      fileID
      ?? document.files.first(where: { $0.displayPath == path })?.fileID
      ?? document.files.first?.fileID
    guard let resolvedFileID else {
      updateContext(context.replacingSelectedFile(path))
      return
    }
    let updated = context(
      context.replacingSelectedFile(path), focusing: resolvedFileID, hunkID: hunkID)
    updateContext(updated)
    applyPaneRailState(render: false)
    if synchronize {
      synchronizeCurrentPresentation(restoreIntent: .native(restoreHints(for: document)))
    }
  }

  private func context(
    _ context: DiffPaneContext,
    focusing fileID: String,
    hunkID: String?
  ) -> DiffPaneContext {
    var values = context.rendererRestoreState.values
    values["focused_file"] = fileID
    values["focused_hunk"] = hunkID
    values.removeValue(forKey: "focused_line")
    return context.replacingRendererRestoreState(
      DiffPaneRendererRestoreState(values: values))
  }

  func owns(
    snapshot: GitWorkingTreeDiffSnapshot,
    request: GitWorkingTreeDiffRequest
  ) -> Bool {
    owns(generation: request.generation, requestID: request.requestID)
      && snapshot.repositoryID == capturedRepositoryID
      && snapshot.requestID == request.requestID
      && snapshot.document.documentID == request.documentID
      && snapshot.document.generation == request.generation
  }

  func accept(snapshot: GitWorkingTreeDiffSnapshot, status: GitRepositorySnapshot, publish: Bool = true, isFreshRead: Bool = true) {
    if isFreshRead, status.availability.state == .available { nativeExecutionInvalidated = false }
    isWaitingForExecution = false
    let oldPaths = lastSafeDocument?.fileRail?.rows.map(\.path.rawValue) ?? []
    let newPaths = snapshot.document.fileRail?.rows.map(\.path.rawValue) ?? []
    reconcileSelection(oldPaths: oldPaths, newPaths: newPaths)
    baseSnapshot = snapshot
    statusSnapshot = status
    hostView = handle.hostView
    projectPendingFileOperations(render: publish && !pendingFileOperations.isEmpty)
    if pendingFileOperations.isEmpty {
      presentationState = newPaths.isEmpty ? .clean : .ready
      if publish { publishProjection() }
    }
  }

  func resetRendererIntentRevisions() {
    latestSelectionRevision = 0
    latestFilterRevision = 0
    latestVisibilityRevision = 0
  }

  func reconcileSelection(oldPaths: [String], newPaths: [String]) {
    guard let selection = context.selectedFile, !newPaths.contains(selection) else { return }
    guard let oldIndex = oldPaths.firstIndex(of: selection) else {
      updateContext(context.replacingSelectedFile(nil))
      return
    }
    let replacement =
      newPaths.indices.contains(oldIndex)
      ? newPaths[oldIndex]
      : newPaths.last
    updateContext(context.replacingSelectedFile(replacement))
  }

  func updateContext(_ context: DiffPaneContext) {
    self.context = context
    contextDidChange(context)
  }

  func deliverPendingFileActivation() {
    guard fileActivationTask == nil,
      let path = pendingFileActivations.first,
      let document = lastSafeDocument,
      presentedRequestID != nil,
      presentationState == .ready || presentationState == .pending
    else { return }
    guard let fileID = document.files.first(where: { $0.displayPath == path })?.fileID else {
      pendingFileActivations.removeFirst()
      deliverPendingFileActivation()
      return
    }
    let updated = context(context.replacingSelectedFile(path), focusing: fileID, hunkID: nil)
    if updated != context { updateContext(updated) }
    pendingFileActivations.removeFirst()
    let taskID = UUID()
    let revealingCommentID = pendingCommentReveal
    fileActivationTaskID = taskID
    let render = refreshTask
    fileActivationTask = Task { @MainActor [weak self] in
      // A mode switch renders its document asynchronously; activating first is undone by that render.
      await render?.value
      guard let self, !Task.isCancelled, fileActivationTaskID == taskID else { return }
      try? await handle.activateFile(fileID)
      guard !Task.isCancelled, fileActivationTaskID == taskID else { return }
      commentRevealActivationCompleted = pendingCommentReveal == revealingCommentID
      await restorePendingCommentReveal()
      fileActivationTask = nil
      fileActivationTaskID = nil
      deliverPendingFileActivation()
    }
  }

  func restoreHints(for document: DiffDocument) -> DiffRestoreHints? {
    DiffRestoreHintValidator.hints(from: context.rendererRestoreState, in: document)
  }

  var orderedPendingFileOperations: [GitWorkingTreePendingFileOperation] {
    pendingFileOperations.values.sorted { $0.operationID.rawValue < $1.operationID.rawValue }
  }

  func projectPendingFileOperations(render: Bool) {
    guard let baseSnapshot,
      let rail = baseSnapshot.document.fileRail
    else { return }
    let pending = orderedPendingFileOperations
    var pendingByPath: [RepositoryRelativePath: GitWorkingTreePendingFileOperation] = [:]
    for operation in pending {
      for path in operation.paths { pendingByPath[path] = operation }
    }
    guard
      let rows = try? rail.rows.map({ row in
        let isPending = pendingByPath[row.path] != nil
        return try DiffFileRailRow(
          rowID: row.rowID,
          path: row.path,
          status: row.status,
          stagedState: row.stagedState,
          additions: row.additions,
          deletions: row.deletions,
          isConflicted: row.isConflicted,
          isPending: isPending,
          contentState: row.contentState,
          stageActionID: isPending ? nil : row.stageActionID,
          unstageActionID: isPending ? nil : row.unstageActionID)
      })
    else { return }
    let actions = baseSnapshot.fileActionsByID.mapValues { action in
      let operation = pending.first { pending in
        pending.paths.contains(action.path)
          || pending.paths.contains { action.relatedPaths.contains($0) }
      }
      return GitWorkingTreeFileAction(
        actionID: action.actionID,
        operation: action.operation,
        repoRoot: action.repoRoot, repositoryID: action.repositoryID,
        paneContentID: action.paneContentID,
        documentID: action.documentID,
        generation: action.generation,
        path: action.path,
        relatedPaths: action.relatedPaths,
        status: action.status,
        pendingOperationID: operation?.operationID,
        isPending: operation != nil,
        isEligible: (action.isEligible || action.pendingOperationID != nil) && operation == nil)
    }
    guard
      let projectedRail = try? DiffFileRailSnapshot(
        rows: rows,
        isVisible: context.fileRailState.isVisible,
        filterText: context.fileRailState.filterText,
        selectedPath: selectedRailPath(in: rows))
    else { return }
    let document = DiffDocument(
      documentID: baseSnapshot.document.documentID,
      sourceKey: baseSnapshot.document.sourceKey,
      generation: baseSnapshot.document.generation,
      files: baseSnapshot.document.files,
      summary: baseSnapshot.document.summary,
      renderPolicy: baseSnapshot.document.renderPolicy,
      capabilities: baseSnapshot.document.capabilities,
      fileRail: projectedRail)
    currentSnapshot = GitWorkingTreeDiffSnapshot(
      repoRoot: baseSnapshot.repoRoot, repositoryID: baseSnapshot.repositoryID,
      requestID: baseSnapshot.requestID,
      statusIdentity: baseSnapshot.statusIdentity,
      classification: baseSnapshot.classification,
      document: document,
      fileActionsByID: actions)
    lastSafeDocument = document
    if !pending.isEmpty, !nativeExecutionInvalidated { presentationState = .pending }
    guard render, presentedRequestID != nil else { return }
    pendingProjectionTask?.cancel()
    pendingProjectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      try? await handle.updateDiffPane(projectedDocument(document, includeFileRail: true))
    }
  }

  private func applyPaneRailState(render: Bool) {
    guard let baseSnapshot else { return }
    self.baseSnapshot = applyingPaneRailState(to: baseSnapshot)
    projectPendingFileOperations(render: render)
  }

  func applyingPaneRailState(to snapshot: GitWorkingTreeDiffSnapshot) -> GitWorkingTreeDiffSnapshot {
    guard let rail = snapshot.document.fileRail,
      let updatedRail = try? DiffFileRailSnapshot(
        rows: rail.rows,
        isVisible: context.fileRailState.isVisible,
        filterText: context.fileRailState.filterText,
        selectedPath: selectedRailPath(in: rail.rows))
    else { return snapshot }
    return replacingSnapshot(
      snapshot,
      document: replacingDocument(snapshot.document, fileRail: updatedRail),
      actions: snapshot.fileActionsByID)
  }

  func markRetainedContentStale() {
    guard let retainedSnapshot = currentSnapshot ?? baseSnapshot,
      let rail = retainedSnapshot.document.fileRail,
      let rows = try? rail.rows.map({ row in
        try DiffFileRailRow(
          rowID: row.rowID, path: row.path, status: row.status,
          stagedState: row.stagedState, additions: row.additions, deletions: row.deletions,
          isConflicted: row.isConflicted, isPending: row.isPending, contentState: .stale,
          stageActionID: nil, unstageActionID: nil)
      }),
      let staleRail = try? DiffFileRailSnapshot(
        rows: rows, isVisible: rail.isVisible, filterText: rail.filterText,
        selectedPath: selectedRailPath(in: rows))
    else { return }
    let capabilities = DiffRendererCapabilities(
      navigation: retainedSnapshot.document.capabilities.navigation,
      copy: retainedSnapshot.document.capabilities.copy,
      fileAction: false,
      discardHunk: retainedSnapshot.document.capabilities.discardHunk,
      commentChip: false)
    let document = replacingDocument(
      retainedSnapshot.document, capabilities: capabilities, fileRail: staleRail)
    let actions = retainedSnapshot.fileActionsByID.mapValues { action in
      GitWorkingTreeFileAction(
        actionID: action.actionID, operation: action.operation, repoRoot: action.repoRoot, repositoryID: action.repositoryID,
        paneContentID: action.paneContentID, documentID: action.documentID,
        generation: action.generation, path: action.path, relatedPaths: action.relatedPaths,
        status: action.status, pendingOperationID: action.pendingOperationID,
        isPending: action.isPending, isEligible: false)
    }
    let stale = replacingSnapshot(retainedSnapshot, document: document, actions: actions)
    self.baseSnapshot = stale
    currentSnapshot = stale
    lastSafeDocument = document
  }

  private func selectedRailPath(in rows: [DiffFileRailRow]) -> RepositoryRelativePath? {
    guard let selectedFile = context.selectedFile,
      let path = RepositoryRelativePath(rawValue: selectedFile),
      rows.contains(where: { $0.path == path })
    else { return nil }
    return path
  }

  private func replacingDocument(
    _ document: DiffDocument,
    capabilities: DiffRendererCapabilities? = nil,
    fileRail: DiffFileRailSnapshot
  ) -> DiffDocument {
    DiffDocument(
      documentID: document.documentID, sourceKey: document.sourceKey,
      generation: document.generation, files: document.files, summary: document.summary,
      renderPolicy: document.renderPolicy, capabilities: capabilities ?? document.capabilities,
      fileRail: fileRail)
  }

  func replacingSnapshot(
    _ snapshot: GitWorkingTreeDiffSnapshot,
    document: DiffDocument,
    actions: [DiffOpaqueActionID: GitWorkingTreeFileAction]
  ) -> GitWorkingTreeDiffSnapshot {
    GitWorkingTreeDiffSnapshot(
      repoRoot: snapshot.repoRoot, repositoryID: snapshot.repositoryID,
      requestID: snapshot.requestID, statusIdentity: snapshot.statusIdentity,
      classification: snapshot.classification, document: document, fileActionsByID: actions)
  }
}

enum DiffPaneRuntimeError: Error {
  case unavailableRepository
}
