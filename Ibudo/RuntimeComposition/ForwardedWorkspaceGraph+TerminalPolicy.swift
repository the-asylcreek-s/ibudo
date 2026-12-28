import IbudoCore
import IbudoServices

extension ForwardedWorkspaceGraph {
  /// Keeps `ownerLastPaneExit` and `ownerPrograms` current while the graph lives. Servers that do
  /// not announce the `terminalPolicy` change domain keep the handshake value.
  func observeOwnerTerminalPolicy() {
    guard terminalPolicyObservation == nil,
      handshake.info.changeDomains?.contains("terminalPolicy") == true
    else { return }
    let client = serviceClient
    let serverID = handshake.cursor.identity.serverID
    terminalPolicyObservation = Task { [weak self] in
      var backoff = RetryBackoff()
      while !Task.isCancelled {
        do {
          let current = try await client.handshake(expectedServerID: serverID)
          try Task.checkCancellation()
          backoff.reset()
          self?.ownerLastPaneExit = current.info.whenLastPaneExits ?? .default
          self?.ownerPrograms = current.info.programs ?? []
          let cursor = current.cursor
          while !Task.isCancelled {
            let next = try await client.waitForChanges(after: cursor, domains: [.terminalPolicy])
            if next != cursor { break }
          }
        } catch {
          if Task.isCancelled { return }
          try? await Task.sleep(for: Self.terminalPolicyRetryDelayForTesting ?? backoff.nextDelay())
        }
      }
    }
  }

  static var terminalPolicyRetryDelayForTesting: Duration?
}
