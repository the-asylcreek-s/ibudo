import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct ManagedSSHCopyInventory {
  struct Endpoint: Equatable, Sendable {
    let label: String
    let owner: ServerIdentity
    let paneID: PaneContentID
    let resource: ServerSSHConnectionResource

    var profileID: UUID? { UUID(uuidString: resource.profileID) }
  }

  let service: ServerSSHService
  let workspaceStore: WorkspaceStore
  var owner: ServerIdentity? = nil
  /// A forwarded owner's advertised methods; nil asks the local server at capture.
  var ownerMethods: [String]? = nil
  var isCurrent: @MainActor @Sendable () -> Bool
  /// The pane's own Reconnect action (false when it declines or fails), or nil when none can run now.
  var reconnect: (@MainActor @Sendable (PaneContentID) async -> Bool)? = nil
  /// Whether `reconnect` could run for the pane now; nil when the pane never can.
  var canReconnect: (@MainActor @Sendable (PaneContentID) -> Bool)? = nil

  private static let settlePolls = 40
  private static let settleInterval = Duration.milliseconds(500)

  func endpoints() async throws -> [Endpoint] {
    try validateOwner()
    guard workspaceStore.workspaces.contains(where: {
      $0.tabStore.tabs.contains { $0.paneContents.contains { $0.kind == .sshTerminal } }
    }) else { return [] }
    let owner = try await currentOwner()
    let listing = try await service.connections()
    try validateOwner()
    var endpoints: [Endpoint] = []
    for snapshot in listing.value {
      guard let paneID = snapshot.paneID.map({ PaneContentID($0) }),
        let context = Self.managedContext(for: paneID, in: workspaceStore)
      else { continue }
      // A connection lost to a server restart still names the previous epoch, but its pane can reconnect.
      guard (snapshot.resource.owner == owner && Self.isLive(snapshot))
        || (!snapshot.closed && canReconnect?(paneID) == true)
      else { continue }
      endpoints.append(Endpoint(
        label: context.resolvedDisplayLabel, owner: owner, paneID: paneID,
        resource: snapshot.resource))
    }
    return endpoints.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
  }

  private func liveSnapshot(_ paneID: PaneContentID) async throws -> ServerSSHConnectionSnapshot? {
    let owner = try await currentOwner()
    let listing = try await service.connections()
    try validateOwner()
    return listing.value.first {
      $0.paneID == paneID.rawValue && $0.resource.owner == owner && Self.isLive($0)
    }
  }

  /// Reconnects the pane as its Reconnect button does, then waits for the new connection to be bound to
  /// the pane and its helper to settle, so the caller does not capture the connection it replaces.
  private func reconnected(
    _ paneID: PaneContentID, onReconnect: @MainActor () -> Void
  ) async throws -> ServerSSHConnectionSnapshot {
    onReconnect()
    // The upload picker reports the reconnection result inline.
    let started = await GestureFailurePresenter.$silence.withValue(.all) {
      await reconnect?(paneID) ?? false
    }
    var snapshot = try await liveSnapshot(paneID)
    var polls = 0
    while started, let current = snapshot, polls < Self.settlePolls,
      !Self.isSettled(current, in: workspaceStore, paneID: paneID)
    {
      polls += 1
      try await Task.sleep(for: Self.settleInterval)
      snapshot = try await liveSnapshot(paneID)
    }
    guard let snapshot else { throw SSHFileUploadError.reconnectFailed }
    return snapshot
  }

  func matches(_ paneID: PaneContentID, profileID: UUID) -> Bool {
    guard isCurrent(),
      case .profile(let id, _, _) = Self.managedContext(for: paneID, in: workspaceStore)?.launchIdentity
    else { return false }
    return id == profileID
  }

  /// `onReconnect` lets a pane whose connection is down reconnect (after calling it); without it that is
  /// reported as ended, so merely looking at the pane never starts a connection.
  func capture(
    _ paneID: PaneContentID, onReconnect: (@MainActor () -> Void)? = nil
  ) async throws -> SSHManagedCopyEndpoint {
    guard let context = Self.managedContext(for: paneID, in: workspaceStore)
    else { throw SSHFileUploadError.staleSession }
    let snapshot: ServerSSHConnectionSnapshot
    if let live = try await liveSnapshot(paneID) {
      snapshot = live
    } else {
      guard canReconnect?(paneID) == true else { throw SSHFileUploadError.staleSession }
      guard let onReconnect else { throw SSHFileUploadError.connectionEnded }
      snapshot = try await reconnected(paneID, onReconnect: onReconnect)
    }
    let resource = snapshot.resource
    guard let sessionID = Self.readySession(snapshot) else {
      // Choosing a pane's files asks the owner to restart a helper that gave up; it ignores the request while one is starting.
      try? await service.retryRemoteHelper(resource)
      throw SSHFileUploadError.helperUnavailable
    }
    let methods = try await advertisedMethods()
    let ownerIsCurrent = isCurrent
    return SSHManagedCopyEndpoint(
      paneID: paneID, label: context.resolvedDisplayLabel, resource: resource, sessionID: sessionID,
      supportsFolders: methods.contains("files.mkdir"),
      isCurrent: { [weak workspaceStore] in
        guard ownerIsCurrent(), let workspaceStore else { return false }
        return Self.references(resource, for: paneID, in: workspaceStore)
      },
      filesRequest: { [service] payload in
        guard await ownerIsCurrent() else { throw SSHFileUploadError.staleSession }
        return try await service.filesRequest(payload, resource: resource, sessionID: sessionID)
      },
      transferRequest: { [service] method, payload, beforeSubmit in
        guard await ownerIsCurrent() else { throw SSHFileUploadError.staleSession }
        return try await service.transferRequest(
          resource: resource, sessionID: sessionID, method: method, payload: payload, beforeSubmit: beforeSubmit)
      })
  }

  func advertisedMethods() async throws -> [String] {
    if let ownerMethods { return ownerMethods }
    return try await service.client.verifiedHandshake().info.methods
  }

  private func currentOwner() async throws -> ServerIdentity {
    try validateOwner()
    if let owner { return owner }
    let identity = try await service.identity()
    try validateOwner()
    return identity
  }

  private func validateOwner() throws {
    try Task.checkCancellation()
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
  }

  private static func managedContext(_ pane: PaneContentRecord) -> SSHTerminalPaneContext? {
    guard pane.kind == .sshTerminal, let context = pane.sshTerminalContext else { return nil }
    return context
  }

  private static func managedContext(for paneID: PaneContentID, in store: WorkspaceStore)
    -> SSHTerminalPaneContext?
  {
    guard
      let pane = store.workspace(containingPaneContentID: paneID)?.tabStore.tabs
        .lazy.flatMap(\.paneContents).first(where: { $0.id == paneID })
    else { return nil }
    return managedContext(pane)
  }

  private static func references(
    _ resource: ServerSSHConnectionResource, for paneID: PaneContentID, in store: WorkspaceStore
  ) -> Bool {
    guard let context = managedContext(for: paneID, in: store) else { return false }
    return context.serverResource.map { $0 == resource } ?? true
  }

  private static func isSettled(
    _ snapshot: ServerSSHConnectionSnapshot, in store: WorkspaceStore, paneID: PaneContentID
  ) -> Bool {
    guard references(snapshot.resource, for: paneID, in: store) else { return false }
    return readySession(snapshot) != nil
      || (snapshot.state == .connected && snapshot.helper?.state == "unavailable")
  }

  private static func isLive(_ snapshot: ServerSSHConnectionSnapshot) -> Bool {
    guard !snapshot.closed else { return false }
    switch snapshot.state {
    case .accepted, .starting, .authenticating, .connected: return true
    case .disconnecting, .disconnected, .failed, .lost: return false
    }
  }

  private static func readySession(_ snapshot: ServerSSHConnectionSnapshot) -> String? {
    guard snapshot.state == .connected, let helper = snapshot.helper, helper.state == "ready",
      helper.capabilities?.contains(SSHRemoteHelperCapability.control.rawValue) == true,
      helper.capabilities?.contains(SSHRemoteHelperCapability.filesystemTransport.rawValue) == true
    else { return nil }
    return SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(helper.sessionID)
  }
}

extension IbudoRuntime {
  var managedSSHCopyInventory: ManagedSSHCopyInventory {
    ManagedSSHCopyInventory(
      service: ServerSSHService(client: localServer.client), workspaceStore: workspaceStore,
      isCurrent: { [weak self] in self != nil },
      reconnect: { [weak self] in await self?.terminalRuntimeBootstrap.reconnectSSHPane($0) ?? false },
      canReconnect: { [weak self] in self?.terminalRuntimeBootstrap.canReconnectSSHPane($0) ?? false })
  }
}

extension ForwardedWorkspaceGraph {
  var managedSSHCopyInventory: ManagedSSHCopyInventory {
    let connection = connectionID
    var inventory = ManagedSSHCopyInventory(
      service: managedSSHService, workspaceStore: workspaceStore, owner: handshake.cursor.identity,
      ownerMethods: handshake.info.methods,
      isCurrent: { [weak self] in
        self?.servicesAvailable == true && self?.connectionID == connection
      })
    if isDisplayed, servicesAvailable {
      inventory.reconnect = { [weak self] in await self?.terminalBootstrap.reconnectSSHPane($0) ?? false }
      inventory.canReconnect = { [weak self] in self?.terminalBootstrap.canReconnectSSHPane($0) ?? false }
    }
    return inventory
  }
}

extension TerminalRuntimeRegistry {
  func bindManagedSSHFileTransfers(to service: ServerSSHService) {
    bindManagedSSHFilesRequest { resource, sessionID, payload in
      try await service.filesRequest(payload, resource: resource, sessionID: sessionID)
    }
    bindManagedSSHIndexRequest { resource, sessionID, request in
      try await service.indexRequest(request, resource: resource, sessionID: sessionID)
    }
    bindManagedSSHTransferRequest(
      supportsFolders: {
        let handshake = try? await service.client.verifiedHandshake()
        return handshake?.info.methods.contains("files.mkdir") == true
      },
      { resource, sessionID, method, payload, beforeSubmit in
        try await service.transferRequest(
          resource: resource, sessionID: sessionID, method: method, payload: payload, beforeSubmit: beforeSubmit)
      })
  }
}
