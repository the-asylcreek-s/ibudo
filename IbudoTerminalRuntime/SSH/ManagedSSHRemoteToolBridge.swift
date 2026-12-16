import Foundation
import IbudoCore

/// Validates the owner's address before projecting it into this viewer's pane identity.
struct ManagedSSHRemoteToolBridge {
  let ownerAddress: RemoteToolSessionAddress
  let viewerAddress: RemoteToolSessionAddress
  private var ownerBridge: RemoteToolBridge
  private(set) var viewerBridge: RemoteToolBridge

  init(resource: ServerSSHConnectionResource, sessionID: String, paneID: PaneContentID) {
    ownerAddress = RemoteToolSessionAddress(
      remoteCapabilitySessionID: sessionID, paneContentID: resource.terminalID,
      connectionGeneration: resource.generation)
    viewerAddress = RemoteToolSessionAddress(
      remoteCapabilitySessionID: sessionID, paneContentID: paneID.rawValue,
      connectionGeneration: resource.generation)
    ownerBridge = RemoteToolBridge(address: ownerAddress)
    viewerBridge = RemoteToolBridge(address: viewerAddress)
    ownerBridge.invalidate()
    viewerBridge.invalidate()
  }

  mutating func accept(_ read: ServerSSHToolRead) throws {
    guard let event = read.snapshot else {
      ownerBridge.invalidate()
      viewerBridge.invalidate()
      return
    }
    guard event.address == ownerAddress else { throw RemoteToolBridgeError.invalidSnapshot }
    if event.revision == ownerBridge.snapshot?.revision { return }
    let payload = try JSONEncoder().encode(event)
    try ownerBridge.accept(payload)
    try viewerBridge.accept(Self.remap(payload, from: ownerAddress, to: viewerAddress))
  }

  /// A snapshot stays live until a later read replaces or invalidates it.
  var isLive: Bool { viewerBridge.snapshot != nil }

  func ownerAction(_ action: RemoteToolActionRequest) throws -> Data {
    guard isLive else { throw RemoteToolBridgeError.staleRegistration }
    try viewerBridge.validate(action)
    let data = try Self.remap(
      JSONEncoder().encode(action), from: viewerAddress, to: ownerAddress)
    try ownerBridge.validate(JSONDecoder().decode(RemoteToolActionRequest.self, from: data))
    return data
  }

  private static func remap(
    _ payload: Data, from source: RemoteToolSessionAddress, to target: RemoteToolSessionAddress
  ) throws -> Data {
    guard var object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
      throw RemoteToolBridgeError.invalidSnapshot
    }
    func address(_ value: Any?) throws -> [String: Any] {
      guard var value = value as? [String: Any],
        value["remoteCapabilitySessionID"] as? String == source.remoteCapabilitySessionID,
        value["paneContentID"] as? String == source.paneContentID,
        value["connectionGeneration"] as? String == source.connectionGeneration
      else { throw RemoteToolBridgeError.staleRegistration }
      value["paneContentID"] = target.paneContentID
      return value
    }
    object["address"] = try address(object["address"])
    if let registrations = object["registrations"] as? [[String: Any]] {
      object["registrations"] = try registrations.map { registration in
        var registration = registration
        registration["address"] = try address(registration["address"])
        return registration
      }
    }
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }
}

@MainActor
public final class ManagedSSHRemoteToolCoordinator {
  var operations: ManagedSSHRemoteToolOperations?
  var states: [PaneContentID: State] = [:]

  struct State {
    let id = UUID()
    let resource: ServerSSHConnectionResource
    let sessionID: String
    var bridge: ManagedSSHRemoteToolBridge
    var refresh = Refresh.idle
    /// The server's tools counter at the last accepted read; nil until the first one.
    var toolsRevision: UInt64?

    enum Refresh {
      case idle, running, runningWithPending
    }
  }

  public init() {}
}

public struct ManagedSSHRemoteToolOperations: Sendable {
  public let read: @Sendable (ServerSSHConnectionResource, String) async throws -> ServerSSHToolRead
  public let action:
    @Sendable (ServerSSHConnectionResource, String, Data) async throws -> RemoteCapabilityFrame

  public init(
    read:
      @escaping @Sendable (ServerSSHConnectionResource, String) async throws -> ServerSSHToolRead,
    action:
      @escaping @Sendable (ServerSSHConnectionResource, String, Data) async throws ->
      RemoteCapabilityFrame
  ) {
    self.read = read
    self.action = action
  }
}
