import Foundation
import IbudoCore

public struct DiffOpenResult: Equatable, Sendable {
  public let paneID: String
  public let slotID: String
  /// The tab already showed this state, so no pane was created.
  public let reused: Bool

  public init(paneID: String, slotID: String, reused: Bool) {
    self.paneID = paneID
    self.slotID = slotID
    self.reused = reused
  }
}

extension ServerSessionCommands {
  private struct DiffOpenArguments: Encodable, Sendable {
    let workspaceTabID: String
    let sourcePaneID: String?
    let diff: DiffPaneContext
  }

  /// Asks the server to open the Diff pane for `context`, or to reuse the pane that shows it.
  /// `sourcePaneID` is the pane this app has selected, whose slot gets a new pane; nil leaves it to
  /// the server.
  public func openDiff(
    tabID: String, sourcePaneID: String?, context: DiffPaneContext
  ) async throws -> DiffOpenResult {
    let reply = try await command(
      "diff.open",
      arguments: DiffOpenArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, diff: context))
    guard let paneID = reply.created["paneID"], let slotID = reply.created["slotID"],
      let outcome = reply.created["outcome"], outcome == "created" || outcome == "reused"
    else { throw ServerServiceError.invalidResponse }
    return DiffOpenResult(paneID: paneID, slotID: slotID, reused: outcome == "reused")
  }
}
