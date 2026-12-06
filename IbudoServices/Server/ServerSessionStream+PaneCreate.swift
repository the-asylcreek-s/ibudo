import Foundation
import IbudoCore

extension ServerSessionCommands {
  private struct PreviewArguments: Encodable, Sendable {
    struct Location: Encodable, Sendable {
      let path: String
      let rootPath: String?
      let sshPaneID: String?
      let sourceName: String?
    }

    let workspaceTabID: String
    let sourcePaneID: String
    let placement = "sameSlot"
    let kind = "filePreview"
    let location: Location
  }

  /// Asks the server for a file preview in the slot of `sourcePaneID`. The server reuses a preview
  /// of the same file in the tab, and says so.
  public func createPreview(
    tabID: String, sourcePaneID: String, location: FilePreviewLocation
  ) async throws -> (paneID: String, reused: Bool) {
    let wire: PreviewArguments.Location
    switch location {
    case .local(let file):
      wire = .init(path: file.path, rootPath: file.rootPath, sshPaneID: nil, sourceName: nil)
    case .remote(let file):
      wire = .init(
        path: file.path, rootPath: file.rootPath, sshPaneID: file.sourcePaneContentID.rawValue,
        sourceName: file.sourceName)
    }
    let reply = try await command(
      "pane.create",
      arguments: PreviewArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, location: wire))
    let pane = try reply.createdPane()
    return (pane.paneID, pane.reused)
  }
}
