import Foundation
import IbudoCore

extension ServerSessionCommands {
  private struct SSHConnectArguments: Encodable, Sendable {
    let workspaceTabID: String
    let sourcePaneID: String
    let placement = "sameSlot"
    let profileID: String
    let expectedRevision: UInt64?
    let cwd: String?
  }

  private struct SSHReconnectArguments: Encodable, Sendable {
    let paneID: String
    let expectedGeneration: String?

    private enum CodingKeys: String, CodingKey { case paneID, expectedGeneration }

    // The server tells "no resource" (null) from a missing key, so the null is written.
    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(paneID, forKey: .paneID)
      try container.encode(expectedGeneration, forKey: .expectedGeneration)
    }
  }

  /// Asks the server for an SSH pane for the saved profile in the slot of `sourcePaneID`, and to
  /// start its connection. Returns the new pane's id. `expectedRevision` is the revision the user
  /// saw; nil means the current one. `cwd` is the remote folder the session starts in.
  public func connectSSHProfile(
    tabID: String, sourcePaneID: String, profileID: UUID, expectedRevision: UInt64?,
    cwd: String? = nil
  ) async throws -> String {
    let reply = try await command(
      "ssh.connect_profile",
      arguments: SSHConnectArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, profileID: profileID.uuidString,
        expectedRevision: expectedRevision, cwd: cwd))
    return try reply.createdPane().paneID
  }

  /// Asks the server to replace the pane's down connection with a new attempt. `expectedGeneration`
  /// is the generation the pane row showed down, nil for a row with no connection resource. A
  /// connection that is live, ended cleanly or already replaced is a successful no-op.
  public func reconnectSSH(paneID: String, expectedGeneration: String?) async throws {
    _ = try await command(
      "ssh.reconnect",
      arguments: SSHReconnectArguments(paneID: paneID, expectedGeneration: expectedGeneration))
  }
}
