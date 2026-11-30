import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct ManagedSSHCopyInventory {
  struct Endpoint: Equatable, Sendable {
    enum State: Sendable { case ready, helperUnavailable }

    let label: String
    let owner: ServerIdentity
    let paneID: PaneContentID
    let state: State
    let resource: ServerSSHConnectionResource

    var profileID: UUID? { UUID(uuidString: resource.profileID) }
  }

  let service: ServerSSHService
  let workspaceStore: WorkspaceStore
  var owner: ServerIdentity? = nil
  var isCurrent: @MainActor @Sendable () -> Bool

  func endpoints() async throws -> [Endpoint] {
    try validateOwner()
    guard workspaceStore.workspaces.contains(where: {
      $0.tabStore.tabs.contains { $0.paneContents.contains { $0.kind == .sshTerminal } }
    }) else { return [] }
    let owner = try await currentOwner()
    let listing = try await service.connections()
    try validateOwner()
    var endpoints: [Endpoint] = []
    for snapshot in listing.value where snapshot.resource.owner == owner && Self.isLive(snapshot) {
      guard let paneID = snapshot.paneID.map({ PaneContentID($0) }),
        let context = Self.managedContext(for: paneID, in: workspaceStore)
      else { continue }
      let state: Endpoint.State = Self.readySession(snapshot) == nil ? .helperUnavailable : .ready
      endpoints.append(Endpoint(
        label: context.resolvedDisplayLabel, owner: owner, paneID: paneID, state: state,
        resource: snapshot.resource))
    }
    return endpoints.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
  }

  func matches(_ paneID: PaneContentID, profileID: UUID) -> Bool {
    guard isCurrent(),
      case .profile(let id, _, _) = Self.managedContext(for: paneID, in: workspaceStore)?.launchIdentity
    else { return false }
    return id == profileID
  }

  func capture(
    _ paneID: PaneContentID, expected: ServerSSHConnectionResource? = nil
  ) async throws -> SSHManagedCopyEndpoint {
    let owner = try await currentOwner()
    let listing = try await service.connections()
    try validateOwner()
    guard let context = Self.managedContext(for: paneID, in: workspaceStore),
      let snapshot = listing.value.first(where: { $0.paneID == paneID.rawValue }),
      snapshot.resource.owner == owner, expected == nil || snapshot.resource == expected,
      Self.isLive(snapshot)
    else { throw SSHFileUploadError.staleSession }
    let resource = snapshot.resource
    guard let sessionID = Self.readySession(snapshot) else {
      throw SSHFileUploadError.helperUnavailable
    }
    let ownerIsCurrent = isCurrent
    return SSHManagedCopyEndpoint(
      paneID: paneID, label: context.resolvedDisplayLabel, resource: resource, sessionID: sessionID,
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
    guard pane.kind == .sshTerminal, let context = pane.sshTerminalContext, !context.closePending
    else { return nil }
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
      isCurrent: { [weak self] in self != nil })
  }
}

extension ForwardedWorkspaceGraph {
  var managedSSHCopyInventory: ManagedSSHCopyInventory {
    ManagedSSHCopyInventory(
      service: managedSSHService, workspaceStore: workspaceStore, owner: handshake.cursor.identity,
      isCurrent: { [weak self] in self?.servicesAvailable == true })
  }
}

extension TerminalRuntimeRegistry {
  func bindManagedSSHFileTransfers(to service: ServerSSHService) {
    bindManagedSSHFilesRequest { resource, sessionID, payload in
      try await service.filesRequest(payload, resource: resource, sessionID: sessionID)
    }
    bindManagedSSHTransferRequest { resource, sessionID, method, payload, beforeSubmit in
      try await service.transferRequest(
        resource: resource, sessionID: sessionID, method: method, payload: payload, beforeSubmit: beforeSubmit)
    }
  }
}
