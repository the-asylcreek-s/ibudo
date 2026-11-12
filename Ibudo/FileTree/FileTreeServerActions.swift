import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

extension FileTreeRuntimeStore {
  /// Commands are synchronous at the router boundary. Host validation completes
  /// before executing the action, using the same root generation that dispatched it.
  func performServerAction(
    _ target: FileTreeActionTarget, context: ActionContextSnapshot,
    action: @escaping @MainActor () -> FileTreeActionResult
  ) -> FileTreeActionResult {
    guard let service = serverFiles,
      let tabID = context.workspaceTab?.id,
      let model = model(for: tabID), let root = model.state.rootContext,
      !root.isRemote
    else { return action() }
    guard let path = target.path,
      (try? FileTreePolicy.isLexicallyContained(path: path, root: root.rootPath)) == true
    else {
      return .unavailable(
        ActionUnavailable(reason: "Invalid Files path.", diagnosticCode: "file_tree_invalid_path"))
    }
    Task { @MainActor in
      do {
        let owner = try await service.identity()
        let metadata = try await service.stat(root: root.rootPath, path: path, identity: owner)
        guard self.model(for: tabID) === model, model.state.rootContext == root else { return }
        serverActionMetadata = metadata
        defer { serverActionMetadata = nil }
        _ = action()
      } catch {
        guard self.model(for: tabID) === model, model.state.rootContext == root else { return }
        await model.refresh(path: root.rootPath)
      }
    }
    return .succeeded
  }
}
