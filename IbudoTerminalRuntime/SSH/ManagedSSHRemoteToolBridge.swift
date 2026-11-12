import Foundation
import IbudoCore

/// Validates the owner's address before projecting it into this viewer's pane identity.
struct ManagedSSHRemoteToolBridge {
  let ownerAddress: RemoteToolSessionAddress
  let viewerAddress: RemoteToolSessionAddress
  private var ownerBridge: RemoteToolBridge
  private(set) var viewerBridge: RemoteToolBridge
  private var expiresAt: ContinuousClock.Instant?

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

  mutating func accept(
    _ read: ServerSSHToolRead, elapsed: TimeInterval, now: Date = Date(),
    clockNow: ContinuousClock.Instant = .now
  ) throws {
    guard let event = read.snapshot else {
      expiresAt = clockNow
      ownerBridge.invalidate()
      viewerBridge.invalidate()
      return
    }
    guard event.address == ownerAddress else { throw RemoteToolBridgeError.invalidSnapshot }
    guard let age = read.snapshotAgeMilliseconds, age >= 0,
      let received = read.snapshotReceivedAt, received > 0,
      elapsed >= 0, elapsed.isFinite
    else { throw RemoteToolBridgeError.invalidSnapshot }
    let deadline = clockNow.advanced(by: .seconds(max(0, 15 - Double(age) / 1_000 - elapsed)))
    if event.revision == ownerBridge.snapshot?.revision {
      expiresAt = min(expiresAt ?? deadline, deadline)
      return
    }
    let receivedAt = min(
      Date(timeIntervalSince1970: Double(received) / 1_000),
      now.addingTimeInterval(-Double(age) / 1_000 - elapsed))
    let payload = try JSONEncoder().encode(event)
    try ownerBridge.accept(payload, now: receivedAt)
    try viewerBridge.accept(
      Self.remap(payload, from: ownerAddress, to: viewerAddress), now: receivedAt)
    expiresAt = deadline
  }

  func isFresh(now: Date = Date(), clockNow: ContinuousClock.Instant = .now) -> Bool {
    guard let expiresAt, clockNow < expiresAt else { return false }
    return viewerBridge.snapshot?.isFresh(at: now) == true
  }

  func ownerAction(_ action: RemoteToolActionRequest) throws -> Data {
    guard isFresh() else { throw RemoteToolBridgeError.staleRegistration }
    try viewerBridge.validate(action)
    let data = try Self.remap(
      JSONEncoder().encode(action), from: viewerAddress, to: ownerAddress)
    try ownerBridge.validate(JSONDecoder().decode(RemoteToolActionRequest.self, from: data))
    return data
  }

  func viewerComment(_ frame: RemoteCapabilityFrame) throws -> RemoteNvimCommentRequest {
    guard frame.channel == .remoteTool, frame.messageKind == .request else {
      throw RemoteToolBridgeError.rejected
    }
    let request = try RemoteNvimCommentRequest.decode(frame.payload)
    guard isFresh(), let snapshot = ownerBridge.snapshot,
      request.address.session == ownerAddress,
      snapshot.registrations.contains(where: request.matches)
    else { throw RemoteToolBridgeError.staleRegistration }
    return try RemoteNvimCommentRequest.decode(
      Self.remap(frame.payload, from: ownerAddress, to: viewerAddress))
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
    var consumed: [String: Date] = [:]
    var refreshing = false

    mutating func reserveComment(_ id: String, now: Date = Date()) -> Bool {
      consumed = consumed.filter { now.timeIntervalSince($0.value) < 15 }
      guard consumed[id] == nil else { return false }
      consumed[id] = now
      return true
    }
  }

  public init() {}
}

public struct ManagedSSHRemoteToolOperations: Sendable {
  public let read: @Sendable (ServerSSHConnectionResource, String) async throws -> ServerSSHToolRead
  public let claim:
    @Sendable (ServerSSHConnectionResource, String, String, String) async throws ->
      ServerSSHToolCommentClaim
  public let reply:
    @Sendable (ServerSSHConnectionResource, String, String, String, String?) async throws -> Void
  public let action:
    @Sendable (ServerSSHConnectionResource, String, Data) async throws -> RemoteCapabilityFrame

  public init(
    read:
      @escaping @Sendable (ServerSSHConnectionResource, String) async throws -> ServerSSHToolRead,
    claim:
      @escaping @Sendable (ServerSSHConnectionResource, String, String, String) async throws ->
      ServerSSHToolCommentClaim,
    reply:
      @escaping @Sendable (ServerSSHConnectionResource, String, String, String, String?)
      async throws -> Void,
    action:
      @escaping @Sendable (ServerSSHConnectionResource, String, Data) async throws ->
      RemoteCapabilityFrame
  ) {
    self.read = read
    self.claim = claim
    self.reply = reply
    self.action = action
  }
}
