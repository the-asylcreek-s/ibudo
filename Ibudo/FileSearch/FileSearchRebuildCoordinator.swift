import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

final class FileSearchRuntimeStorageGate: @unchecked Sendable {
  private let lock = NSLock()
  private var rootInvalidationEpochs: [FileSearchRootInvalidationKey: Int] = [:]

  func currentEpoch(for root: FileSearchRootIdentity) -> Int {
    lock.withLock {
      rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0]
    }
  }

  func reset(root: FileSearchRootIdentity, clearRoot: (FileSearchRootIdentity) throws -> Void)
    throws
  {
    try lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      try clearRoot(root)
      rootInvalidationEpochs[key, default: 0] += 1
    }
  }

  func invalidate(root: FileSearchRootIdentity) {
    lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      rootInvalidationEpochs[key, default: 0] += 1
    }
  }

  func invalidateAndReturnEpoch(root: FileSearchRootIdentity) -> Int {
    lock.withLock {
      let key = FileSearchRootInvalidationKey(root: root)
      rootInvalidationEpochs[key, default: 0] += 1
      return rootInvalidationEpochs[key, default: 0]
    }
  }

  func writeStatusIfCurrent(
    root: FileSearchRootIdentity,
    epoch: Int,
    status: FileSearchIndexStatus,
    writer: (FileSearchRootIdentity, FileSearchIndexStatus) throws -> Void
  ) throws -> Bool {
    try lock.withLock {
      guard rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0] == epoch
      else {
        return false
      }
      try writer(root, status)
      return true
    }
  }

  func replaceRecordsIfCurrent(
    root: FileSearchRootIdentity,
    epoch: Int,
    records: [FileSearchRecord],
    replacer: (FileSearchRootIdentity, [FileSearchRecord]) throws -> Void
  ) throws -> Bool {
    try lock.withLock {
      guard rootInvalidationEpochs[FileSearchRootInvalidationKey(root: root), default: 0] == epoch
      else {
        return false
      }
      try replacer(root, records)
      return true
    }
  }
}

private struct FileSearchRootInvalidationKey: Hashable, Sendable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let rootPath: String
  let sourcePaneContentID: PaneContentID
  let rootGeneration: FileTreeContextGeneration

  init(root: FileSearchRootIdentity) {
    workspaceID = root.workspaceID
    workspaceTabID = root.workspaceTabID
    rootPath = root.rootPath
    sourcePaneContentID = root.sourcePaneContentID
    rootGeneration = root.rootGeneration
  }
}

struct FileSearchRebuildOperation: Sendable {
  let root: FileSearchRootIdentity
  let token: Int
  let storageEpoch: Int
  let actionID: ActionID?
  let actionContext: ActionContextSnapshot?
}

struct FileSearchRebuildDependencies: Sendable {
  let writeStatus: FileSearchRuntimeStatusWriter
  let replaceRecords: FileSearchRuntimeRecordReplacer
  let statusWriteWillEnterGate: FileSearchRuntimeStatusWriteGateObserver
  let recordReplaceWillEnterGate: FileSearchRuntimeRecordReplaceGateObserver
  let rebuildIndex: FileSearchRuntimeIndexer
  let storageGate: FileSearchRuntimeStorageGate
}

struct FileSearchRebuildAppliedState: Sendable {
  let query: FileSearchQuery
}

struct FileSearchRebuildStateContext: Sendable {
  let acceptsActiveRoot: @MainActor @Sendable (FileSearchRootIdentity) -> Bool
  let markIndexing: @MainActor @Sendable (FileSearchRootIdentity) -> Void
  let applyIndexResult:
    @MainActor @Sendable (FileSearchRootIdentity, FileSearchIndexStatus, [FileSearchRecord])
      -> FileSearchRebuildAppliedState?
  let trace: @MainActor @Sendable (String, FileSearchRootIdentity, RuntimeTraceStatus) -> Void
  let recordSuccess: @MainActor @Sendable (FileSearchRebuildOperation) -> Void
  let recordFailure: @MainActor @Sendable (FileSearchRebuildOperation, String?, String) -> Void
  let searchCurrentRoot: @MainActor @Sendable (WorkspaceTabID, FileSearchQuery) -> Void
  let finishRebuild: @MainActor @Sendable (FileSearchRootIdentity, Int) -> Void
}

struct FileSearchRebuildCoordinator: Sendable {
  let operation: FileSearchRebuildOperation
  let dependencies: FileSearchRebuildDependencies
  let state: FileSearchRebuildStateContext

  func start() -> Task<Void, Never> {
    let finishRebuild = state.finishRebuild
    let root = operation.root
    let token = operation.token
    return Task.detached {
      defer {
        Task { @MainActor in
          finishRebuild(root, token)
        }
      }
      await execute()
    }
  }

  private func execute() async {
    guard await writeQueuedStatus() else {
      return
    }
    guard await beginIndexing() else {
      return
    }

    let result = await dependencies.rebuildIndex(
      LocalFileSearchIndexRequest(rootIdentity: operation.root)
    )
    guard await validate(result) else {
      return
    }
    guard await persist(result) else {
      return
    }
    await publish(result)
  }

  private func writeQueuedStatus() async -> Bool {
    do {
      guard try await writeStatusIfCurrent(.queued) else {
        await recordFailure(
          message: "File search rebuild was canceled before writing queued status.",
          diagnosticCode: "file_search_rebuild_canceled"
        )
        return false
      }
      return true
    } catch {
      if Task.isCancelled {
        await rejectCanceled(message: "File search rebuild was canceled.")
      } else {
        await rejectQueuedStatusError(error)
      }
      return false
    }
  }

  private func rejectQueuedStatusError(_ error: Error) async {
    await MainActor.run {
      guard state.acceptsActiveRoot(operation.root) else {
        traceStaleDiscard()
        state.recordFailure(
          operation,
          "File search rebuild target became stale.",
          "file_search_rebuild_stale"
        )
        return
      }
      _ = state.applyIndexResult(
        operation.root,
        .failed(.failedIndexing, nil),
        []
      )
      state.recordFailure(operation, error.localizedDescription, "file_search_rebuild_failed")
    }
  }

  private func beginIndexing() async -> Bool {
    guard !Task.isCancelled else {
      await rejectCanceled(message: "File search rebuild was canceled.")
      return false
    }
    return await MainActor.run {
      guard state.acceptsActiveRoot(operation.root) else {
        traceStaleDiscard()
        state.recordFailure(
          operation,
          "File search rebuild target became stale.",
          "file_search_rebuild_stale"
        )
        return false
      }
      state.markIndexing(operation.root)
      state.trace("file.search.index_started", operation.root, .succeeded)
      return true
    }
  }

  private func validate(_ result: LocalFileSearchIndexResult) async -> Bool {
    guard !Task.isCancelled, result.rootIdentity == operation.root else {
      await rejectCanceled(message: "File search rebuild was canceled or became stale.")
      return false
    }
    let stillCurrent = await MainActor.run {
      state.acceptsActiveRoot(operation.root)
    }
    guard stillCurrent else {
      await rejectStale(traceDiscard: true)
      return false
    }
    return true
  }

  private func persist(_ result: LocalFileSearchIndexResult) async -> Bool {
    if isSuccessfulIndexStatus(result.status) {
      return await persistSuccessful(result)
    }
    return await persistFailed(result)
  }

  private func persistSuccessful(_ result: LocalFileSearchIndexResult) async -> Bool {
    do {
      try await dependencies.recordReplaceWillEnterGate(operation.root, result.records)
      guard
        try dependencies.storageGate.replaceRecordsIfCurrent(
          root: operation.root,
          epoch: operation.storageEpoch,
          records: result.records,
          replacer: dependencies.replaceRecords
        )
      else {
        await rejectStale(traceDiscard: false)
        return false
      }
      guard !Task.isCancelled else {
        await rejectCanceled(message: "File search rebuild was canceled.")
        return false
      }
      let stillCurrentAfterReplace = await MainActor.run {
        state.acceptsActiveRoot(operation.root)
      }
      guard stillCurrentAfterReplace else {
        await rejectStale(traceDiscard: true)
        return false
      }
      guard try await writeStatusIfCurrent(result.status) else {
        await rejectStale(traceDiscard: false)
        return false
      }
      return true
    } catch {
      guard !Task.isCancelled else {
        await rejectCanceled(message: "File search rebuild was canceled.")
        return false
      }
      await rejectSuccessfulPersistenceError(error, result: result)
      return false
    }
  }

  private func rejectSuccessfulPersistenceError(
    _ error: Error,
    result: LocalFileSearchIndexResult
  ) async {
    await MainActor.run {
      _ = state.applyIndexResult(
        operation.root,
        .failed(.failedIndexing, result.summary),
        []
      )
      state.trace("file.search.index_failed", operation.root, .failed)
      state.recordFailure(operation, error.localizedDescription, "file_search_rebuild_failed")
    }
  }

  private func persistFailed(_ result: LocalFileSearchIndexResult) async -> Bool {
    guard (try? await writeStatusIfCurrent(result.status)) == true else {
      await rejectStale(traceDiscard: false)
      return false
    }
    return true
  }

  private func publish(_ result: LocalFileSearchIndexResult) async {
    await MainActor.run {
      guard
        let appliedState = state.applyIndexResult(
          operation.root,
          result.status,
          result.records
        )
      else {
        traceStaleDiscard()
        state.recordFailure(
          operation,
          "File search rebuild target became stale.",
          "file_search_rebuild_stale"
        )
        return
      }
      let successful = isSuccessfulIndexStatus(result.status)
      state.trace(
        traceName(for: result.status),
        operation.root,
        successful ? .succeeded : .failed
      )
      if successful {
        state.recordSuccess(operation)
      } else {
        state.recordFailure(operation, nil, "file_search_rebuild_failed")
      }
      if successful, !appliedState.query.normalizedText.isEmpty {
        state.searchCurrentRoot(operation.root.workspaceTabID, appliedState.query)
      }
    }
  }

  private func writeStatusIfCurrent(_ status: FileSearchIndexStatus) async throws -> Bool {
    let canWrite = await MainActor.run {
      guard state.acceptsActiveRoot(operation.root) else {
        traceStaleDiscard()
        return false
      }
      return true
    }
    guard canWrite else {
      return false
    }
    try await dependencies.statusWriteWillEnterGate(operation.root, status)
    guard
      try dependencies.storageGate.writeStatusIfCurrent(
        root: operation.root,
        epoch: operation.storageEpoch,
        status: status,
        writer: dependencies.writeStatus
      )
    else {
      await MainActor.run {
        traceStaleDiscard()
      }
      return false
    }
    return await MainActor.run {
      guard state.acceptsActiveRoot(operation.root) else {
        traceStaleDiscard()
        return false
      }
      return true
    }
  }

  private func rejectCanceled(message: String) async {
    await MainActor.run {
      traceStaleDiscard()
      state.recordFailure(operation, message, "file_search_rebuild_canceled")
    }
  }

  private func rejectStale(traceDiscard: Bool) async {
    await MainActor.run {
      if traceDiscard {
        traceStaleDiscard()
      }
      state.recordFailure(
        operation,
        "File search rebuild target became stale.",
        "file_search_rebuild_stale"
      )
    }
  }

  private func recordFailure(message: String?, diagnosticCode: String) async {
    await MainActor.run {
      state.recordFailure(operation, message, diagnosticCode)
    }
  }

  @MainActor
  private func traceStaleDiscard() {
    state.trace("file.search.result_stale_discarded", operation.root, .succeeded)
  }
}

private func isSuccessfulIndexStatus(_ status: FileSearchIndexStatus) -> Bool {
  switch status {
  case .ready, .limited:
    return true
  default:
    return false
  }
}

private func traceName(for status: FileSearchIndexStatus) -> String {
  switch status {
  case .limited:
    return "file.search.index_limited"
  case .ready:
    return "file.search.index_completed"
  case .failed:
    return "file.search.index_failed"
  default:
    return isSuccessfulIndexStatus(status)
      ? "file.search.index_completed" : "file.search.index_failed"
  }
}
