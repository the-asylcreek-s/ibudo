import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import Observation

typealias GitFocusedRepoRuntimeActivityRecorder =
  @MainActor @Sendable (ActivityEventDraft) -> Void

struct GitFocusedRepoInlineFailure: Sendable, Equatable {
  let actionID: ActionID
  let diagnosticCode: String
  let message: String
  let recovery: String
}

extension GitFocusedRepoState {
  var resolvedContext: GitFocusedRepoContext? {
    switch self {
    case .resolved(let context):
      context
    case .refreshFailed(let context, _):
      context
    case .unavailable, .resolving:
      nil
    }
  }
}

typealias GitFocusedRepoRuntimeFileMutation =
  @Sendable (GitFocusedRepoRuntimeFileMutationRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeFileBatchMutation =
  @Sendable (GitFocusedRepoRuntimeFileBatchMutationRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeBulkMutation =
  @Sendable (GitFocusedRepoRuntimeBulkMutationRequest) async throws -> GitOperationCompletion
typealias GitFocusedRepoRuntimeCommitMutation =
  @Sendable (GitFocusedRepoRuntimeCommitRequest) async throws -> GitOperationCompletion

struct GitFocusedRepoRuntimeFileMutationRequest: Sendable, Equatable {
  let repoRoot: String
  let file: GitChangedFile
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoRuntimeFileBatchMutationRequest: Sendable, Equatable {
  let repoRoot: String
  let files: [GitChangedFile]
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoRuntimeBulkMutationRequest: Sendable, Equatable {
  let repoRoot: String
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoRuntimeCommitRequest: Sendable, Equatable {
  var amend: Bool = false
  var expectedHead: GitObjectID? = nil
  var expectedBranch: String? = nil
  let repoRoot: String
  let message: String
  let operationID: GitOperationID
  let requestID: GitRequestID
}

enum GitFocusedRepoRowOperation: String, Sendable, Codable, Equatable {
  case stage
  case unstage
}

enum GitFocusedRepoMutationPreparation {
  case started(GitFocusedRepoMutation)
  case refused(ActionUnavailable)
}

enum GitFocusedRepoMutationExecution {
  case succeeded(GitOperationCompletion)
  case failed(GitContractError)
}

enum GitFocusedRepoMutation {
  case file(GitFocusedRepoFileMutation)
  case fileBatch(GitFocusedRepoFileBatchMutation)
  case bulk(GitFocusedRepoBulkMutation)
  case commit(GitFocusedRepoCommitMutation)
  case revert(GitFocusedRepoRevertMutation)
  case hunk(GitFocusedRepoHunkMutation)

  var actionID: ActionID {
    switch self {
    case .file(let mutation):
      mutation.operation == .stage ? "git.stage_file" : "git.unstage_file"
    case .fileBatch(let mutation):
      mutation.operation == .stage ? "git.stage_folder" : "git.unstage_folder"
    case .bulk(let mutation):
      mutation.operation == .stage ? "git.stage_all" : "git.unstage_all"
    case .revert(let mutation): mutation.files.count == 1 ? "git.revert_file" : "git.revert_all"
    case .hunk(let mutation): mutation.file.lane == .staged ? "git.unstage_hunk" : "git.stage_hunk"
    case .commit(let mutation):
      mutation.amend ? "git.amend" : "git.commit"
    }
  }

  var operationID: GitOperationID {
    switch self {
    case .file(let mutation): mutation.operationID
    case .fileBatch(let mutation): mutation.operationID
    case .bulk(let mutation): mutation.operationID
    case .revert(let mutation): mutation.operationID
    case .hunk(let mutation): mutation.operationID
    case .commit(let mutation): mutation.operationID
    }
  }

  var operationFamily: GitOperationFamily {
    switch self {
    case .file(let mutation): mutation.operation == .stage ? .stage : .unstage
    case .fileBatch(let mutation): mutation.operation == .stage ? .stage : .unstage
    case .bulk(let mutation): mutation.operation == .stage ? .stage : .unstage
    case .revert: .discard
    case .hunk(let mutation): mutation.file.lane == .staged ? .unstage : .stage
    case .commit: .commit
    }
  }

  var context: GitFocusedRepoContext {
    switch self {
    case .file(let mutation): mutation.context
    case .fileBatch(let mutation): mutation.context
    case .bulk(let mutation): mutation.context
    case .revert(let mutation): mutation.context
    case .hunk(let mutation): mutation.context
    case .commit(let mutation): mutation.context
    }
  }

  var rowPath: String? {
    switch self {
    case .file(let mutation): mutation.row.path
    case .fileBatch(let mutation): mutation.folderPath
    case .revert(let mutation): mutation.files.count == 1 ? mutation.files.first?.path : nil
    case .hunk(let mutation): mutation.file.displayPath
    case .bulk, .commit: nil
    }
  }

  var name: String {
    switch self {
    case .file(let mutation): mutation.operation == .stage ? "Stage" : "Unstage"
    case .fileBatch(let mutation): mutation.operation == .stage ? "Stage folder" : "Unstage folder"
    case .bulk(let mutation): mutation.operation == .stage ? "Stage all" : "Unstage all"
    case .revert: "Revert"
    case .hunk(let mutation): mutation.file.lane == .staged ? "Unstage hunk" : "Stage hunk"
    case .commit(let mutation): mutation.amend ? "Amend" : "Commit"
    }
  }

  var failureMessage: String {
    switch self {
    case .file, .fileBatch: "\(name) failed. Retry after refreshing Git status."
    case .bulk: "\(name) failed. Refresh Git status and retry."
    case .revert: "\(name) failed. Refresh Git status before retrying."
    case .hunk(let mutation):
      "Could not \(mutation.file.lane == .staged ? "unstage" : "stage") the hunk. Refresh the diff before retrying."
    case .commit: "\(name) failed. Fix the reported issue and retry."
    }
  }

  var refreshesHistoryWhenSelected: Bool {
    isCommit
  }

  var requiresFullContextIdentity: Bool {
    switch self {
    case .file, .fileBatch, .bulk, .revert, .hunk:
      true
    case .commit(let mutation):
      mutation.amend
    }
  }

  var requiresPreExecutionContextCheck: Bool {
    switch self {
    case .file, .fileBatch, .revert, .hunk: true
    case .bulk: false
    case .commit(let mutation): mutation.amend
    }
  }

  private var isCommit: Bool {
    guard case .commit = self else {
      return false
    }
    return true
  }
}

struct GitFocusedRepoFileMutation {
  let context: GitFocusedRepoContext
  let row: GitChangedFile
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoFileBatchMutation {
  let context: GitFocusedRepoContext
  let folderPath: String
  let rows: [GitChangedFile]
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoBulkMutation {
  let context: GitFocusedRepoContext
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let requestID: GitRequestID
}

struct GitFocusedRepoCommitMutation {
  var amend: Bool = false
  var expectedHead: GitObjectID? = nil
  var expectedBranch: String? = nil
  var submittedDraft: String? = nil
  let context: GitFocusedRepoContext
  let message: String
  let operationID: GitOperationID
  let requestID: GitRequestID
}

private struct GitFocusedRepoPendingRowOperation {
  let operation: GitFocusedRepoRowOperation
  let operationID: GitOperationID
  let contextGeneration: Int
}

private struct GitFocusedRepoPendingCommitOperation {
  let operationID: GitOperationID
  let contextGeneration: Int
}

private struct GitFocusedRepoPendingBulkOperation {
  let operationID: GitOperationID
  let contextGeneration: Int
}

@MainActor
@Observable
final class GitFocusedRepoMutationCoordinator {
  private let stageFile: GitFocusedRepoRuntimeFileMutation
  private let unstageFile: GitFocusedRepoRuntimeFileMutation
  private let stageFiles: GitFocusedRepoRuntimeFileBatchMutation
  private let unstageFiles: GitFocusedRepoRuntimeFileBatchMutation
  private let stageAll: GitFocusedRepoRuntimeBulkMutation
  private let unstageAll: GitFocusedRepoRuntimeBulkMutation
  private let commit: GitFocusedRepoRuntimeCommitMutation
  private var pendingRows: [String: GitFocusedRepoPendingRowOperation] = [:]
  private var pendingCommit: GitFocusedRepoPendingCommitOperation?
  private var pendingBulk: GitFocusedRepoPendingBulkOperation?
  private var pendingStashOperationID: GitOperationID?

  init(
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    unstageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    stageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    unstageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    stageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    unstageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    commit: @escaping GitFocusedRepoRuntimeCommitMutation
  ) {
    self.stageFile = stageFile
    self.unstageFile = unstageFile
    self.stageFiles = stageFiles
    self.unstageFiles = unstageFiles
    self.stageAll = stageAll
    self.unstageAll = unstageAll
    self.commit = commit
  }

  var pendingRowOperations: [String: GitFocusedRepoRowOperation] {
    pendingRows.mapValues(\.operation)
  }

  var isStashMutationPending: Bool {
    pendingStashOperationID != nil
  }

  func beginStashMutation(_ operationID: GitOperationID) -> Bool {
    guard pendingStashOperationID == nil else { return false }
    pendingStashOperationID = operationID
    return true
  }

  func finishStashMutation(_ operationID: GitOperationID) {
    guard pendingStashOperationID == operationID else { return }
    pendingStashOperationID = nil
  }

  var isBulkOperationPending: Bool {
    pendingBulk != nil
  }

  var isCommitPending: Bool { pendingCommit != nil }

  func reset() {
    pendingRows = [:]
    pendingCommit = nil
    pendingBulk = nil
    pendingStashOperationID = nil
  }

  func prepareFile(
    context: GitFocusedRepoContext?,
    path: String,
    operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoMutationPreparation {
    guard let context, let files = context.snapshot?.workingTree.changedFiles else {
      return .refused(staleFileSelection())
    }
    guard pendingBulk == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    let matches = files.filter { $0.path == path }
    guard matches.count == 1, let row = matches.first else {
      return .refused(staleFileSelection())
    }
    guard pendingRows[row.path] == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    guard rowAllows(operation, row: row) else {
      return .refused(fileSelectionFailure(row: row, operation: operation))
    }
    let operationID = GitOperationID(UUID().uuidString)
    let mutation = GitFocusedRepoFileMutation(
      context: context,
      row: row,
      operation: operation,
      operationID: operationID,
      requestID: GitRequestID(operationID.rawValue)
    )
    pendingRows[row.path] = GitFocusedRepoPendingRowOperation(
      operation: operation,
      operationID: operationID,
      contextGeneration: context.contextGeneration
    )
    return .started(.file(mutation))
  }

  func prepareFolder(
    context: GitFocusedRepoContext?,
    path: String,
    sectionID: String,
    operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoMutationPreparation {
    guard let context, let files = context.snapshot?.workingTree.changedFiles else {
      return .refused(staleFileSelection())
    }
    guard pendingBulk == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    let prefix = path + "/"
    let rows = files.filter {
      $0.path.hasPrefix(prefix)
        && rowBelongsToSection($0, sectionID: sectionID)
        && rowAllows(operation, row: $0)
        && !$0.hasConflictState
    }
    guard !rows.isEmpty else {
      return .refused(staleFileSelection())
    }
    guard rows.allSatisfy({ pendingRows[$0.path] == nil }) else {
      return .refused(rowMutationAlreadyPending())
    }
    let operationID = GitOperationID(UUID().uuidString)
    let mutation = GitFocusedRepoFileBatchMutation(
      context: context,
      folderPath: path,
      rows: rows,
      operation: operation,
      operationID: operationID,
      requestID: GitRequestID(operationID.rawValue)
    )
    for row in rows {
      pendingRows[row.path] = GitFocusedRepoPendingRowOperation(
        operation: operation,
        operationID: operationID,
        contextGeneration: context.contextGeneration
      )
    }
    return .started(.fileBatch(mutation))
  }

  func prepareBulk(
    context: GitFocusedRepoContext?,
    operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoMutationPreparation {
    guard let context, let workingTree = context.snapshot?.workingTree else {
      return .refused(GitActionHandlers.missingResolvedRepo())
    }
    guard pendingRows.isEmpty, pendingCommit == nil, pendingBulk == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    switch operation {
    case .stage:
      guard workingTree.hasUnstagedChanges else {
        return .refused(GitActionHandlers.missingUnstagedChanges())
      }
    case .unstage:
      guard workingTree.hasStagedChanges else {
        return .refused(GitActionHandlers.missingStagedChangesToUnstage())
      }
    }
    let operationID = GitOperationID(UUID().uuidString)
    let mutation = GitFocusedRepoBulkMutation(
      context: context,
      operation: operation,
      operationID: operationID,
      requestID: GitRequestID(operationID.rawValue)
    )
    pendingBulk = GitFocusedRepoPendingBulkOperation(
      operationID: operationID,
      contextGeneration: context.contextGeneration
    )
    return .started(.bulk(mutation))
  }

  func prepareHunk(context: GitFocusedRepoContext?, file: DiffFile, hunk: DiffHunk, anchorLine: DiffLine? = nil) -> GitFocusedRepoMutationPreparation {
    guard let context, let row = context.snapshot?.workingTree.changedFiles.first(where: { $0.path == file.displayPath }),
      !row.hasConflictState, row.status != .untracked,
      file.lane == .staged || file.lane == .unstaged,
      rowAllows(file.lane == .staged ? .unstage : .stage, row: row),
      file.hunks?.contains(hunk) == true,
      anchorLine.map({ hunk.lines.contains($0) && ($0.kind == .addition || $0.kind == .deletion) }) ?? true else { return .refused(staleFileSelection()) }
    guard pendingRows[file.displayPath] == nil, pendingCommit == nil, pendingBulk == nil, pendingStashOperationID == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    let operationID = GitOperationID(UUID().uuidString)
    pendingRows[file.displayPath] = GitFocusedRepoPendingRowOperation(
      operation: file.lane == .staged ? .unstage : .stage, operationID: operationID,
      contextGeneration: context.contextGeneration)
    return .started(.hunk(GitFocusedRepoHunkMutation(context: context, file: file, hunk: hunk, anchorLine: anchorLine,
      operationID: operationID, requestID: GitRequestID(operationID.rawValue))))
  }

  func prepareRevert(context: GitFocusedRepoContext?, files: [GitChangedFile]) -> GitFocusedRepoMutationPreparation {
    guard let context, let current = context.snapshot?.workingTree.changedFiles,
      !files.isEmpty, files.allSatisfy({ $0.canDiscardChanges && $0.hasUnstagedChanges && current.contains($0) }) else {
      return .refused(staleFileSelection())
    }
    guard pendingRows.isEmpty, pendingCommit == nil, pendingBulk == nil, pendingStashOperationID == nil else {
      return .refused(rowMutationAlreadyPending())
    }
    let operationID = GitOperationID(UUID().uuidString)
    pendingBulk = GitFocusedRepoPendingBulkOperation(operationID: operationID,
      contextGeneration: context.contextGeneration)
    return .started(.revert(GitFocusedRepoRevertMutation(context: context, files: files,
      operationID: operationID, requestID: GitRequestID(operationID.rawValue))))
  }

  func prepareCommit(
    context: GitFocusedRepoContext?,
    message: String,
    draft: String? = nil,
    amend: Bool = false
  ) -> GitFocusedRepoMutationPreparation {
    guard let context, context.snapshot?.workingTree.hasStagedChanges == true else {
      return .refused(GitActionHandlers.missingStagedChanges())
    }
    if amend, context.snapshot?.branch.latestCommit == nil {
      return .refused(ActionUnavailable(reason: "No current commit to amend. Refresh the repository and retry.",
        diagnosticCode: "git_amend_head_unavailable"))
    }
    let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedMessage.isEmpty else {
      return .refused(GitActionHandlers.emptyCommitMessage())
    }
    guard pendingRows.isEmpty, pendingBulk == nil else {
      return .refused(rowMutationPendingForCommit())
    }
    guard pendingCommit == nil else {
      return .refused(commitAlreadyPending())
    }
    let operationID = GitOperationID(UUID().uuidString)
    let mutation = GitFocusedRepoCommitMutation(
      amend: amend,
      expectedHead: amend ? context.snapshot?.branch.latestCommit?.objectID : nil,
      expectedBranch: context.snapshot?.branch.currentName,
      submittedDraft: draft ?? message,
      context: context,
      message: trimmedMessage,
      operationID: operationID,
      requestID: GitRequestID(operationID.rawValue)
    )
    pendingCommit = GitFocusedRepoPendingCommitOperation(
      operationID: operationID,
      contextGeneration: context.contextGeneration
    )
    return .started(.commit(mutation))
  }

  func execute(_ mutation: GitFocusedRepoMutation, bundle: GitRepositoryServiceBundle? = nil) async -> GitFocusedRepoMutationExecution {
    do {
      if let bundle { return .succeeded(try await bundle.execute(mutation)) }
      let completion: GitOperationCompletion
      switch mutation {
      case .revert, .hunk:
        throw CancellationError()
      case .file(let mutation):
        completion = try await fileAdapter(for: mutation.operation)(
          GitFocusedRepoRuntimeFileMutationRequest(
            repoRoot: mutation.context.repoRoot,
            file: mutation.row,
            operationID: mutation.operationID,
            requestID: mutation.requestID
          )
        )
      case .fileBatch(let mutation):
        completion = try await fileBatchAdapter(for: mutation.operation)(
          GitFocusedRepoRuntimeFileBatchMutationRequest(
            repoRoot: mutation.context.repoRoot,
            files: mutation.rows,
            operationID: mutation.operationID,
            requestID: mutation.requestID
          )
        )
      case .bulk(let mutation):
        completion = try await bulkAdapter(for: mutation.operation)(
          GitFocusedRepoRuntimeBulkMutationRequest(
            repoRoot: mutation.context.repoRoot,
            operationID: mutation.operationID,
            requestID: mutation.requestID
          )
        )
      case .commit(let mutation):
        completion = try await commit(
          GitFocusedRepoRuntimeCommitRequest(
            amend: mutation.amend,
            expectedHead: mutation.expectedHead,
            expectedBranch: mutation.expectedBranch,
            repoRoot: mutation.context.repoRoot,
            message: mutation.message,
            operationID: mutation.operationID,
            requestID: mutation.requestID
          )
        )
      }
      return .succeeded(completion)
    } catch {
      return .failed(contractError(error, for: mutation))
    }
  }

  func finish(_ mutation: GitFocusedRepoMutation) {
    switch mutation {
    case .hunk(let mutation):
      guard pendingRows[mutation.file.displayPath]?.operationID == mutation.operationID else { return }
      pendingRows[mutation.file.displayPath] = nil
    case .revert(let mutation):
      guard pendingBulk?.operationID == mutation.operationID else { return }
      pendingBulk = nil
    case .file(let mutation):
      guard
        let pending = pendingRows[mutation.row.path],
        pending.operationID == mutation.operationID,
        pending.contextGeneration == mutation.context.contextGeneration
      else {
        return
      }
      pendingRows[mutation.row.path] = nil
    case .fileBatch(let mutation):
      for row in mutation.rows {
        guard
          let pending = pendingRows[row.path],
          pending.operationID == mutation.operationID,
          pending.contextGeneration == mutation.context.contextGeneration
        else {
          continue
        }
        pendingRows[row.path] = nil
      }
    case .bulk(let mutation):
      guard
        pendingBulk?.operationID == mutation.operationID,
        pendingBulk?.contextGeneration == mutation.context.contextGeneration
      else {
        return
      }
      pendingBulk = nil
    case .commit(let mutation):
      guard
        pendingCommit?.operationID == mutation.operationID,
        pendingCommit?.contextGeneration == mutation.context.contextGeneration
      else {
        return
      }
      pendingCommit = nil
    }
  }

  func contextIsCurrent(
    _ mutation: GitFocusedRepoMutation,
    currentContext: GitFocusedRepoContext?
  ) -> Bool {
    guard let currentContext else {
      return false
    }
    if !mutation.requiresFullContextIdentity {
      return currentContext.contextGeneration == mutation.context.contextGeneration
    }
    let context = mutation.context
    // A local target is the folder, whichever pane shows it; remote ones also match their pane.
    return currentContext.contextGeneration == context.contextGeneration
      && currentContext.repoRoot == context.repoRoot
      && currentContext.workspaceID == context.workspaceID
      && currentContext.workspaceTabID == context.workspaceTabID
      && currentContext.localCWD == context.localCWD
      && (!currentContext.belongsToSourcePane
        || (currentContext.sourcePaneContentID == context.sourcePaneContentID
          && currentContext.cwdSource == context.cwdSource
          && currentContext.terminalProviderGeneration == context.terminalProviderGeneration))
  }

  private func fileAdapter(
    for operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoRuntimeFileMutation {
    operation == .stage ? stageFile : unstageFile
  }

  private func bulkAdapter(
    for operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoRuntimeBulkMutation {
    operation == .stage ? stageAll : unstageAll
  }

  private func fileBatchAdapter(
    for operation: GitFocusedRepoRowOperation
  ) -> GitFocusedRepoRuntimeFileBatchMutation {
    operation == .stage ? stageFiles : unstageFiles
  }

  private func rowBelongsToSection(_ row: GitChangedFile, sectionID: String) -> Bool {
    switch sectionID {
    case "tracked":
      row.status != .untracked
        && row.status != .ignored
        && row.bucket != .untracked
        && row.bucket != .ignored
        && !row.hasConflictState
    case "untracked":
      row.status == .untracked || row.bucket == .untracked
    default:
      false
    }
  }

  private func rowAllows(_ operation: GitFocusedRepoRowOperation, row: GitChangedFile) -> Bool {
    switch operation {
    case .stage:
      row.unstagedState != .none
        || row.status == .untracked
        || row.status == .conflicted
        || row.bucket == .unstaged
        || row.bucket == .untracked
        || row.bucket == .partiallyStaged
        || row.bucket == .conflicted
    case .unstage:
      !row.hasConflictState
        && (row.stagedState != .none || row.bucket == .staged || row.bucket == .partiallyStaged)
    }
  }

  private func fileSelectionFailure(
    row: GitChangedFile,
    operation: GitFocusedRepoRowOperation
  ) -> ActionUnavailable {
    if operation == .unstage, row.hasConflictState {
      return conflictedFileSelection()
    }
    return staleFileSelection()
  }

  private func contractError(
    _ error: Error,
    for mutation: GitFocusedRepoMutation
  ) -> GitContractError {
    if let error = error as? GitContractError {
      return error
    }
    let family: GitOperationFamily =
      switch mutation {
      case .file(let mutation): mutation.operation == .stage ? .stage : .unstage
      case .fileBatch(let mutation): mutation.operation == .stage ? .stage : .unstage
      case .bulk(let mutation): mutation.operation == .stage ? .stage : .unstage
      case .revert: .discard
      case .hunk(let mutation): mutation.file.lane == .staged ? .unstage : .stage
      case .commit: .commit
      }
    return GitContractError(
      code: .commandFailed,
      repoRoot: mutation.context.repoRoot,
      operationFamily: family,
      diagnosticCode: "git_\(family.rawValue)_failed",
      retrySuitability: .retryable,
      message: "Git operation failed."
    )
  }

  private func staleFileSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason:
        "The selected Git file no longer matches the latest status snapshot. Refresh Git status and try again.",
      diagnosticCode: "stale_git_file_selection"
    )
  }

  private func conflictedFileSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Resolve the Git conflict before staging or unstaging this file.",
      diagnosticCode: "conflicted_git_file_selection"
    )
  }

  private func conflictedBulkSelection() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Resolve Git conflicts before staging all changes.",
      diagnosticCode: "conflicted_git_bulk_selection"
    )
  }

  private func rowMutationAlreadyPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git operation is already pending for this file.",
      diagnosticCode: "git_file_operation_pending"
    )
  }

  private func rowMutationPendingForCommit() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git file operation is pending. Wait for it to finish before committing.",
      diagnosticCode: "git_file_operation_pending"
    )
  }

  private func commitAlreadyPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A Git commit is already pending.",
      diagnosticCode: "git_commit_pending"
    )
  }
}

extension GitChangedFile {
  fileprivate var hasConflictState: Bool {
    status == .conflicted
      || stagedState == .conflicted
      || unstagedState == .conflicted
      || bucket == .conflicted
      || conflict != nil
  }
}

extension GitFocusedRepoRuntimeModel {
  var pendingRowOperations: [String: GitFocusedRepoRowOperation] {
    mutationCoordinator.pendingRowOperations
  }

  var isBulkOperationPending: Bool {
    mutationCoordinator.isBulkOperationPending
  }

  var isCommitPending: Bool { mutationCoordinator.isCommitPending }

  func stageFileFromUserAction(path: String) -> GitActionResult {
    fileMutationFromUserAction(path: path, operation: .stage)
  }

  func unstageFileFromUserAction(path: String) -> GitActionResult {
    fileMutationFromUserAction(path: path, operation: .unstage)
  }

  func stageFolderFromUserAction(path: String, sectionID: String) -> GitActionResult {
    folderMutationFromUserAction(path: path, sectionID: sectionID, operation: .stage)
  }

  func unstageFolderFromUserAction(path: String, sectionID: String) -> GitActionResult {
    folderMutationFromUserAction(path: path, sectionID: sectionID, operation: .unstage)
  }

  func stageAllFromUserAction() -> GitActionResult {
    bulkMutationFromUserAction(operation: .stage)
  }

  func unstageAllFromUserAction() -> GitActionResult {
    bulkMutationFromUserAction(operation: .unstage)
  }

  func commitFromUserAction(message: String?, amend: Bool = false) -> GitActionResult {
    startMutation(
      mutationCoordinator.prepareCommit(
        context: state.resolvedContext,
        message: message ?? commitDraft,
        draft: commitDraft,
        amend: amend
      )
    )
  }

  private func fileMutationFromUserAction(
    path: String,
    operation: GitFocusedRepoRowOperation
  ) -> GitActionResult {
    startMutation(
      mutationCoordinator.prepareFile(
        context: state.resolvedContext,
        path: path,
        operation: operation
      )
    )
  }

  private func bulkMutationFromUserAction(
    operation: GitFocusedRepoRowOperation
  ) -> GitActionResult {
    startMutation(
      mutationCoordinator.prepareBulk(
        context: state.resolvedContext,
        operation: operation
      )
    )
  }

  private func folderMutationFromUserAction(
    path: String,
    sectionID: String,
    operation: GitFocusedRepoRowOperation
  ) -> GitActionResult {
    startMutation(
      mutationCoordinator.prepareFolder(
        context: state.resolvedContext,
        path: path,
        sectionID: sectionID,
        operation: operation
      )
    )
  }

  func startMutation(
    _ preparation: GitFocusedRepoMutationPreparation
  ) -> GitActionResult {
    switch preparation {
    case .refused(let unavailable):
      return .unavailable(unavailable)
    case .started(let mutation):
      publishMutationRequested(mutation)
      let bundle = executionBundle
      Task { @MainActor in
        await performMutation(mutation, bundle: bundle)
      }
      return .succeeded
    }
  }

  private func performMutation(_ mutation: GitFocusedRepoMutation, bundle: GitRepositoryServiceBundle?) async {
    if mutation.requiresPreExecutionContextCheck, !mutationIsCurrent(mutation) {
      publishStaleMutation(mutation)
      return
    }
    executionRuntime?.bindOperation(mutation.operationID, bundle: bundle)
    defer { executionRuntime?.bindOperation(mutation.operationID, bundle: nil) }
    await beginCoordinatedMutation?(mutation.context.repositoryID, mutation.operationID)
    let execution = await mutationCoordinator.execute(mutation, bundle: bundle)
    recordMutationActivity(mutation, execution: execution)
    switch execution {
    case .succeeded(let completion):
      if mutationIsCurrent(mutation) {
        switch completion.commandStartedDisposition {
        case .failed: break
        case .succeeded, .none: publishSuccessfulMutation(mutation)
        }
      } else {
        switch completion.commandStartedDisposition {
        case .failed: break
        case .succeeded, .none: clearSubmittedCommitDraft(mutation)
        }
        publishStaleMutation(mutation)
      }
      await refreshAfterMutation(mutation, completion: completion)
      if case .failed(let error) = completion.commandStartedDisposition {
        if mutationIsCurrent(mutation) { publishFailedMutation(mutation, error: error) }
        announcePaletteFailure(mutation, error: error)
      }
      await endCoordinatedMutation?(mutation.context.repositoryID, mutation.operationID)
      mutationCoordinator.finish(mutation)
    case .failed(let error):
      await endCoordinatedMutation?(mutation.context.repositoryID, mutation.operationID)
      mutationCoordinator.finish(mutation)
      if mutationIsCurrent(mutation) {
        publishFailedMutation(mutation, error: error)
      } else {
        publishStaleMutation(mutation)
      }
      announcePaletteFailure(mutation, error: error)
    }
  }

  /// The palette closed when the operation started, and only the Git panel draws the inline failure.
  private func announcePaletteFailure(_ mutation: GitFocusedRepoMutation, error: GitContractError) {
    guard GestureFailurePresenter.silence == .untilReturn, error.code != .cancelled,
      let notifier = GitRuntimeComposition.remoteSyncNotifier
    else { return }
    let outcome = error.diagnosticCode == "git_outcome_uncertain" ? "not confirmed" : "failed"
    let notice = GitRemoteSyncNotice(
      title: "\(mutation.name) \(outcome)", subtitle: "",
      body: GitDiagnosticText.domainMessage(error.message), isFailure: true)
    let repositoryID = mutation.context.repositoryID
    Task {
      notifier.began(
        notice.title, repositoryID: repositoryID, operationID: mutation.operationID,
        paneID: mutation.context.sourcePaneContentID)
      await notifier.notify(notice, repositoryID: repositoryID, operationID: mutation.operationID)
    }
  }
}
