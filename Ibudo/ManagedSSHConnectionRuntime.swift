import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// The owner launches and retires connections. This runtime observes and attaches viewers.
@MainActor
final class ManagedSSHConnectionRuntime {
  private struct Viewer {
    var configuration: EffectiveTerminalConfiguration?
    var bindingTimeout: Task<Void, Never>?
    var bindingTimedOut = false
  }

  private let service: ServerSSHService
  private let registry: TerminalRuntimeRegistry
  private let workspaceStore: () -> WorkspaceStore
  private let didUpdate: (PaneContentRecord, WorkspaceTabID) -> Void
  private let didPrepare: (PaneContentID) -> Void
  private let didConnect: () -> Void
  private let supportsClose: Bool
  private let bindingWait: Duration
  private var viewers: [PaneContentID: Viewer] = [:]
  private var connections: [PaneContentID: ServerSSHConnectionSnapshot] = [:]
  private var owner: ServerIdentity?
  private var observation: Task<Void, Never>?
  private var connecting: Set<PaneContentID> = []
  private var reconnecting: Set<PaneContentID> = []
  var handleCleanExit: ((PaneContentID, ServerSSHConnectionResource) -> Void)?

  init(
    service: ServerSSHService, registry: TerminalRuntimeRegistry,
    workspaceStore: @escaping () -> WorkspaceStore,
    didUpdate: @escaping (PaneContentRecord, WorkspaceTabID) -> Void,
    didPrepare: @escaping (PaneContentID) -> Void = { _ in },
    didConnect: @escaping () -> Void = {},
    supportsClose: Bool = true,
    bindingWait: Duration = .seconds(10)
  ) {
    self.service = service
    self.registry = registry
    self.workspaceStore = workspaceStore
    self.didUpdate = didUpdate
    self.didPrepare = didPrepare
    self.didConnect = didConnect
    self.supportsClose = supportsClose
    self.bindingWait = bindingWait
  }

  func prepare(
    _ pane: PaneContentRecord,
    configuration: EffectiveTerminalConfiguration?
  ) {
    guard pane.sshTerminalContext != nil else { return }
    if viewers[pane.id] == nil {
      viewers[pane.id] = Viewer(configuration: configuration)
    } else {
      viewers[pane.id]?.configuration = configuration
    }
    if owner != nil {
      reconcile(pane.id)
    } else if pane.sshTerminalContext?.serverResource == nil,
      let workspace = workspaceStore().workspace(containingPaneContentID: pane.id),
      let tabID = workspace.workspaceTabID,
      workspace.tabStore.updateManagedSSHBindingState(.awaiting, for: pane.id)
    {
      publish(pane.id, tabID: tabID)
    }
    observe()
  }

  func connect(_ paneID: PaneContentID) async {
    guard let context = currentPane(paneID)?.sshTerminalContext,
      case .profile(let profileID, let revision, _) = context.launchIdentity,
      connecting.insert(paneID).inserted
    else { return }
    defer {
      connecting.remove(paneID)
      if owner != nil { reconcile(paneID) }
    }
    do {
      _ = try await service.connect(paneID: paneID, profileID: profileID, revision: revision)
      didConnect()
    } catch {
      // A lost reply cannot establish that the owner's connection failed.
    }
    observe()
  }

  /// Whether `reconnect` would run now for a pane this runtime views; only viewers are rebound afterwards.
  func canReconnect(_ paneID: PaneContentID) -> Bool {
    viewers[paneID] != nil && reconnectTarget(paneID) != nil
  }

  private func reconnectTarget(_ paneID: PaneContentID) -> (owner: ServerIdentity, profileID: UUID)? {
    guard let owner, let context = currentPane(paneID)?.sshTerminalContext,
      connections[paneID].map({ $0.isDown && !$0.exitedCleanly }) ?? bindingIsMissing(for: paneID),
      case .profile(let profileID, _, _) = context.launchIdentity
    else { return nil }
    return (owner, profileID)
  }

  func reconnect(_ paneID: PaneContentID) async -> Bool {
    guard let target = reconnectTarget(paneID), reconnecting.insert(paneID).inserted
    else { return false }
    let generation = connections[paneID]?.resource.generation
    defer { reconnecting.remove(paneID) }
    do {
      _ = try await service.reconnect(
        paneID: paneID, expectedGeneration: generation, profileID: target.profileID,
        owner: target.owner)
      didConnect()
      return true
    } catch {
      return false
    }
  }

  private func bindingIsMissing(for paneID: PaneContentID) -> Bool {
    viewers[paneID]?.bindingTimedOut == true && !connecting.contains(paneID)
  }

  func isCurrentCleanExit(_ paneID: PaneContentID, resource: ServerSSHConnectionResource) -> Bool {
    guard let snapshot = connections[paneID], snapshot.exitedCleanly, snapshot.resource == resource,
      let context = currentPane(paneID)?.sshTerminalContext
    else { return false }
    return !context.closePending && context.serverResource == resource
  }

  private func observe() {
    guard observation == nil, !viewers.isEmpty else { return }
    observation = Task { [weak self, service] in
      while !Task.isCancelled {
        do {
          let listing = try await service.connections()
          try Task.checkCancellation()
          self?.apply(listing)
          let cursor = listing.cursor
          while !Task.isCancelled {
            let next = try await service.client.waitForChanges(after: cursor, domains: [.sshConnections])
            if next != cursor { break }
          }
        } catch {
          if Task.isCancelled { return }
          // A transport failure is not a process transition. Re-establish the observation.
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }

  private func apply(_ listing: ServerServiceResult<[ServerSSHConnectionSnapshot]>) {
    owner = listing.cursor.identity
    connections = [:]
    for snapshot in listing.value where !snapshot.closed {
      guard let paneID = snapshot.paneID else { continue }
      connections[PaneContentID(paneID)] = snapshot
    }
    for paneID in Array(viewers.keys) {
      reconcile(paneID)
    }
  }

  private func reconcile(_ paneID: PaneContentID) {
    guard let owner, let viewer = viewers[paneID],
      let pane = currentPane(paneID), let context = pane.sshTerminalContext,
      let workspace = workspaceStore().workspace(containingPaneContentID: paneID),
      let tabID = workspace.workspaceTabID
    else {
      viewers.removeValue(forKey: paneID)?.bindingTimeout?.cancel()
      return
    }
    if context.closePending {
      workspace.tabStore.updateSSHClosePending(false, for: paneID)
    }
    guard let snapshot = connections[paneID],
      case .profile(let profileID, _, _) = context.launchIdentity,
      UUID(uuidString: snapshot.resource.profileID) == profileID
    else {
      if context.serverResource != nil || registry.managedSSHResource(for: paneID) != nil {
        registry.detachFromLayout(paneID)
      }
      if !viewer.bindingTimedOut, viewer.bindingTimeout == nil {
        viewers[paneID]?.bindingTimeout = Task { [weak self, bindingWait] in
          do { try await Task.sleep(for: bindingWait) } catch { return }
          guard let self, viewers[paneID] != nil else { return }
          viewers[paneID]?.bindingTimedOut = true
          viewers[paneID]?.bindingTimeout = nil
          reconcile(paneID)
        }
      }
      if workspace.tabStore.updateManagedSSHBindingState(
        bindingIsMissing(for: paneID) ? .missing : .awaiting, for: paneID)
      {
        publish(paneID, tabID: tabID)
      }
      return
    }
    viewer.bindingTimeout?.cancel()
    viewers[paneID]?.bindingTimeout = nil
    viewers[paneID]?.bindingTimedOut = false
    workspace.tabStore.updateManagedSSHBindingState(nil, for: paneID)
    let resource = snapshot.resource
    let attached = registry.managedSSHResource(for: paneID)
    if attached != resource {
      // A down process can have already cleared its capability binding while
      // leaving the old terminal renderer alive to show the failure.
      if attached != nil || context.serverResource != resource {
        registry.detachFromLayout(paneID)
      }
      registry.discardDestroyedEntry(paneID)
      if resource.owner == owner, snapshot.state != .accepted, snapshot.state != .starting,
        !snapshot.isDown
      {
        _ = registry.prepareManagedSSHTerminal(ManagedSSHTerminalPreparationRequest(
          workspaceTabID: tabID, paneContentID: paneID, paneIndex: pane.displayIndex,
          launchIdentity: context.launchIdentity, resource: resource,
          effectiveConfiguration: viewer.configuration))
        didPrepare(paneID)
      }
    }
    workspace.tabStore.updateSSHServerConnection(resource: resource, pending: nil, for: paneID)
    registry.applyManagedSSHConnection(snapshot, for: paneID)
    workspace.tabStore.updateSSHTerminalProcessState(snapshot.processState, for: paneID)
    publish(paneID, tabID: tabID)
    if snapshot.exitedCleanly {
      // Preparation can run during layout install. Let it finish before drafting an exit.
      DispatchQueue.main.async { [weak self] in
        guard let self, isCurrentCleanExit(paneID, resource: resource) else { return }
        handleCleanExit?(paneID, resource)
      }
    }
    if snapshot.helper?.state == "ready" {
      Task { await registry.refreshManagedSSHTools(for: paneID) }
    }
  }

  private func currentPane(_ paneID: PaneContentID) -> PaneContentRecord? {
    workspaceStore().workspace(containingPaneContentID: paneID)?.tabStore.tabs
      .lazy.flatMap(\.paneContents).first { $0.id == paneID }
  }

  private func publish(_ paneID: PaneContentID, tabID: WorkspaceTabID) {
    if let pane = currentPane(paneID) { didUpdate(pane, tabID) }
  }

  func cancelPreparations() {
    observation?.cancel()
    observation = nil
    for viewer in viewers.values { viewer.bindingTimeout?.cancel() }
    viewers.removeAll()
    connections.removeAll()
    owner = nil
  }

  func managedPaneIDs(in paneIDs: Set<PaneContentID>) -> Set<PaneContentID> {
    Set(paneIDs.filter { currentPane($0)?.sshTerminalContext != nil })
  }

  // Explicit layout actions retain their close preflight. The committed layout
  // change itself tells the server to retire the connection.
  func close(paneIDs: Set<PaneContentID>) async throws {
    guard supportsClose else { throw CloseFailure.unsupported }
  }

  enum CloseFailure: Error {
    case unsupported

    var code: String { "managed_ssh_close_unsupported" }
    var message: String { "The owning server cannot retire the SSH connection. The layout was kept." }
  }
}
