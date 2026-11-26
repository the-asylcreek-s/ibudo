import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct ManagedSSHCopyInventory {
  struct Endpoint: Equatable, Sendable {
    enum State: Sendable { case ready, helperUnavailable, stale }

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
    let panes = workspaceStore.workspaces.lazy.flatMap { $0.tabStore.tabs }.flatMap(\.paneContents)
    let candidates = panes.compactMap {
      pane -> (PaneContentID, String, ServerSSHConnectionResource)? in
      guard let context = Self.managedContext(pane), let resource = context.serverResource
      else { return nil }
      return (pane.id, context.resolvedDisplayLabel, resource)
    }
    guard !candidates.isEmpty else { return [] }
    let owner = try await currentOwner()
    var endpoints: [Endpoint] = []
    for (paneID, label, resource) in candidates where resource.owner.serverID == owner.serverID {
      try validateOwner()
      if resource.owner != owner {
        endpoints.append(Endpoint(
          label: label, owner: owner, paneID: paneID, state: .stale, resource: resource))
        continue
      }
      let snapshot = try? await service.connection(resource)
      try validateOwner()
      guard Self.references(resource, for: paneID, in: workspaceStore) else { continue }
      let state: Endpoint.State
      if let snapshot, Self.isLive(snapshot) {
        state = Self.readySession(snapshot) == nil ? .helperUnavailable : .ready
      } else {
        state = .stale
      }
      endpoints.append(Endpoint(
        label: label, owner: owner, paneID: paneID, state: state, resource: resource))
    }
    return endpoints.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
  }

  func matches(_ paneID: PaneContentID, profileID: UUID) -> Bool {
    guard isCurrent(),
      let resource = Self.managedContext(for: paneID, in: workspaceStore)?.serverResource,
      owner == nil || resource.owner == owner
    else { return false }
    return UUID(uuidString: resource.profileID) == profileID
  }

  func capture(
    _ paneID: PaneContentID, expected: ServerSSHConnectionResource? = nil
  ) async throws -> SSHManagedCopyEndpoint {
    let owner = try await currentOwner()
    guard let context = Self.managedContext(for: paneID, in: workspaceStore),
      let resource = context.serverResource, resource.owner == owner,
      expected == nil || resource == expected
    else { throw SSHFileUploadError.staleSession }
    let snapshot: ServerSSHConnectionSnapshot
    do { snapshot = try await service.connection(resource) } catch {
      try Task.checkCancellation()
      throw SSHFileUploadError.staleSession
    }
    try validateOwner()
    guard Self.references(resource, for: paneID, in: workspaceStore), Self.isLive(snapshot)
    else { throw SSHFileUploadError.staleSession }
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
    managedContext(for: paneID, in: store)?.serverResource == resource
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
