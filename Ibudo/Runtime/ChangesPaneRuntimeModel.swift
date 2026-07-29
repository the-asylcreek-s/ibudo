import AppKit
import Combine
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

enum ChangesPanePresentationState: Equatable {
  case loading
  case clean
  case ready
  case refreshing
  case pending
  case unavailable
  case failure
  case degraded
}

struct ChangesPaneInlineFailure: Equatable {
  let message: String
  let diagnosticCode: String
}

@MainActor
final class ChangesPaneRuntimeModel: ObservableObject {
  @Published private(set) var context: ChangesPaneContext
  @Published var presentationState: ChangesPanePresentationState = .loading
  @Published var lastSafeDocument: DiffDocument?
  @Published var inlineFailure: ChangesPaneInlineFailure?
  @Published private(set) var hostView: NSView?
  @Published var generation = 0
  @Published private(set) var statusSnapshot: GitRepositorySnapshot?

  let paneContentID: PaneContentID
  let handle: DiffRendererRuntimeHandle

  let capturedRepoRoot: String
  let capturedRepositoryID: GitRepositoryID
  let dependencies: ChangesPaneRuntimeDependencies
  private let contextDidChange: @MainActor (ChangesPaneContext) -> Void
  var currentSnapshot: GitChangesDiffSnapshot?
  var baseSnapshot: GitChangesDiffSnapshot?
  var refreshTask: Task<Void, Never>?
  var fileActivationTask: Task<Void, Never>?
  var fileActivationTaskID: UUID?
  private var pendingFileActivations: [String] = []
  var fileDiffTasks: [RepositoryRelativePath: Task<Void, Never>] = [:]
  var currentDiffRequest: GitChangesDiffRequest?
  private var mutationTasks: [GitOperationID: Task<Void, Never>] = [:]
  var pendingFileOperations: [GitOperationID: GitChangesPendingFileOperation] = [:]
  var pendingProjectionTask: Task<Void, Never>?
  var pendingFileUpdateTasks: [String: Task<Void, Never>] = [:]
  var requestID: GitRequestID?
  var presentedRequestID: GitRequestID?
  var presentedCapturedProjectionIdentity: DiffRendererIdentity?
  var presentedCapturedSourceIdentity: CapturedDiffSourceIdentity?
  var presentedCapturedAcquisitionGeneration: Int?
  private var stateObservation: DiffRendererRuntimeStateObservation?
  var hasLoaded = false
  var isClosed = false
  var isVisible = false
  var projectionRevision = 0
  private var latestSelectionRevision = 0
  private var latestFilterRevision = 0
  private var latestSourceModeRevision = 0
  private var latestVisibilityRevision = 0
  var pendingCapturedUserReadIntent: CapturedChangesUserReadIntent?
  let opaqueRepositoryID: String

  var isWorkingTreeSource: Bool {
    if case .workingTree = context.capturedSource { return true }
    return false
  }

  init(
    paneContentID: PaneContentID,
    capturedContext: ChangesPaneContext,
    handle: DiffRendererRuntimeHandle,
    initialUserReadIntent: CapturedChangesUserReadIntent? = nil,
    dependencies: ChangesPaneRuntimeDependencies,
    contextDidChange: @escaping @MainActor (ChangesPaneContext) -> Void = { _ in }
  ) {
    self.paneContentID = paneContentID
    context = capturedContext
    capturedRepoRoot = capturedContext.repoRoot
    capturedRepositoryID = capturedContext.repositoryID
    opaqueRepositoryID = ChangesPaneProjectionBuilder.opaqueRepositoryID(
      for: capturedContext.repoRoot)
    self.handle = handle
    pendingCapturedUserReadIntent = initialUserReadIntent
    self.dependencies = dependencies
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

  func applyPersistedIntent(_ updated: ChangesPaneContext) {
    guard updated.repoRoot == capturedRepoRoot,
      updated.repositoryID == capturedRepositoryID,
      updated.capturedSource.hasSameStableIdentity(as: context.capturedSource)
    else { return }
    if updated.diffMode != context.diffMode {
      selectMode(updated.diffMode)
      return
    }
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

  func activateFile(_ path: String) {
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
      let state = try? ChangesPaneFileRailState(
        isVisible: isVisible, filterText: context.fileRailState.filterText)
    else { return false }
    guard state != context.fileRailState else { return true }
    updateContext(context.replacingFileRailState(state))
    applyPaneRailState(render: synchronize)
    return true
  }

  @discardableResult
  func invokeFileAction(_ actionID: DiffOpaqueActionID) -> Bool {
    guard isWorkingTreeSource,
      let action = currentSnapshot?.fileActionsByID[actionID],
      action.repoRoot == capturedRepoRoot,
      action.paneContentID == paneContentID,
      action.documentID == lastSafeDocument?.documentID,
      action.generation == generation,
      statusSnapshot?.workingTree.changedFiles.contains(action.status) == true,
      action.isEligible,
      !action.isPending
    else { return false }

    let operationID = GitOperationID(UUID().uuidString)
    let mutationRequestID = GitRequestID(UUID().uuidString)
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
      defer { self?.mutationTasks[operationID] = nil }
      do {
        let completion = try await dependencies.mutateFile(
          action, operationID, mutationRequestID)
        if let self, !self.isClosed,
          self.pendingFileOperations.removeValue(forKey: operationID) != nil
        {
          self.recordDiagnostic(
            phase: .fileAction, result: .succeeded,
            operationFamily: action.operation.operationFamily)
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
      } catch is CancellationError {
        guard let self, !self.isClosed else { return }
        self.recordDiagnostic(
          phase: .fileAction, result: .cancelled,
          operationFamily: action.operation.operationFamily)
      } catch {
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

  @discardableResult
  func selectFile(_ path: RepositoryRelativePath, origin: DiffFileRailSelectionOrigin) -> Bool {
    guard origin == .tree || origin == .native,
      currentSnapshot?.document.fileRail?.rows.contains(where: { $0.path == path }) == true
    else { return false }
    guard context.selectedFile != path.rawValue else { return true }
    focus(path: path.rawValue, hunkID: nil, synchronize: origin == .native)
    return true
  }

  @discardableResult
  func updateFileRailFilter(_ state: DiffFileRailFilterState) -> Bool {
    guard state.origin == .tree,
      let railState = try? ChangesPaneFileRailState(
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
      guard selection.origin == .tree else { return false }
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
    case .refreshChangesPane:
      guard ownsPresentation(identity: identity), canRefresh else { return false }
      refresh()
      return true
    case .selectChangesPaneSourceMode(let intent):
      guard ownsPresentation(identity: identity) else { return false }
      guard intent.revision == 0 || intent.revision > latestSourceModeRevision else {
        return false
      }
      latestSourceModeRevision = max(latestSourceModeRevision, intent.revision)
      selectMode(intent.mode)
      return true
    case .setChangesPaneFileRailVisibility(let intent):
      guard ownsPresentation(identity: identity) else { return false }
      guard intent.revision == 0 || intent.revision > latestVisibilityRevision else {
        return false
      }
      latestVisibilityRevision = max(latestVisibilityRevision, intent.revision)
      return setFileRailVisible(intent.isVisible, synchronize: false)
    case .retryChangesPane:
      guard ownsPresentation(identity: identity), canRetry else { return false }
      retry()
      return true
    case .discardHunk, .requestCommentChip:
      return false
    }
  }

  func fileAction(_ actionID: DiffOpaqueActionID) -> GitChangesFileAction? {
    currentSnapshot?.fileActionsByID[actionID]
  }

  func isActionAvailable(_ kind: ChangesPaneActionKind) -> Bool {
    guard !isClosed else { return false }
    switch kind {
    case .refresh, .toggleFileRail:
      return true
    case .selectUnstagedMode, .selectStagedMode:
      return isWorkingTreeSource
    case .selectFile:
      return currentSnapshot?.document.fileRail?.rows.isEmpty == false
    case .stageSelectedFile:
      return selectedFileAction(.stage) != nil
    case .unstageSelectedFile:
      return selectedFileAction(.unstage) != nil
    case .previousFile, .nextFile:
      return currentSnapshot?.document.fileRail?.rows.isEmpty == false
    case .previousHunk, .nextHunk:
      return lastSafeDocument?.files.contains { $0.hunks?.isEmpty == false } == true
    }
  }

  func cancel() {
    guard !isClosed else { return }
    recordDiagnostic(phase: .cleanup, result: .cancelled)
    isClosed = true
    refreshTask?.cancel()
    refreshTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    pendingFileActivations.removeAll()
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    currentDiffRequest = nil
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
    refreshTask?.cancel()
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    fileDiffTasks.values.forEach { $0.cancel() }
    pendingProjectionTask?.cancel()
    pendingFileUpdateTasks.values.forEach { $0.cancel() }
  }

  func startRefresh(
    operationID: GitOperationID?,
    trigger: ChangesPaneRefreshTrigger,
    acceptedStatus: GitRepositorySnapshot? = nil
  ) {
    guard !isClosed else { return }
    refreshTask?.cancel()
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    currentDiffRequest = nil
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
      documentID: "changes-document:\(paneContentID.rawValue)",
      generation: refreshGeneration)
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
          throw ChangesPaneRuntimeError.unavailableRepository
        }
        let request = GitChangesDiffRequest(
          repoRoot: capturedRepoRoot,
          paneContentID: paneContentID,
          requestID: refreshRequestID,
          documentID: "changes-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          sourceMode: context.diffMode.gitChangesSourceMode,
          workingTree: status.workingTree,
          statusIdentity: GitChangesStatusIdentity(refreshRequestID.rawValue),
          pendingOperations: orderedPendingFileOperations)
        let acquiredSnapshot = try await dependencies.acquireDiff(request)
        try Task.checkCancellation()
        guard owns(snapshot: acquiredSnapshot, request: request) else { return }
        currentDiffRequest = request
        recordDiagnostic(
          phase: .parsingFallback, result: .succeeded,
          requestID: refreshRequestID,
          documentID: request.documentID,
          generation: refreshGeneration,
          diagnosticCode: acquiredSnapshot.changesPaneDiagnosticCode)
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
          inlineFailure = ChangesPaneInlineFailure(
            message: "The renderer is unavailable.", diagnosticCode: "renderer_failed")
          presentationState = pendingFileOperations.isEmpty ? .degraded : .pending
          if trigger.recordsFailureActivity { dependencies.recordAcquisitionFailure() }
          return
        }
        guard owns(snapshot: snapshot, request: request) else { return }
        presentedRequestID = refreshRequestID
        latestSelectionRevision = 0
        latestFilterRevision = 0
        latestSourceModeRevision = 0
        latestVisibilityRevision = 0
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
          documentID: "changes-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          diagnosticCode: "git_changes_diff_cancelled")
      } catch GitChangesDiffError.cancelled {
        recordDiagnostic(
          phase: .acquisition, result: .cancelled,
          requestID: refreshRequestID,
          documentID: "changes-document:\(paneContentID.rawValue)",
          generation: refreshGeneration,
          diagnosticCode: "git_changes_diff_cancelled")
      } catch GitChangesDiffError.timeout {
        handleAcquisitionFailure(
          code: "git_changes_diff_timeout", generation: refreshGeneration,
          requestID: refreshRequestID, trigger: trigger)
      } catch GitChangesDiffError.commandFailed {
        handleAcquisitionFailure(
          code: "git_changes_diff_command_failed", generation: refreshGeneration,
          requestID: refreshRequestID, trigger: trigger)
      } catch ChangesPaneRuntimeError.unavailableRepository {
        handleUnavailableRepository(
          generation: refreshGeneration, requestID: refreshRequestID, trigger: trigger)
      } catch let error as GitContractError
        where error.code == .pathMissing || error.code == .notARepository
      {
        handleUnavailableRepository(
          generation: refreshGeneration, requestID: refreshRequestID, trigger: trigger)
      } catch {
        handleAcquisitionFailure(
          code: "git_changes_refresh_failed", generation: refreshGeneration,
          requestID: refreshRequestID, trigger: trigger)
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
    trigger: ChangesPaneRefreshTrigger
  ) {
    guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
    inlineFailure = ChangesPaneInlineFailure(
      message: "Changes could not be refreshed.", diagnosticCode: code)
    presentationState = pendingFileOperations.isEmpty ? .failure : .pending
    publishProjection()
    if trigger.recordsFailureActivity { dependencies.recordAcquisitionFailure() }
    recordDiagnostic(
      phase: .acquisition, result: .failed,
      requestID: refreshRequestID,
      documentID: "changes-document:\(paneContentID.rawValue)",
      generation: refreshGeneration,
      diagnosticCode: code)
  }

  private func handleUnavailableRepository(
    generation refreshGeneration: Int,
    requestID refreshRequestID: GitRequestID,
    trigger: ChangesPaneRefreshTrigger
  ) {
    guard owns(generation: refreshGeneration, requestID: refreshRequestID) else { return }
    inlineFailure = ChangesPaneInlineFailure(
      message: "The captured repository is unavailable.",
      diagnosticCode: "git_changes_repository_unavailable")
    presentationState = pendingFileOperations.isEmpty ? .unavailable : .pending
    publishProjection()
    if trigger.recordsFailureActivity { dependencies.recordAcquisitionFailure() }
    recordDiagnostic(
      phase: .acquisition, result: .failed,
      requestID: refreshRequestID,
      documentID: "changes-document:\(paneContentID.rawValue)",
      generation: refreshGeneration,
      diagnosticCode: "git_changes_repository_unavailable")
  }

  func recordDiagnostic(
    phase: ChangesPaneRuntimeDiagnosticPhase,
    result: ChangesPaneRuntimeDiagnosticResult,
    requestID: GitRequestID? = nil,
    documentID: String? = nil,
    generation: Int? = nil,
    operationFamily: GitOperationFamily? = nil,
    diagnosticCode: String? = nil
  ) {
    dependencies.recordDiagnostic(
      ChangesPaneRuntimeDiagnostic(
        phase: phase,
        result: result,
        paneID: paneContentID,
        repoRoot: capturedRepoRoot,
        sourceMode: context.diffMode,
        requestID: requestID ?? self.requestID,
        documentID: documentID ?? lastSafeDocument?.documentID,
        generation: generation ?? self.generation,
        operationFamily: operationFamily,
        diagnosticCode: diagnosticCode))
  }

  private func selectedFileAction(
    _ operation: GitChangesFileActionOperation
  ) -> GitChangesFileAction? {
    guard let selectedFile = context.selectedFile else { return nil }
    return currentSnapshot?.fileActionsByID.values.first {
      $0.operation == operation && $0.path.rawValue == selectedFile
        && $0.isEligible && !$0.isPending
    }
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
    _ context: ChangesPaneContext,
    focusing fileID: String,
    hunkID: String?
  ) -> ChangesPaneContext {
    var values = context.rendererRestoreState.values
    values["focused_file"] = fileID
    values["focused_hunk"] = hunkID
    values.removeValue(forKey: "focused_line")
    return context.replacingRendererRestoreState(
      ChangesPaneRendererRestoreState(values: values))
  }

  private func copiedText(in selection: DiffSelectionAnchor) -> String? {
    guard let document = lastSafeDocument else { return nil }
    let lines = document.files.flatMap { file in
      (file.hunks ?? []).flatMap { hunk in
        hunk.lines.map { (fileID: file.fileID, line: $0) }
      }
    }
    guard
      let start = lines.firstIndex(where: {
        $0.fileID == selection.start.fileID && $0.line.lineID == selection.start.lineID
      }),
      let end = lines.firstIndex(where: {
        $0.fileID == selection.end.fileID && $0.line.lineID == selection.end.lineID
      }), end >= start,
      anchor(selection.start, isValidFor: lines[start].line),
      anchor(selection.end, isValidFor: lines[end].line),
      selection.start.offset <= lines[start].line.content.utf16.count,
      selection.end.offset <= lines[end].line.content.utf16.count,
      start != end || selection.start.offset <= selection.end.offset
    else { return nil }
    return lines[start...end].enumerated().map { index, item in
      let lower = index == 0 ? selection.start.offset : 0
      let upper = index == end - start ? selection.end.offset : item.line.content.utf16.count
      let units = Array(item.line.content.utf16)
      return String(decoding: units[lower..<upper], as: UTF16.self)
    }.joined(separator: "\n")
  }

  private func anchor(_ anchor: DiffLineAnchor, isValidFor line: DiffLine) -> Bool {
    guard anchor.offset >= 0 else { return false }
    switch anchor.side {
    case .old: return line.oldLineNumber != nil
    case .new: return line.newLineNumber != nil
    }
  }

  private func owns(
    snapshot: GitChangesDiffSnapshot,
    request: GitChangesDiffRequest
  ) -> Bool {
    owns(generation: request.generation, requestID: request.requestID)
      && snapshot.repoRoot == capturedRepoRoot
      && snapshot.sourceMode == request.sourceMode
      && snapshot.requestID == request.requestID
      && snapshot.document.documentID == request.documentID
      && snapshot.document.generation == request.generation
  }

  private func accept(snapshot: GitChangesDiffSnapshot, status: GitRepositorySnapshot) {
    let oldPaths = lastSafeDocument?.fileRail?.rows.map(\.path.rawValue) ?? []
    let newPaths = snapshot.document.fileRail?.rows.map(\.path.rawValue) ?? []
    reconcileSelection(oldPaths: oldPaths, newPaths: newPaths)
    baseSnapshot = snapshot
    statusSnapshot = status
    hostView = handle.hostView
    projectPendingFileOperations(render: !pendingFileOperations.isEmpty)
    if pendingFileOperations.isEmpty {
      presentationState = newPaths.isEmpty ? .clean : .ready
      publishProjection()
    }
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

  func updateContext(_ context: ChangesPaneContext) {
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
    let taskID = UUID()
    fileActivationTaskID = taskID
    fileActivationTask = Task { @MainActor [weak self] in
      guard let self else { return }
      try? await handle.activateFile(fileID)
      guard fileActivationTaskID == taskID else { return }
      fileActivationTask = nil
      fileActivationTaskID = nil
      if pendingFileActivations.first == path { pendingFileActivations.removeFirst() }
      deliverPendingFileActivation()
    }
  }

  func restoreHints(for document: DiffDocument) -> DiffRestoreHints? {
    DiffRestoreHintValidator.hints(from: context.rendererRestoreState, in: document)
  }

  var orderedPendingFileOperations: [GitChangesPendingFileOperation] {
    pendingFileOperations.values.sorted { $0.operationID.rawValue < $1.operationID.rawValue }
  }

  func projectPendingFileOperations(render: Bool) {
    guard let baseSnapshot,
      let rail = baseSnapshot.document.fileRail
    else { return }
    let pending = orderedPendingFileOperations
    var pendingByPath: [RepositoryRelativePath: GitChangesPendingFileOperation] = [:]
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
      return GitChangesFileAction(
        actionID: action.actionID,
        operation: action.operation,
        repoRoot: action.repoRoot,
        paneContentID: action.paneContentID,
        documentID: action.documentID,
        generation: action.generation,
        path: action.path,
        relatedPaths: action.relatedPaths,
        status: action.status,
        pendingOperationID: operation?.operationID,
        isPending: operation != nil,
        isEligible: action.isEligible && operation == nil)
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
    currentSnapshot = GitChangesDiffSnapshot(
      repoRoot: baseSnapshot.repoRoot,
      sourceMode: baseSnapshot.sourceMode,
      requestID: baseSnapshot.requestID,
      statusIdentity: baseSnapshot.statusIdentity,
      classification: baseSnapshot.classification,
      document: document,
      fileActionsByID: actions)
    lastSafeDocument = document
    if !pending.isEmpty { presentationState = .pending }
    guard render, presentedRequestID != nil else { return }
    pendingProjectionTask?.cancel()
    pendingProjectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      try? await handle.updateChangesPane(projectedDocument(document, includeFileRail: true))
    }
  }

  private func applyPaneRailState(render: Bool) {
    guard let baseSnapshot else { return }
    self.baseSnapshot = applyingPaneRailState(to: baseSnapshot)
    projectPendingFileOperations(render: render)
  }

  func applyingPaneRailState(to snapshot: GitChangesDiffSnapshot) -> GitChangesDiffSnapshot {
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
      commentChip: retainedSnapshot.document.capabilities.commentChip)
    let document = replacingDocument(
      retainedSnapshot.document, capabilities: capabilities, fileRail: staleRail)
    let actions = retainedSnapshot.fileActionsByID.mapValues { action in
      GitChangesFileAction(
        actionID: action.actionID, operation: action.operation, repoRoot: action.repoRoot,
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
    _ snapshot: GitChangesDiffSnapshot,
    document: DiffDocument,
    actions: [DiffOpaqueActionID: GitChangesFileAction]
  ) -> GitChangesDiffSnapshot {
    GitChangesDiffSnapshot(
      repoRoot: snapshot.repoRoot, sourceMode: snapshot.sourceMode,
      requestID: snapshot.requestID, statusIdentity: snapshot.statusIdentity,
      classification: snapshot.classification, document: document, fileActionsByID: actions)
  }
}

private enum ChangesPaneRuntimeError: Error {
  case unavailableRepository
}
