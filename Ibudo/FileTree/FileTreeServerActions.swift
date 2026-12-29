import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

extension FileTreeRuntimeStore {
  /// Commands are synchronous at the router boundary. Host validation completes
  /// before executing the action, using the same root generation that dispatched it.
  /// `followsLinkedFiles`: the owner's stat refuses a link whose target is outside the root, so the
  /// open asks the owner where the link leads and for the target's metadata from its own folder.
  /// This Mac's own owner and a viewer's owner answer the same way.
  func performServerAction(
    _ target: FileTreeActionTarget, context: ActionContextSnapshot, followsLinkedFiles: Bool = false,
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
        let metadata: ServerFilesService.Metadata
        var linkTarget: (path: String, root: String)?
        do {
          metadata = try await service.openingStat(root: root.rootPath, path: path).metadata
        } catch ServerServiceError.remote("invalid_path", let message)
          where followsLinkedFiles
        {
          let owner = try await service.identity(reusingVerified: true)
          let linked = try await service.resolve(path: path, identity: owner)
          guard linked.kind != "directory" else { throw ServerServiceError.remote(code: "invalid_path", message: message) }
          let folder = FilePreviewSymlinkTarget.containingFolder(of: linked.path)
          metadata = try await service.stat(root: folder, path: linked.path, identity: owner)
          linkTarget = (linked.path, folder)
        }
        guard self.model(for: tabID) === model, model.state.rootContext == root else { return }
        serverActionMetadata = metadata
        serverActionLinkTarget = linkTarget
        defer {
          serverActionMetadata = nil
          serverActionLinkTarget = nil
        }
        _ = action()
      } catch {
        guard self.model(for: tabID) === model, model.state.rootContext == root else { return }
        GestureFailurePresenter.report(
          error, "“\((path as NSString).lastPathComponent)” is not available.")
        await model.refresh(path: root.rootPath)
      }
    }
    return .succeeded
  }
}
