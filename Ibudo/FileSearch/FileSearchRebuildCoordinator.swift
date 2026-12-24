import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

struct FileSearchRebuildOperation: Sendable {
  let root: FileSearchRootIdentity
  let noise: [String]
  let token: Int
  let actionID: ActionID?
  let actionContext: ActionContextSnapshot?
}

struct FileSearchRebuildDependencies: Sendable {
  let rebuildIndex: FileSearchRuntimeIndexer
}

struct FileSearchRebuildAppliedState: Sendable {
  let query: FileSearchQuery
}

struct FileSearchRebuildStateContext: Sendable {
  let acceptsActiveRoot: @MainActor @Sendable (FileSearchRootIdentity) -> Bool
  let markIndexing: @MainActor @Sendable (FileSearchRootIdentity) -> Void
  let applyIndexResult:
    @MainActor @Sendable (
      FileSearchRootIdentity, FileSearchIndexStatus, [FileSearchRecord], FileSearchIndexFeedToken?
    ) -> FileSearchRebuildAppliedState?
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
      await execute()
      await finishRebuild(root, token)
    }
  }

  private func execute() async {
    guard await beginIndexing() else {
      return
    }

    let result = await dependencies.rebuildIndex(
      LocalFileSearchIndexRequest(rootIdentity: operation.root, noise: operation.noise)
    )
    guard await validate(result) else {
      return
    }
    await publish(result)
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
      await rejectStale()
      return false
    }
    return true
  }

  private func publish(_ result: LocalFileSearchIndexResult) async {
    await MainActor.run {
      // Checked here: a newer scan of this same root may have replaced this one during the hop.
      guard !Task.isCancelled else {
        traceStaleDiscard()
        state.recordFailure(
          operation, "File search rebuild was canceled.", "file_search_rebuild_canceled")
        return
      }
      guard
        let appliedState = state.applyIndexResult(
          operation.root,
          result.status,
          result.records,
          result.feed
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

  private func rejectCanceled(message: String) async {
    await MainActor.run {
      traceStaleDiscard()
      state.recordFailure(operation, message, "file_search_rebuild_canceled")
    }
  }

  private func rejectStale() async {
    await MainActor.run {
      traceStaleDiscard()
      state.recordFailure(
        operation,
        "File search rebuild target became stale.",
        "file_search_rebuild_stale"
      )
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
