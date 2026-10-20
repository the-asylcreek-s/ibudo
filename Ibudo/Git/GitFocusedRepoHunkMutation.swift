import Foundation
import IbudoCommands
import IbudoCore

struct GitFocusedRepoHunkMutation {
  let context: GitFocusedRepoContext
  let file: DiffFile
  let hunk: DiffHunk
  let operationID: GitOperationID
  let requestID: GitRequestID
}

extension GitFocusedRepoRuntimeStore {
  func applySidebarHunk(_ context: GitFocusedRepoContext, file: DiffFile, hunk: DiffHunk) -> String? {
    guard (try? sidebarBundle(context)) != nil, let model = model(for: context.workspaceTabID) else {
      return "The repository changed. Retry from the current diff."
    }
    let result = model.startMutation(model.mutationCoordinator.prepareHunk(
      context: model.state.resolvedContext, file: file, hunk: hunk))
    switch result {
    case .succeeded: return nil
    case .unavailable(let reason): return reason.reason
    case .failed(let error): return error.message
    }
  }
}
