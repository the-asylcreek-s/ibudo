import Foundation
import IbudoCommands
import IbudoCore

struct GitFocusedRepoRevertMutation {
  let context: GitFocusedRepoContext
  let files: [GitChangedFile]
  let operationID: GitOperationID
  let requestID: GitRequestID
}

extension GitFocusedRepoRuntimeStore {
  func revertSidebarFiles(_ context: GitFocusedRepoContext, files: [GitChangedFile]) -> String? {
    guard (try? sidebarBundle(context)) != nil, let model = model(for: context.workspaceTabID) else {
      return "The repository changed. Open Revert again from the current file list."
    }
    let result = model.startMutation(model.mutationCoordinator.prepareRevert(
      context: model.state.resolvedContext, files: files))
    switch result {
    case .succeeded: return nil
    case .unavailable(let reason): return reason.reason
    case .failed(let error): return error.message
    }
  }
}
