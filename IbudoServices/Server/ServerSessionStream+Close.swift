import Foundation

extension ServerSessionCommands {
  private struct PaneCloseArguments: Encodable, Sendable {
    let paneID: String
    let acknowledged: Bool
  }

  private struct TabCloseArguments: Encodable, Sendable {
    let workspaceTabID: String
    let acknowledged: Bool
  }

  /// Asks the server to close the pane. It answers `requires_confirmation` (as a thrown
  /// `ServerServiceError.remote`) until `acknowledged` is true.
  public func closePane(paneID: String, acknowledged: Bool) async throws {
    _ = try await command(
      "pane.close", arguments: PaneCloseArguments(paneID: paneID, acknowledged: acknowledged))
  }

  /// Asks the server to close the tab and its panes, as `closePane` does for a pane.
  public func closeTab(tabID: String, acknowledged: Bool) async throws {
    _ = try await command(
      "tab.close", arguments: TabCloseArguments(workspaceTabID: tabID, acknowledged: acknowledged))
  }
}
