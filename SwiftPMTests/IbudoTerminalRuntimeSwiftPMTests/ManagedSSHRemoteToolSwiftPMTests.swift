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
    let empty = ServerSSHToolRead(snapshot: nil)
    let bridge = ManagedSSHRemoteToolBridge(resource: resource, sessionID: "session", paneID: pane)
    let registered = ServerSSHToolRead(
      snapshot: RemoteToolSnapshotEvent(
        address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)]))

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
      processGeneration: SSHProcessGeneration(managed: resource),
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), managedResource: resource)
    registry.sshRemoteCapabilityGenerations[pane] = generation
    registry.sshRemoteCapabilitySnapshots[pane] = try readyCapability(for: pane, generation)
    return registry
  }

  private func readyCapability(
    for pane: PaneContentID, _ generation: SSHCapabilityConnectionGeneration
  ) throws -> SSHRemoteCapabilitySnapshot {
    let helper = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from:
        Data(
          #"{"generation":"helper","sessionID":"session","state":"ready","capabilities":["control","filesystem.transport","remote_tool.ingress"]}"#
            .utf8))
    return SSHRemoteCapabilitySnapshot(
      ownerHelper: helper, paneContentID: pane, generation: generation)
  }

  private let resource = ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "server", epoch: "epoch"),
    connectionID: "connection", generation: "generation", terminalID: "owner-terminal",
    profileID: "profile", profileRevision: 1)

  @Test func mapsOwnerSnapshotToTheViewerPaneAndKeepsItOnAnUnchangedRevision() throws {
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    let read = ServerSSHToolRead(
      snapshot: RemoteToolSnapshotEvent(
        address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)]))
    try bridge.accept(read)
    let snapshot = try #require(bridge.viewerBridge.snapshot)
    #expect(snapshot.address.paneContentID == "viewer-pane")
    #expect(snapshot.registrations.first?.address.paneContentID == "viewer-pane")
    #expect(bridge.isLive)
    try bridge.accept(read)
    #expect(bridge.viewerBridge.snapshot == snapshot)
  }

  @Test func rejectsForeignSnapshotAndReversesValidatedActions() throws {
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    let registration = nvim(bridge.ownerAddress)
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: RemoteToolSnapshotEvent(
          address: bridge.ownerAddress, revision: 1, registrations: [registration])))
    let projected = try #require(bridge.viewerBridge.snapshot?.registrations.first)
    let action = RemoteToolActionRequest(
      registration: projected, method: .openNvim, absoluteRemotePath: "/outside/file")
    let ownerAction = try JSONDecoder().decode(
      RemoteToolActionRequest.self, from: bridge.ownerAction(action))
    #expect(ownerAction.address == registration.address)
    #expect(ownerAction.absoluteRemotePath == "/outside/file")
    let foreign = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session", paneContentID: "foreign-terminal",
      connectionGeneration: "generation")
    #expect(throws: RemoteToolBridgeError.invalidSnapshot) {
      try bridge.accept(
        ServerSSHToolRead(
          snapshot: RemoteToolSnapshotEvent(address: foreign, revision: 2, registrations: [])))
    }
  }

  @Test func aSnapshotStaysLiveUntilANilReadInvalidatesIt() throws {
    var bridge = ManagedSSHRemoteToolBridge(
      resource: resource, sessionID: "session", paneID: "viewer-pane")
    #expect(!bridge.isLive)
    try bridge.accept(
      ServerSSHToolRead(
        snapshot: RemoteToolSnapshotEvent(
          address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)])))
    let registration = try #require(bridge.viewerBridge.snapshot?.registrations.first)
    let action = RemoteToolActionRequest(
      registration: registration, method: .openNvim, absoluteRemotePath: "/project/file")
    _ = try bridge.ownerAction(action)
    try bridge.accept(ServerSSHToolRead(snapshot: nil))
    #expect(!bridge.isLive)
    #expect(throws: RemoteToolBridgeError.staleRegistration) { try bridge.ownerAction(action) }
  }

  @MainActor @Test func requestsDuringOneReadAreServedByExactlyOneMoreRead() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let gate = ReadGate()
    registry.bindManagedSSHTools(
      ManagedSSHRemoteToolOperations(
        read: { _, _ in await gate.read() },
        action: { _, _, _ in throw ServerServiceError.unsupported }))

    let first = Task { @MainActor in await registry.refreshManagedSSHTools(for: pane) }
    let deadline = ContinuousClock.now + .seconds(10)
    while await gate.reads < 1, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    for _ in 0..<3 { await registry.refreshManagedSSHTools(for: pane) }
    await gate.release()
    await first.value

    #expect(await gate.reads == 2)
    await registry.refreshManagedSSHTools(for: pane)
    #expect(await gate.reads == 3)
  }

  @MainActor @Test func aCapabilityNotReadyWhenAReadEndsDoesNotStopLaterRefreshes() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let ready = try #require(registry.sshRemoteCapabilitySnapshots[pane])
    let gate = ReadGate()
    registry.bindManagedSSHTools(
      ManagedSSHRemoteToolOperations(
        read: { _, _ in await gate.read() },
        action: { _, _, _ in throw ServerServiceError.unsupported }))

    let first = Task { @MainActor in await registry.refreshManagedSSHTools(for: pane) }
    let deadline = ContinuousClock.now + .seconds(10)
    while await gate.reads < 1, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    registry.sshRemoteCapabilitySnapshots[pane] = nil
    await gate.release()
    await first.value
    registry.sshRemoteCapabilitySnapshots[pane] = ready

    await registry.refreshManagedSSHTools(for: pane)
    #expect(await gate.reads == 2)
  }

  @MainActor @Test func aPendingReadAfterANewCapabilityGenerationPublishesItsSnapshot() async throws
  {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let bridge = ManagedSSHRemoteToolBridge(resource: resource, sessionID: "session", paneID: pane)
    let gate = ReadGate(
      response: ServerSSHToolRead(
        snapshot: RemoteToolSnapshotEvent(
          address: bridge.ownerAddress, revision: 1, registrations: [nvim(bridge.ownerAddress)])))
    registry.bindManagedSSHTools(
      ManagedSSHRemoteToolOperations(
        read: { _, _ in await gate.read() },
        action: { _, _, _ in throw ServerServiceError.unsupported }))

    let first = Task { @MainActor in await registry.refreshManagedSSHTools(for: pane) }
    let deadline = ContinuousClock.now + .seconds(10)
    while await gate.reads < 1, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    let newer = SSHCapabilityConnectionGeneration()
    registry.sshRemoteCapabilityGenerations[pane] = newer
    registry.sshRemoteCapabilitySnapshots[pane] = try readyCapability(for: pane, newer)
    await registry.refreshManagedSSHTools(for: pane)
    await gate.release()
    await first.value

    #expect(await gate.reads == 2)
    #expect(registry.remoteToolSnapshots[pane] != nil)
  }

  @Test func toolReadDecodesWithAndWithoutTheToolsRevision() throws {
    let with = try JSONDecoder().decode(ServerSSHToolRead.self, from: Data(#"{"toolsRevision":9}"#.utf8))
    #expect(with.toolsRevision == 9)
    #expect(with.snapshot == nil)
    let without = try JSONDecoder().decode(ServerSSHToolRead.self, from: Data("{}".utf8))
    #expect(without.toolsRevision == nil)
  }

  @MainActor @Test func theToolsTargetFollowsTheLastSuccessfulRead() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let reads = ScriptedReads([.success(5), .success(8), .failure, .success(nil)])
    registry.bindManagedSSHTools(reads.operations)
    #expect(registry.managedSSHToolsTarget(for: pane) == nil)

    #expect(await registry.refreshManagedSSHTools(for: pane))
    #expect(registry.managedSSHToolsTarget(for: pane)?.terminalID == "owner-terminal")
    #expect(registry.managedSSHToolsTarget(for: pane)?.after == 5)
    #expect(await registry.refreshManagedSSHTools(for: pane))
    #expect(registry.managedSSHToolsTarget(for: pane)?.after == 8)

    let failed = await registry.refreshManagedSSHTools(for: pane)
    #expect(!failed)
    #expect(registry.managedSSHToolsTarget(for: pane)?.after == 8, "A failed read keeps the cursor")
    #expect(registry.remoteToolSnapshots[pane] == nil)

    #expect(await registry.refreshManagedSSHTools(for: pane))
    #expect(
      registry.managedSSHToolsTarget(for: pane) == nil,
      "A server that reports no revision leaves nothing to watch")
  }

  @MainActor @Test func aFirstReadWithoutARevisionOrWithAFailureLeavesNoTarget() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let reads = ScriptedReads([.failure, .success(nil)])
    registry.bindManagedSSHTools(reads.operations)
    #expect(!(await registry.refreshManagedSSHTools(for: pane)))
    #expect(registry.managedSSHToolsTarget(for: pane) == nil)
    #expect(await registry.refreshManagedSSHTools(for: pane))
    #expect(registry.managedSSHToolsTarget(for: pane) == nil)
  }

  @MainActor @Test func aSessionChangeOrAnUnreadyCapabilityDropsTheTarget() async throws {
    let pane: PaneContentID = "viewer-pane"
    let registry = try readyRegistry(for: pane)
    let ready = try #require(registry.sshRemoteCapabilitySnapshots[pane])
    registry.bindManagedSSHTools(ScriptedReads([.success(5)]).operations)
    await registry.refreshManagedSSHTools(for: pane)
    #expect(registry.managedSSHToolsTarget(for: pane) != nil)

    registry.sshRemoteCapabilitySnapshots[pane] = nil
    #expect(registry.managedSSHToolsTarget(for: pane) == nil)
    registry.sshRemoteCapabilitySnapshots[pane] = ready
    #expect(registry.managedSSHToolsTarget(for: pane) != nil)

    registry.clearManagedSSHRemoteTools(for: pane)
    #expect(registry.managedSSHToolsTarget(for: pane) == nil, "A recreated state starts without a cursor")
    await registry.refreshManagedSSHTools(for: pane)
    #expect(registry.managedSSHToolsTarget(for: pane)?.after == 5)
  }

  private func nvim(_ address: RemoteToolSessionAddress) -> RemoteToolRegistration {
    RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: address, toolKind: .nvim, toolInstanceID: "nvim", toolGeneration: 1),
      registrationID: "registration", registrationGeneration: 1, capabilityID: "capability",
      capabilities: ["nvim.open"], currentFile: "/project/file")
  }
}

/// Holds the first read until released; later reads return at once.
private actor ReadGate {
  private let response: ServerSSHToolRead
  private(set) var reads = 0
  private var held: CheckedContinuation<Void, Never>?
  private var released = false

  init(response: ServerSSHToolRead = ServerSSHToolRead(snapshot: nil)) {
    self.response = response
  }

  func read() async -> ServerSSHToolRead {
    reads += 1
    if reads == 1, !released { await withCheckedContinuation { held = $0 } }
    return response
  }

  func release() {
    released = true
    held?.resume()
    held = nil
  }
}

/// Replays reads in order; the last one repeats. `.success(nil)` reads without a revision.
private final class ScriptedReads: @unchecked Sendable {
  enum Step { case success(UInt64?), failure }
  private let lock = NSLock()
  private var steps: [Step]

  init(_ steps: [Step]) { self.steps = steps }

  var operations: ManagedSSHRemoteToolOperations {
    ManagedSSHRemoteToolOperations(
      read: { [self] _, _ in
        switch next() {
        case .success(let revision): return ServerSSHToolRead(snapshot: nil, toolsRevision: revision)
        case .failure: throw ServerServiceError.unsupported
        }
      },
      action: { _, _, _ in throw ServerServiceError.unsupported })
  }

  private func next() -> Step {
    lock.withLock { steps.count > 1 ? steps.removeFirst() : steps[0] }
  }
}
