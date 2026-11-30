import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// Persists the original operation before submit and the exact resource before attachment.
@MainActor
final class ManagedSSHConnectionRuntime {
  private let service: ServerSSHService
  private let registry: TerminalRuntimeRegistry
  private let workspaceStore: () -> WorkspaceStore
  private let persist: () async -> Bool
  private let didUpdate: (PaneContentRecord, WorkspaceTabID) -> Void
  private let didPrepare: (PaneContentID) -> Void
  /// The owner accepted a new connection, which also records the profile's launch time.
  private let didConnect: () -> Void
  private let supportsClose: Bool
  private var tasks: [PaneContentID: Task<Void, Never>] = [:]
  private var acknowledgedResourceCloses: Set<ServerSSHConnectionResource> = []
  private var acknowledgedPendingCloses: Set<ServerSSHPendingConnection> = []

  init(
    service: ServerSSHService, registry: TerminalRuntimeRegistry,
    workspaceStore: @escaping () -> WorkspaceStore, persist: @escaping () async -> Bool,
    didUpdate: @escaping (PaneContentRecord, WorkspaceTabID) -> Void,
    didPrepare: @escaping (PaneContentID) -> Void = { _ in },
    didConnect: @escaping () -> Void = {},
    supportsClose: Bool = true
  ) {
    self.service = service
    self.registry = registry
    self.workspaceStore = workspaceStore
    self.persist = persist
    self.didUpdate = didUpdate
    self.didPrepare = didPrepare
    self.didConnect = didConnect
    self.supportsClose = supportsClose
  }

  func prepare(
    _ pane: PaneContentRecord, in _: WorkspaceTabID, isRestored: Bool,
    configuration: EffectiveTerminalConfiguration?
  ) {
    guard tasks[pane.id] == nil, let context = pane.sshTerminalContext else { return }
    tasks[pane.id] = Task { [weak self] in
      guard let self else { return }
      defer { tasks[pane.id] = nil }
      do {
        try Task.checkCancellation()
        if context.closePending {
          guard supportsClose else { throw CloseFailure.unsupported }
          try await closeConnection(context)
          try Task.checkCancellation()
          registry.clearManagedSSHProjection(for: pane.id, reason: .connectionEnded)
          workspaceStore().workspace(containingPaneContentID: pane.id)?.tabStore
            .updateSSHTerminalProcessState(.exited, for: pane.id)
          publish(pane.id)
          return
        }
        let snapshot: ServerSSHConnectionSnapshot
        var pending = context.pendingServerConnection
        if let resource = context.serverResource {
          snapshot = try await service.connection(resource)
        } else if let operation = pending {
          snapshot = try await service.pendingConnectionResult(operation)
        } else {
          guard !isRestored, case .profile(let profileID, let revision, _) = context.launchIdentity
          else { throw PreparationError.missingResource }
          snapshot = try await service.connect(profileID: profileID, revision: revision) {
            [weak self] operation in
            try Task.checkCancellation()
            guard let self else { throw PreparationError.missingPane }
            try await self.recordPending(operation, paneID: pane.id)
          }
          didConnect()
          pending = currentPane(pane.id)?.sshTerminalContext?.pendingServerConnection
        }
        try Task.checkCancellation()
        guard currentPane(pane.id)?.sshTerminalContext?.closePending != true else {
          throw CancellationError()
        }
        guard case .profile(let profileID, let revision, _) = context.launchIdentity,
          UUID(uuidString: snapshot.resource.profileID) == profileID,
          snapshot.resource.profileRevision == revision.rawValue
        else { throw PreparationError.resourceMismatch }
        if context.serverResource == nil, currentPane(pane.id) != nil {
          try await recordResource(snapshot.resource, paneID: pane.id)
        }
        try Task.checkCancellation()
        guard let saved = currentPane(pane.id)?.sshTerminalContext else {
          _ = try await service.closeConnection(snapshot.resource)
          if let pending { try await service.releaseConnectionReceipt(pending) }
          return
        }
        let expectedResource = context.serverResource ?? snapshot.resource
        guard saved.serverResource == expectedResource else { throw CancellationError() }
        // The saved resource replaces the receipt, also when a close is already pending.
        if context.serverResource == nil, let pending {
          try await service.releaseConnectionReceipt(pending)
        }
        try Task.checkCancellation()
        guard let current = currentPane(pane.id)?.sshTerminalContext,
          !current.closePending, current.serverResource == expectedResource,
          let currentTabID = workspaceStore().workspace(containingPaneContentID: pane.id)?.workspaceTabID
        else { throw CancellationError() }
        let result = registry.prepareManagedSSHTerminal(
          ManagedSSHTerminalPreparationRequest(
            workspaceTabID: currentTabID, paneContentID: pane.id, paneIndex: pane.displayIndex,
            launchIdentity: context.launchIdentity, resource: snapshot.resource,
            effectiveConfiguration: configuration))
        guard result.failureCode == nil else { throw PreparationError.viewerUnavailable }
        didPrepare(pane.id)
        registry.applyManagedSSHConnection(snapshot, for: pane.id)
        await registry.refreshManagedSSHTools(for: pane.id)
        while !Task.isCancelled, currentPane(pane.id) != nil {
          try await Task.sleep(for: .milliseconds(500))
          let updated: ServerSSHConnectionSnapshot
          do {
            updated = try await service.connection(snapshot.resource)
          } catch let error as ServerServiceError
            where Self.readWentUnanswered(error)
          {
            // A lost reply says nothing about the connection the server still holds.
            // Observe this exact resource until it ends or the pane closes.
            continue
          }
          try Task.checkCancellation()
          registry.applyManagedSSHConnection(updated, for: pane.id)
          await registry.refreshManagedSSHTools(for: pane.id)
          if updated.closed || [.disconnected, .failed, .lost].contains(updated.state) { return }
        }
      } catch {
        if Task.isCancelled || error is CancellationError {
          if currentPane(pane.id)?.sshTerminalContext?.closePending == true {
            registry.clearManagedSSHProjection(for: pane.id, reason: .connectionCancelled)
          }
          return
        }
        registry.recordManagedSSHPreparationFailure(for: pane.id)
        if let owner = workspaceStore().workspace(containingPaneContentID: pane.id) {
          owner.tabStore.updateSSHTerminalProcessState(.launchFailed, for: pane.id)
          publish(pane.id)
        }
      }
    }
    if !isRestored, !context.closePending, context.serverResource == nil,
      context.pendingServerConnection == nil, case .profile = context.launchIdentity
    {
      registry.beginManagedSSHPreparation(for: pane.id)
    }
  }

  private static func readWentUnanswered(_ error: ServerServiceError) -> Bool {
    switch error {
    case .timeout, .disconnected, .transport: true
    default: false
    }
  }

  func cancelPreparations() {
    for task in tasks.values { task.cancel() }
  }

  func waitForCancelledPreparations() async {
    for task in Array(tasks.values) where task.isCancelled { await task.value }
  }

  func managedPaneIDs(in paneIDs: Set<PaneContentID>) -> Set<PaneContentID> {
    Set(paneIDs.filter { currentPane($0)?.sshTerminalContext != nil })
  }

  /// Explicit pane/tab/workspace close only. App termination leaves owner resources running.
  func close(paneIDs: Set<PaneContentID>) async throws {
    guard supportsClose else { throw CloseFailure.unsupported }
    do {
      try await recordClosePending(paneIDs)
      for paneID in paneIDs {
        let task = tasks[paneID]
        task?.cancel()
        await task?.value
        guard let context = currentPane(paneID)?.sshTerminalContext else { continue }
        guard context.closePending else { throw PreparationError.persistenceUnavailable }
        try await closeConnection(context)
      }
    } catch PreparationError.persistenceUnavailable {
      throw CloseFailure.persistenceUnavailable
    } catch ServerServiceError.staleIdentity {
      throw CloseFailure.ownerChanged
    } catch ServerServiceError.invalidResponse {
      throw CloseFailure.invalidResponse
    }
  }

  enum CloseFailure: Error {
    case unsupported, persistenceUnavailable, ownerChanged, invalidResponse

    var code: String {
      switch self {
      case .unsupported: "managed_ssh_close_unsupported"
      case .persistenceUnavailable: "managed_ssh_close_persistence_failed"
      case .ownerChanged: "managed_ssh_close_owner_changed"
      case .invalidResponse: "managed_ssh_close_invalid_response"
      }
    }

    var message: String {
      switch self {
      case .unsupported: "The owning server does not support closing SSH connections. The layout was kept."
      case .persistenceUnavailable: "The SSH close intent could not be saved. The layout was kept."
      case .ownerChanged:
        "The SSH owner could not verify the original session. The layout was kept."
      case .invalidResponse:
        "The SSH owner returned an invalid close response. The layout was kept."
      }
    }
  }

  private func closeConnection(_ context: SSHTerminalPaneContext) async throws {
    if let resource = context.serverResource {
      guard !acknowledgedResourceCloses.contains(resource) else { return }
      try await service.closeConnectionForRemoval(resource)
      acknowledgedResourceCloses.insert(resource)
    } else if let pending = context.pendingServerConnection {
      guard !acknowledgedPendingCloses.contains(pending) else { return }
      try await service.closePendingConnection(pending)
      acknowledgedPendingCloses.insert(pending)
    }
  }

  private func recordClosePending(_ paneIDs: Set<PaneContentID>) async throws {
    var previous: [PaneContentID: Bool] = [:]
    for paneID in paneIDs {
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let context = currentPane(paneID)?.sshTerminalContext
      else { continue }
      previous[paneID] = context.closePending
      owner.tabStore.updateSSHClosePending(true, for: paneID)
    }
    guard !previous.isEmpty else { return }
    guard await persist() else {
      for (paneID, closePending) in previous {
        workspaceStore().workspace(containingPaneContentID: paneID)?.tabStore
          .updateSSHClosePending(closePending, for: paneID)
      }
      throw PreparationError.persistenceUnavailable
    }
    for paneID in previous.keys { publish(paneID) }
  }

  private func recordPending(_ operation: ServerSSHPendingConnection, paneID: PaneContentID) async throws
  {
    guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
      let previous = currentPane(paneID)?.sshTerminalContext, !previous.closePending,
      owner.tabStore.updateSSHServerConnection(resource: nil, pending: operation, for: paneID)
    else { throw PreparationError.missingPane }
    guard await persist() else {
      if currentPane(paneID)?.sshTerminalContext?.pendingServerConnection == operation {
        workspaceStore().workspace(containingPaneContentID: paneID)?.tabStore
          .updateSSHServerConnection(
            resource: previous.serverResource, pending: previous.pendingServerConnection,
            for: paneID)
      }
      throw PreparationError.persistenceUnavailable
    }
    guard let current = currentPane(paneID)?.sshTerminalContext, !current.closePending,
      current.pendingServerConnection == operation
    else { throw CancellationError() }
    publish(paneID)
  }

  private func recordResource(_ resource: ServerSSHConnectionResource, paneID: PaneContentID) async throws
  {
    guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
      let previous = currentPane(paneID)?.sshTerminalContext,
      owner.tabStore.updateSSHServerConnection(resource: resource, pending: nil, for: paneID)
    else { throw PreparationError.missingPane }
    guard await persist() else {
      if currentPane(paneID)?.sshTerminalContext?.serverResource == resource {
        workspaceStore().workspace(containingPaneContentID: paneID)?.tabStore
          .updateSSHServerConnection(
            resource: previous.serverResource, pending: previous.pendingServerConnection,
            for: paneID)
      }
      throw PreparationError.persistenceUnavailable
    }
    if let current = currentPane(paneID)?.sshTerminalContext, !current.closePending,
      current.serverResource == resource
    {
      publish(paneID)
    }
  }

  private func currentPane(_ paneID: PaneContentID) -> PaneContentRecord? {
    workspaceStore().workspace(containingPaneContentID: paneID)?.tabStore.tabs
      .lazy.flatMap(\.paneContents).first { $0.id == paneID }
  }

  private func publish(_ paneID: PaneContentID) {
    guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID, let pane = currentPane(paneID)
    else { return }
    didUpdate(pane, tabID)
  }

  private enum PreparationError: Error {
    case missingResource, resourceMismatch, missingPane, persistenceUnavailable, viewerUnavailable
  }
}
