import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class ChangesPaneRuntimeHarness {
  let sessionFactory = ChangesPaneRuntimeSessionFactory()
  private(set) var refreshedRepoRoots: [String] = []
  private(set) var acquiredModes: [GitChangesDiffSourceMode] = []
  private(set) var mutatedRepoRoots: [String] = []
  private(set) var acquisitionRequests: [GitChangesDiffRequest] = []
  let capturedAcquisitionProbe = CapturedDiffAcquisitionProbe()
  var capturedAcquisitionRequests: [GitCapturedDiffRequest] { capturedAcquisitionProbe.requests }
  private(set) var fileAcquisitionRequests: [(GitChangesDiffRequest, RepositoryRelativePath)] = []
  private(set) var copiedText: [String] = []
  var mutationCompletion = GitOperationCompletion(refreshDomains: [.status])
  private(set) var fileActionFailureCount = 0
  private(set) var acquisitionFailureCount = 0
  private(set) var diagnostics: [ChangesPaneRuntimeDiagnostic] = []
  private(set) var capturedReadOutcomes: [CapturedChangesUserReadOutcome] = []
  private(set) var mutationOperationIDs: [GitOperationID] = []
  private(set) var submittedRefreshEffects: [GitRepositoryRefreshEffect] = []
  private(set) var sharedMutationPreparationCount = 0
  private var nextRefreshError: GitContractError?
  private(set) var acquisitionContinuations: [CheckedContinuation<GitChangesDiffSnapshot, any Error>?] =
    []
  private(set) var fileAcquisitionContinuations: [CheckedContinuation<DiffFile, any Error>?] = []
  private var mutationContinuations: [CheckedContinuation<Void, any Error>?] = []
  private(set) var sharedRefreshRuntime: ChangesPaneSharedRefreshRuntimeProbe?

  func makeModel(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    selectedFile: String? = nil,
    stagedPaths: Set<String> = [],
    capturedSource: CapturedDiffSource = .workingTree(.workingTree),
    initialUserReadIntent: CapturedChangesUserReadIntent? = nil,
    sharedRefresh: Bool = false, isExecutionStarting: @escaping @MainActor @Sendable (ChangesPaneContext) -> Bool = { _ in false },
    validateCapturedContext: @escaping ChangesPaneRuntimeDependencies.CapturedContextValidation = {
      _ in true
    },
    resolveCurrentStashEntry:
      @escaping ChangesPaneRuntimeDependencies.CurrentStashEntryResolution = { _, objectID, _ in
        GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "captured")
      },
    submitSharedRefresh: ChangesPaneRuntimeDependencies.SubmitSharedRefresh? = nil, statusRefresh: ChangesPaneRuntimeDependencies.StatusRefresh? = nil
  ) -> ChangesPaneRuntimeModel {
    let handle = DiffRendererRuntimeHandle(
      paneID: "changes-pane", sessionFactory: sessionFactory)
    let context = ChangesPaneContext(
      repoRoot: repoRoot,
      repositoryID: repositoryID,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      selectedFile: selectedFile,
      capturedSource: capturedSource)
    let bridge: ChangesPaneSharedRefreshBridge?
    if sharedRefresh {
      let runtime = ChangesPaneSharedRefreshRuntimeProbe(
        prepareForMutation: { [weak self] in
          self?.sharedMutationPreparationCount += 1
        }
      )
      let value = ChangesPaneSharedRefreshBridge()
      value.bind(runtime)
      sharedRefreshRuntime = runtime
      bridge = value
    } else {
      bridge = nil
    }
    return ChangesPaneRuntimeModel(
      paneContentID: "changes-pane",
      capturedContext: context,
      handle: handle,
      initialUserReadIntent: initialUserReadIntent,
      dependencies: ChangesPaneRuntimeDependencies(isExecutionStarting: isExecutionStarting,
        refreshStatus: statusRefresh ?? { [weak self] repoRoot, _ in
          await MainActor.run { self?.refreshedRepoRoots.append(repoRoot) }
          let error = await MainActor.run { self?.takeNextRefreshError() }
          if let error { throw error }
          return Self.repositorySnapshot(repoRoot: repoRoot, stagedPaths: stagedPaths)
        },
        acquireDiff: { [weak self] request in
          await MainActor.run {
            self?.acquiredModes.append(request.sourceMode)
            self?.acquisitionRequests.append(request)
          }
          return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in
              self?.acquisitionContinuations.append(continuation)
            }
          }
        },
        acquireCapturedDiff: capturedAcquisitionProbe.acquire,
        validateCapturedContext: validateCapturedContext,
        resolveCurrentStashEntry: resolveCurrentStashEntry,
        acquireFileDiff: { [weak self] request, path in
          await MainActor.run { self?.fileAcquisitionRequests.append((request, path)) }
          return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in
              self?.fileAcquisitionContinuations.append(continuation)
            }
          }
        },
        mutateFile: { [weak self] action, operationID, _ in
          await MainActor.run {
            self?.mutatedRepoRoots.append(action.repoRoot)
            self?.mutationOperationIDs.append(operationID)
          }
          try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in self?.mutationContinuations.append(continuation) }
          }
          return await MainActor.run { self?.mutationCompletion ?? GitOperationCompletion(refreshDomains: [.status]) }
        },
        sharedRefreshBridge: bridge,
        submitSharedRefresh: { [weak self] repositoryID, effect, receipts in
          self?.submittedRefreshEffects.append(effect)
          await submitSharedRefresh?(repositoryID, effect, receipts)
        },
        copyText: { [weak self] text in
          Task { @MainActor in self?.copiedText.append(text) }
          return true
        },
        recordFileActionFailure: { [weak self] in
          Task { @MainActor in self?.fileActionFailureCount += 1 }
        },
        recordAcquisitionFailure: { [weak self] in
          Task { @MainActor in self?.acquisitionFailureCount += 1 }
        },
        recordCapturedUserRead: { [weak self] outcome in
          Task { @MainActor in self?.capturedReadOutcomes.append(outcome) }
        },
        recordDiagnostic: { [weak self] diagnostic in
          Task { @MainActor in self?.diagnostics.append(diagnostic) }
        }
      ))
  }

  func failNextRefresh(with error: GitContractError) {
    nextRefreshError = error
  }

  private func takeNextRefreshError() -> GitContractError? {
    defer { nextRefreshError = nil }
    return nextRefreshError
  }

  func snapshot(
    generation: Int,
    paths: [String],
    includeStageAction: Bool = false,
    includeUnstageAction: Bool = false,
    stagedState: DiffFileRailStagedState = .unstaged,
    lane: DiffLaneIdentity? = nil,
    classification: GitChangesDiffSnapshotClassification = .complete,
    loadState: DiffFileLoadState? = nil
  ) -> GitChangesDiffSnapshot {
    let request = acquisitionRequests.last { $0.generation == generation }!
    let rows = paths.enumerated().map { index, value in
      let stageActionID =
        includeStageAction
        ? try! DiffOpaqueActionID("stage-\(generation)-\(index)") : nil
      let unstageActionID =
        includeUnstageAction
        ? try! DiffOpaqueActionID("unstage-\(generation)-\(index)") : nil
      let requestPending =
        acquisitionRequests.last { $0.generation == generation }?
        .pendingOperations.contains { $0.paths.contains(RepositoryRelativePath(rawValue: value)!) }
        ?? false
      return try! DiffFileRailRow(
        rowID: "row-\(generation)-\(index)",
        path: RepositoryRelativePath(rawValue: value)!,
        status: Self.diffStatus(for: value),
        stagedState: stagedState,
        additions: 1,
        deletions: 0,
        isConflicted: false,
        isPending: requestPending,
        contentState: .current,
        stageActionID: stageActionID,
        unstageActionID: unstageActionID)
    }
    let files = paths.enumerated().map { index, path in
      DiffFile(
        fileID: "file-\(generation)-\(index)", displayPath: path, oldDisplayPath: nil,
        status: Self.diffStatus(for: path), stats: DiffStats(additions: 1, deletions: 0),
        language: "swift",
        isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
        hunks: loadState == nil
          ? [
            DiffHunk(
              hunkID: "hunk-\(generation)-\(index)", header: "@@ -1 +1 @@",
              oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: 1),
              lines: [
                DiffLine(
                  lineID: "line-\(generation)-\(index)", kind: .addition, oldLineNumber: nil,
                  newLineNumber: 1, content: "line \(index)")
              ])
          ] : nil, fallback: nil, lane: lane, loadState: loadState)
    }
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-changes",
      generation: generation,
      files: files,
      summary: DiffDocumentSummary(filesChanged: paths.count, additions: paths.count, deletions: 0),
      renderPolicy: GitChangesDiffService.defaultRenderPolicy,
      capabilities: .disabled,
      fileRail: try! DiffFileRailSnapshot(rows: rows))
    var actions: [DiffOpaqueActionID: GitChangesFileAction] = [:]
    for row in rows {
      guard let actionID = row.stageActionID ?? row.unstageActionID else { continue }
      let operation: GitChangesFileActionOperation =
        row.stageActionID == actionID ? .stage : .unstage
      actions[actionID] = GitChangesFileAction(
        actionID: actionID,
        operation: operation,
        repoRoot: request.repoRoot,
        paneContentID: "changes-pane",
        documentID: document.documentID,
        generation: generation,
        path: row.path,
        relatedPaths: [row.path],
        status: Self.gitStatus(for: row.path.rawValue, stagedState: stagedState),
        pendingOperationID: acquisitionRequests.last { $0.generation == generation }?
          .pendingOperations.first { $0.paths.contains(row.path) }?.operationID,
        isPending: row.isPending,
        isEligible: !row.isPending)
    }
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot,
      repositoryID: request.repositoryID,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: GitChangesStatusIdentity("status-\(generation)"),
      classification: classification,
      document: document,
      fileActionsByID: actions)
  }

  func identity(generation: Int) -> DiffRendererIdentity {
    let request = acquisitionRequests.last { $0.generation == generation }!
    return DiffRendererIdentity(
      requestID: request.requestID.rawValue,
      paneID: request.paneContentID.rawValue,
      documentID: request.documentID,
      generation: request.generation)
  }

  func fallbackSnapshot(
    generation: Int,
    paths: [String],
    fallbackReason: String = "Aggregate fallback"
  ) -> GitChangesDiffSnapshot {
    let snapshot = snapshot(generation: generation, paths: paths)
    let document = DiffDocument(
      documentID: snapshot.document.documentID,
      sourceKey: snapshot.document.sourceKey,
      generation: snapshot.document.generation,
      files: [
        DiffFile(
          fileID: "fallback-\(generation)", displayPath: "Fallback", oldDisplayPath: nil,
          status: .unknown, stats: DiffStats(additions: 0, deletions: 0), language: nil,
          isBinary: false, isGenerated: false, sizeClass: .unrenderable,
          sizeReasons: [], hunks: nil,
          fallback: .metadataOnly(reason: fallbackReason))
      ],
      summary: snapshot.document.summary,
      renderPolicy: snapshot.document.renderPolicy,
      capabilities: snapshot.document.capabilities,
      fileRail: snapshot.document.fileRail)
    return GitChangesDiffSnapshot(
      repoRoot: snapshot.repoRoot, sourceMode: snapshot.sourceMode,
      requestID: snapshot.requestID, statusIdentity: snapshot.statusIdentity,
      classification: snapshot.classification, document: document,
      fileActionsByID: snapshot.fileActionsByID)
  }

  func waitForAcquisitionCount(_ count: Int) async {
    while acquisitionContinuations.count < count { await Task.yield() }
  }

  func completeNext(with snapshot: GitChangesDiffSnapshot) {
    guard let index = acquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    complete(at: index, with: snapshot)
  }

  func complete(at index: Int, with snapshot: GitChangesDiffSnapshot) {
    acquisitionContinuations[index]?.resume(returning: snapshot)
    acquisitionContinuations[index] = nil
  }

  func waitForFileAcquisitionCount(_ count: Int) async {
    while fileAcquisitionContinuations.count < count { await Task.yield() }
  }

  func completeNextFile(with result: Result<DiffFile, any Error>) {
    guard let index = fileAcquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    fileAcquisitionContinuations[index]?.resume(with: result)
    fileAcquisitionContinuations[index] = nil
  }

  func failNext(with error: Error = GitChangesDiffError.commandFailed) {
    guard let index = acquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    acquisitionContinuations[index]?.resume(throwing: error)
    acquisitionContinuations[index] = nil
  }

  func completeMutation(at index: Int = 0) {
    mutationContinuations[index]?.resume(returning: ())
    mutationContinuations[index] = nil
  }

  func failMutation(at index: Int = 0, error: Error = GitChangesDiffError.commandFailed) {
    mutationContinuations[index]?.resume(throwing: error)
    mutationContinuations[index] = nil
  }

  func cancelAll() {
    for index in acquisitionContinuations.indices {
      acquisitionContinuations[index]?.resume(throwing: CancellationError())
      acquisitionContinuations[index] = nil
    }
    for index in fileAcquisitionContinuations.indices {
      fileAcquisitionContinuations[index]?.resume(throwing: CancellationError())
      fileAcquisitionContinuations[index] = nil
    }
    capturedAcquisitionProbe.cancelAll()
    for index in mutationContinuations.indices {
      mutationContinuations[index]?.resume(throwing: CancellationError())
      mutationContinuations[index] = nil
    }
  }

  func waitForMutation() async {
    await waitForMutationCount(1)
  }

  func waitForMutationCount(_ count: Int) async {
    while mutationContinuations.count < count { await Task.yield() }
  }

  nonisolated private static func repositorySnapshot(
    repoRoot: String,
    stagedPaths: Set<String>
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "repo",
      workingTree: GitWorkingTreeSnapshot(
        changedFiles: [
          GitChangedFile(
            path: "One.swift", status: .modified,
            stagedState: stagedPaths.contains("One.swift") ? .modified : .none,
            unstagedState: stagedPaths.contains("One.swift") ? .none : .modified),
          GitChangedFile(path: "Two.swift", status: .untracked, unstagedState: .untracked),
        ]),
      availability: GitRepositoryAvailability(state: .available))
  }

  func statusSnapshot(repoRoot: String) -> GitRepositorySnapshot {
    Self.repositorySnapshot(repoRoot: repoRoot, stagedPaths: [])
  }

  nonisolated private static func diffStatus(for path: String) -> DiffFileStatus {
    path == "Two.swift" ? .added : .modified
  }

  nonisolated private static func gitStatus(
    for path: String,
    stagedState: DiffFileRailStagedState
  ) -> GitChangedFile {
    if path == "Two.swift" {
      return GitChangedFile(path: path, status: .untracked, unstagedState: .untracked)
    }
    return GitChangedFile(
      path: path,
      status: .modified,
      stagedState: stagedState == .staged ? .modified : .none,
      unstagedState: stagedState == .staged ? .none : .modified)
  }
}

@MainActor
extension ChangesPaneRuntimeHarness {
  func completeNextFile(with file: DiffFile) {
    completeNextFile(with: .success(file))
  }

  func waitUntil(
    _ description: String = "Changes pane condition",
    timeout: Duration = .seconds(2),
    file: StaticString = #filePath,
    line: UInt = #line,
    _ predicate: @escaping @MainActor () -> Bool
  ) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !predicate() {
      guard clock.now < deadline else {
        XCTFail("Timed out waiting for \(description)", file: file, line: line)
        return
      }
      await Task.yield()
    }
  }
}
