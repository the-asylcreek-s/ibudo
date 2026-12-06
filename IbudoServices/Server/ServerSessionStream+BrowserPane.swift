import Foundation

extension ServerSessionCommands {
  private struct SetURLArguments: Encodable, Sendable {
    let paneID: String
    let url: String
  }

  /// Records the page a browser pane was last pointed at, as the server shares it. A Mac that
  /// already shows the pane keeps its own page.
  public func setBrowserURL(paneID: String, url: URL) async throws {
    _ = try await command(
      "browser.set_url", arguments: SetURLArguments(paneID: paneID, url: url.absoluteString))
  }
}
