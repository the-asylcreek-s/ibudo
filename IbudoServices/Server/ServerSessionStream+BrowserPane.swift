import Foundation

extension ServerSessionCommands {
  private struct SetURLArguments: Encodable, Sendable {
    let paneID: String
    let url: String
  }

  private struct CreateArguments: Encodable, Sendable {
    struct Browser: Encodable, Sendable {
      let url: String
      let profileID: String
      let sshPaneID: String?
    }

    let workspaceTabID: String
    let sourcePaneID: String
    let placement = "sameSlot"
    let kind = "browser"
    let browser: Browser
  }

  /// Asks the server for a browser pane in the slot of `sourcePaneID`. A nil `url` makes an empty
  /// pane. The server never reuses a browser pane.
  public func createBrowserPane(
    tabID: String, sourcePaneID: String, url: URL?, profileID: String, sshPaneID: String? = nil
  ) async throws -> String {
    let reply = try await command(
      "pane.create",
      arguments: CreateArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID,
        browser: .init(url: url?.absoluteString ?? "", profileID: profileID, sshPaneID: sshPaneID)))
    return try reply.createdPane().paneID
  }

  /// Records the page a browser pane was last pointed at, as the server shares it. A Mac that
  /// already shows the pane keeps its own page.
  public func setBrowserURL(paneID: String, url: URL) async throws {
    _ = try await command(
      "browser.set_url", arguments: SetURLArguments(paneID: paneID, url: url.absoluteString))
  }
}
