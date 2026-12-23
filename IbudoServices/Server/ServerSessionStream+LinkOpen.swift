import Foundation
import IbudoCore

public enum LinkOpenResult: Equatable, Sendable {
  /// `reused`: the tab already showed the file, so no pane was created.
  case preview(paneID: String, slotID: String, reused: Bool, line: Int?)
  /// The client shows the folder itself, so no pane was created. `path` is as clicked.
  case folder(path: String)
}

extension ServerSessionCommands {
  private struct LinkOpenArguments: Encodable, Sendable {
    let workspaceTabID: String
    let sourcePaneID: String
    let text: String
  }

  /// Asks the server to open the clicked `text`. A file becomes a preview next to `sourcePaneID`;
  /// a folder comes back for the client to show.
  public func openLink(
    tabID: String, sourcePaneID: String, text: String
  ) async throws -> LinkOpenResult {
    let reply = try await command(
      "link.open",
      arguments: LinkOpenArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, text: text))
    if reply.created["outcome"] == "folder" {
      guard let path = reply.created["path"] else { throw ServerServiceError.invalidResponse }
      return .folder(path: path)
    }
    let pane = try reply.createdPane()
    return .preview(
      paneID: pane.paneID, slotID: pane.slotID, reused: pane.reused,
      line: reply.created["line"].flatMap { Int($0) })
  }
}

extension SessionCommandReply {
  /// The pane a command created, or reused.
  func createdPane() throws -> (paneID: String, slotID: String, reused: Bool) {
    guard let paneID = created["paneID"], let slotID = created["slotID"],
      let outcome = created["outcome"], outcome == "created" || outcome == "reused"
    else { throw ServerServiceError.invalidResponse }
    return (paneID, slotID, outcome == "reused")
  }
}
