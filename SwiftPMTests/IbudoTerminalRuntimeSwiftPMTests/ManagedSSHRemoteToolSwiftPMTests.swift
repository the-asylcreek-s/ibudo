import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct ManagedSSHRemoteToolSwiftPMTests {
  @MainActor @Test func idleManagedSSHPollsOnlyPublishToolPresenceChanges() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    var transitions: [Bool] = []
    registry.bindRemoteToolTransitionHandler { _, snapshot in
      transitions.append(snapshot != nil)
    }
    let empty = ServerSSHToolRead(
      snapshot: nil, snapshotReceivedAt: nil, snapshotAgeMilliseconds: nil)
    let bridge = ManagedSSHRemoteToolBridge(resource: resource, sessionID: "session", paneID: pane)
    let registered = ServerSSHToolRead(
      snapshot: RemoteToolSnapshotEvent(
        address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)]),
      snapshotReceivedAt: Int64(Date().timeIntervalSince1970 * 1_000),
      snapshotAgeMilliseconds: 0)

    for read in [empty, empty, registered, registered, empty, empty] {
      registry.bindManagedSSHTools(
        ManagedSSHRemoteToolOperations(
          read: { _, _ in read },
          action: { _, _, _ in throw ServerServiceError.unsupported }))
      await registry.refreshManagedSSHTools(for: pane)
    }

    #expect(transitions == [true, false])
  }

  @MainActor private func readyRegistry(for pane: PaneContentID) throws -> TerminalRuntimeRegistry {
    let registry = TerminalRuntimeRegistry(adapter: RecordingTerminalRuntimeAdapter())
    let generation = SSHCapabilityConnectionGeneration()
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: SSHProcessGeneration(), channel: nil,
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), capabilityEnvironment: [:],
      managedResource: resource)
    registry.sshRemoteCapabilityGenerations[pane] = generation
    let helper = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from:
        Data(
          #"{"generation":"helper","sessionID":"session","state":"ready","capabilities":["control","filesystem.transport","remote_tool.ingress"]}"#
            .utf8))
    registry.sshRemoteCapabilitySnapshots[pane] = SSHRemoteCapabilitySnapshot(
      ownerHelper: helper, paneContentID: pane, generation: generation)
    return registry
  }

  private let resource = ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "server", epoch: "epoch"),
    connectionID: "connection", generation: "generation", terminalID: "owner-terminal",
    profileID: "profile", profileRevision: 1)

  @Test func mapsOnlyExactOwnerAndPreservesFreshnessAcrossViewerReattachment() throws {
    let now = Date()
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    let registration = nvim(bridge.ownerAddress)
    let event = RemoteToolSnapshotEvent(
      address: bridge.ownerAddress, revision: 1, registrations: [registration])
    let read = ServerSSHToolRead(
      snapshot: event,
      snapshotReceivedAt: Int64(now.addingTimeInterval(-20).timeIntervalSince1970 * 1_000),
      snapshotAgeMilliseconds: 20_000)
    try bridge.accept(read, elapsed: 0, now: now)
    let snapshot = try #require(bridge.viewerBridge.snapshot)
    #expect(snapshot.address.paneContentID == "viewer-pane")
    #expect(snapshot.registrations.first?.address.paneContentID == "viewer-pane")
    #expect(!snapshot.isFresh(at: now))
    try bridge.accept(read, elapsed: 0, now: now.addingTimeInterval(10))
    #expect(bridge.viewerBridge.snapshot?.receivedAt == snapshot.receivedAt)
  }

  @Test func rejectsForeignSnapshotAndReversesValidatedActions() throws {
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    let now = Date()
    let registration = nvim(bridge.ownerAddress)
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: RemoteToolSnapshotEvent(
          address: bridge.ownerAddress, revision: 1, registrations: [registration]),
        snapshotReceivedAt: Int64(now.timeIntervalSince1970 * 1_000),
        snapshotAgeMilliseconds: 0), elapsed: 0, now: now)
    let projected = try #require(bridge.viewerBridge.snapshot?.registrations.first)
    let action = RemoteToolActionRequest(
      registration: projected, method: .openNvim, absoluteRemotePath: "/project/file")
    let ownerAction = try JSONDecoder().decode(
      RemoteToolActionRequest.self, from: bridge.ownerAction(action))
    #expect(ownerAction.address == registration.address)
    #expect(throws: RemoteToolBridgeError.unsupportedAction) {
      try bridge.ownerAction(
        RemoteToolActionRequest(
          registration: projected, method: .openNvim, absoluteRemotePath: "/other"))
    }
    let foreign = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session", paneContentID: "foreign-terminal",
      connectionGeneration: "generation")
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(
        ServerSSHToolRead(
          snapshot: RemoteToolSnapshotEvent(address: foreign, revision: 2, registrations: []),
          snapshotReceivedAt: Int64(now.timeIntervalSince1970 * 1_000),
          snapshotAgeMilliseconds: 0), elapsed: 0, now: now)
    }
  }

  @Test func ownerMonotonicAgeWinsOverFutureWallClock() throws {
    let now = Date()
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: RemoteToolSnapshotEvent(
          address: bridge.ownerAddress, revision: 1, registrations: []),
        snapshotReceivedAt: Int64(now.addingTimeInterval(100).timeIntervalSince1970 * 1_000),
        snapshotAgeMilliseconds: 16_000), elapsed: 1, now: now)
    #expect(bridge.viewerBridge.snapshot?.isFresh(at: now) == false)
  }

  @Test func unchangedRevisionCannotReviveAfterWallClockRollback() throws {
    let now = Date()
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    let event = RemoteToolSnapshotEvent(
      address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)])
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: event,
        snapshotReceivedAt: Int64(now.timeIntervalSince1970 * 1_000),
        snapshotAgeMilliseconds: 0), elapsed: 0, now: now)
    let registration = try #require(bridge.viewerBridge.snapshot?.registrations.first)
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: event,
        snapshotReceivedAt: Int64(now.timeIntervalSince1970 * 1_000),
        snapshotAgeMilliseconds: 20_000), elapsed: 0, now: now.addingTimeInterval(10))
    #expect(throws: RemoteToolBridgeError.staleRegistration) {
      try bridge.ownerAction(
        RemoteToolActionRequest(
          registration: registration, method: .openNvim, absoluteRemotePath: "/project/file"))
    }
  }

  private func nvim(_ address: RemoteToolSessionAddress) -> RemoteToolRegistration {
    RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: address, toolKind: .nvim, toolInstanceID: "nvim", toolGeneration: 1),
      registrationID: "registration", registrationGeneration: 1, capabilityID: "capability",
      capabilities: ["nvim.open"], currentFile: "/project/file")
  }
}
