import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// The owner launches and retires connections. This runtime observes and attaches viewers.
@MainActor
final class ManagedSSHConnectionRuntime {
  private struct Viewer {
    let configuration: EffectiveTerminalConfiguration?
  }

  private let service: ServerSSHService
  private let registry: TerminalRuntimeRegistry
  private let workspaceStore: () -> WorkspaceStore
  private let didUpdate: (PaneContentRecord, WorkspaceTabID) -> Void
  private let didPrepare: (PaneContentID) -> Void
  private let didConnect: () -> Void
  private let supportsClose: Bool
  private var viewers: [PaneContentID: Viewer] = [:]
  private var connections: [PaneContentID: ServerSSHConnectionSnapshot] = [:]
  private var owner: ServerIdentity?
  private var observation: Task<Void, Never>?
  private var connecting: Set<PaneContentID> = []

  init(
    service: ServerSSHService, registry: TerminalRuntimeRegistry,
    workspaceStore: @escaping () -> WorkspaceStore,
    didUpdate: @escaping (PaneContentRecord, WorkspaceTabID) -> Void,
    didPrepare: @escaping (PaneContentID) -> Void = { _ in },
    didConnect: @escaping () -> Void = {},
    supportsClose: Bool = true
  ) {
    self.service = service
    self.registry = registry
    self.workspaceStore = workspaceStore
    self.didUpdate = didUpdate
    self.didPrepare = didPrepare
    self.didConnect = didConnect
    self.supportsClose = supportsClose
  }

  func prepare(
    _ pane: PaneContentRecord,
    configuration: EffectiveTerminalConfiguration?
  ) {
    guard pane.sshTerminalContext != nil else { return }
    viewers[pane.id] = Viewer(configuration: configuration)
    if owner != nil { reconcile(pane.id) }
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

  func reconnect(_ paneID: PaneContentID) async -> Bool {
    guard let owner, let context = currentPane(paneID)?.sshTerminalContext,
      connections[paneID]?.isDown ?? true,
      case .profile(let profileID, _, _) = context.launchIdentity,
      connecting.insert(paneID).inserted
    else { return false }
    let generation = connections[paneID]?.resource.generation
    defer { connecting.remove(paneID) }
    do {
      _ = try await service.reconnect(
        paneID: paneID, expectedGeneration: generation, profileID: profileID, owner: owner)
      didConnect()
      return true
    } catch {
      return false
    }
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
      viewers[paneID] = nil
      return
    }
    if context.closePending {
      workspace.tabStore.updateSSHClosePending(false, for: paneID)
    }
    guard let snapshot = connections[paneID],
      case .profile(let profileID, _, _) = context.launchIdentity,
      UUID(uuidString: snapshot.resource.profileID) == profileID
    else {
      if !connecting.contains(paneID) {
        if context.serverResource != nil || registry.managedSSHResource(for: paneID) != nil {
          registry.detachFromLayout(paneID)
        }
        workspace.tabStore.updateSSHServerConnection(resource: nil, pending: nil, for: paneID)
        workspace.tabStore.updateSSHStartupProgress(nil, for: paneID)
        workspace.tabStore.updateSSHTerminalProcessState(.launchFailed, for: paneID)
        publish(paneID, tabID: tabID)
      }
      return
    }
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
