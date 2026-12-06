import Foundation
import IbudoCore

public struct LinkOpenResult: Equatable, Sendable {
  public let paneID: String
  public let slotID: String
  /// The tab already showed the file, so no pane was created.
  public let reused: Bool
  public let line: Int?
}

extension ServerSessionCommands {
  private struct LinkOpenArguments: Encodable, Sendable {
    let workspaceTabID: String
    let sourcePaneID: String
    let text: String
    let cwd: String?
  }

  /// Asks the server to open the clicked `text` as a file preview next to `sourcePaneID`.
  /// `cwd` is the directory this app resolved for the pane; nil leaves it to the server.
  public func openLink(
    tabID: String, sourcePaneID: String, text: String, cwd: String?
  ) async throws -> LinkOpenResult {
    let reply = try await command(
      "link.open",
      arguments: LinkOpenArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, text: text, cwd: cwd))
    let pane = try reply.createdPane()
    return LinkOpenResult(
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
