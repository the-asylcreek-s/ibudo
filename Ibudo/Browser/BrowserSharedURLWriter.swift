import Foundation
import IbudoCore
import IbudoServices
import os

/// Tells the server which page a browser pane was last pointed at, so a Mac that opens the pane
/// later starts there. The owner Mac and a viewer take the same path. A failed write is logged and
/// not retried: the page itself is this Mac's own and keeps working.
@MainActor
struct BrowserSharedURLWriter {
  typealias Sender = @MainActor (PaneContentID, URL) async throws -> Void

  private static let logger = Logger(subsystem: "com.ibudo.app", category: "BrowserSharedURL")

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  /// A viewer's page can sit on a spare local port; the server must see the owner's.
  var ownerURL: @MainActor (URL, PaneContentID?) -> URL = { url, _ in url }

  let isPaneOpen: @MainActor (PaneContentID) -> Bool

  func urlDidCommit(_ paneID: PaneContentID, _ sshPaneID: PaneContentID?, _ url: URL) {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let send = sender()
    else { return }
    // Another Mac may have let go of the closed SSH pane. Without it, this address would name the
    // owner's own port.
    if let sshPaneID, !isPaneOpen(sshPaneID), BrowserURLPolicy.isLoopbackWebURL(url) { return }
    let shared = ownerURL(url, sshPaneID)
    Task { @MainActor in
      do {
        try await send(paneID, shared)
      } catch {
        // The URL stays out of the log: it can carry tokens.
        Self.logger.notice(
          "browser.set_url_failed code=\(TerminalLinkOpener.reason(error), privacy: .public)"
        )
      }
    }
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { paneID, url in try await commands.setBrowserURL(paneID: paneID.rawValue, url: url) }
  }
}

extension IbudoRuntime {
  /// The owner's command channel, or the one a test installed.
  var browserSessionCommands: ServerSessionCommands? {
    sessionCommandsForTesting ?? sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands
  }
}
