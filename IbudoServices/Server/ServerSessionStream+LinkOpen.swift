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
    guard let paneID = reply.created["paneID"], let slotID = reply.created["slotID"],
      let outcome = reply.created["outcome"], outcome == "created" || outcome == "reused"
    else { throw ServerServiceError.invalidResponse }
    return LinkOpenResult(
      paneID: paneID, slotID: slotID, reused: outcome == "reused",
      line: reply.created["line"].flatMap { Int($0) })
  }
}
