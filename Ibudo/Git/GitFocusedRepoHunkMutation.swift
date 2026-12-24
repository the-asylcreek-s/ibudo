import Foundation
import IbudoCommands
import IbudoCore

struct GitFocusedRepoHunkMutation {
  let context: GitFocusedRepoContext
  let file: DiffFile
  let hunk: DiffHunk
  var anchorLine: DiffLine? = nil
  let operationID: GitOperationID
  let requestID: GitRequestID
}

extension GitFocusedRepoRuntimeStore {
  func applySidebarHunk(_ context: GitFocusedRepoContext, file: DiffFile, hunk: DiffHunk, anchorLine: DiffLine? = nil) -> String? {
    guard (try? sidebarBundle(context)) != nil, let model = model(for: context.workspaceTabID) else {
      return sidebarRefusal(context, next: "Retry from the current diff.")
    }
    let result = model.startMutation(model.mutationCoordinator.prepareHunk(
      context: model.state.resolvedContext, file: file, hunk: hunk, anchorLine: anchorLine))
    switch result {
    case .succeeded: return nil
    case .unavailable(let reason): return reason.reason
    case .failed(let error): return error.message
    }
  }
}
