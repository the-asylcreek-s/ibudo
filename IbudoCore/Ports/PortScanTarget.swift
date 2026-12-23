import Foundation

/// The SSH pane whose host a port list comes from. Without one, the list is the owning server's.
public struct PortScanTarget: Equatable, Sendable {
  public let paneID: PaneContentID
  public let hostName: String
  public let resource: ServerSSHConnectionResource?
  public let connected: Bool
  /// The remote helper's session, only while it is ready.
  public let sessionID: String?

  public init(
    paneID: PaneContentID, hostName: String, resource: ServerSSHConnectionResource?,
    connected: Bool, sessionID: String?
  ) {
    self.paneID = paneID
    self.hostName = hostName
    self.resource = resource
    self.connected = connected
    self.sessionID = sessionID
  }
}
