import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import os

@MainActor @Observable
final class RemoteServersRuntime {
  enum ActionTarget: Sendable {
    case local
    case forwarded(ForwardedWorkspaceGraph)
  }

  @TaskLocal nonisolated static var actionTarget: ActionTarget?

  static let appWideActionIDs: Set<ActionID> = [
    "command_palette.open", "settings.open", "settings.get", "settings.set", "settings.reset",
    "servers.add",
  ]

  var actionGraph: ForwardedWorkspaceGraph? {
    switch Self.actionTarget {
    case .none: activeGraph
    case .local: nil
    case .forwarded(let graph): graph
    }
  }

  func actionRoute(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionDispatcher.Route? {
    guard let graph = actionGraph, !Self.appWideActionIDs.contains(request.id) else { return nil }
    return ActionDispatcher.Route(
      dispatch: { confirmation in
        MainActor.assumeIsolated {
          graph.dispatch(request, context: context, confirmation: confirmation)
        }
      },
      dispatchAsync: { confirmation in
        try await graph.dispatchAsync(request, context: context, confirmation: confirmation)
      },
      availability: {
        MainActor.assumeIsolated {
          guard graph.actionRegistry.contains(id: request.id) else {
            return .unavailable(ForwardedWorkspaceGraph.unsupportedAction)
          }
          return ActionDispatcher(registry: graph.actionRegistry).availability(
            request, context: context)
        }
      })
  }

  typealias LayoutLoad = (
    handshake: ServerHandshake, service: ServerSessionService,
    layout: ServerSessionService.ReadResult
  )
  typealias LayoutLoader =
    @MainActor (ServerConnection.Forwarded, String) async throws -> LayoutLoad

  private struct Endpoint: Equatable {
    let socketPath: String
    let epoch: String
    let installationID: String
  }

  private struct Entry {
    var endpoint: Endpoint?
    var generation = UUID()
    var graph: ForwardedWorkspaceGraph?
    var loading: Task<Void, Never>?
    var status: WorkspaceSwitcherSection.Status = .connecting
  }

  private let service: RemoteServersService
  private let profilesService: ServerSSHService
  private(set) var snapshot: RemoteServersSnapshot?
  private(set) var loadFailed = false
  @ObservationIgnored var displayedFlag: OSAllocatedUnfairLock<Bool>? {
    didSet { updateDisplayedFlag() }
  }
  private(set) var activeServerID: String? {
    didSet {
      updateDisplayedFlag()
      if let oldValue { graph(for: oldValue)?.isDisplayed = false }
      activeGraph?.isDisplayed = true
    }
  }
  private func updateDisplayedFlag() {
    let isDisplayed = activeServerID != nil
    displayedFlag?.withLock { $0 = isDisplayed }
  }

  private var identity: ServerIdentity?
  private var entries: [UUID: Entry] = [:]
  private var observer: Task<Void, Never>?
  private var retries: Set<UUID> = []
  private var isQuitting = false

  private let loadLayout: LayoutLoader
  private var graphConfiguration:
    (
      viewStateRoot: URL, configuration: ConfigurationBootstrapResult?,
      trace: RuntimeTraceRecorder, adapter: @MainActor (ServerConnection) -> TerminalRuntimeAdapter
    )?

  var workspaceSections: [WorkspaceSwitcherSection] {
    (snapshot?.servers ?? []).map { row in
      let entry = entries[row.id]
      let status = entry?.status ?? Self.status(for: row, viewerName: snapshot?.local.hostname)
      let workspaces =
        status == .connected
        ? (entry?.graph?.workspaceStore.workspaces ?? []).map {
          WorkspaceSwitcherSection.Workspace(id: $0.id, name: $0.name, isDefault: $0.isDefault)
        } : []
      return WorkspaceSwitcherSection(
        id: row.installationID, name: row.displayName, status: status, workspaces: workspaces)
    }
  }

  func graph(for serverID: String) -> ForwardedWorkspaceGraph? {
    guard let row = snapshot?.servers.first(where: { $0.installationID == serverID }) else {
      return nil
    }
    return entries[row.id]?.graph
  }

  func localControlGraph(
    for address: LocalControlAddress?, local: WorkspaceStore
  ) -> ForwardedWorkspaceGraph? {
    func containsTarget(_ store: WorkspaceStore) -> Bool {
      if let raw = address?.pane, case .pane(let id)? = try? LocalControlHandle.parse(raw) {
        return store.workspace(containingPaneContentID: PaneContentID(id)) != nil
      }
      if let raw = address?.workspaceTab, case .tab(let id)? = try? LocalControlHandle.parse(raw) {
        return store.workspace(containingTabID: WorkspaceTabID(id)) != nil
      }
      return false
    }
    let active = activeGraph
    if containsTarget(active?.workspaceStore ?? local) { return active }
    let remoteMatches = entries.values.compactMap(\.graph).filter {
      containsTarget($0.workspaceStore)
    }
    if containsTarget(local) { return remoteMatches.isEmpty ? nil : active }
    return remoteMatches.count == 1 ? remoteMatches[0] : active
  }

  var activeGraph: ForwardedWorkspaceGraph? {
    activeServerID.flatMap(graph(for:))
  }

  func connectedGraph(for serverID: String) -> ForwardedWorkspaceGraph? {
    guard let row = snapshot?.servers.first(where: { $0.installationID == serverID }),
      let entry = entries[row.id], entry.status == .connected
    else { return nil }
    return entry.graph
  }

  func activateLocal() {
    activeServerID = nil
  }

  func dispatchSwitcherAction(
    _ action: WorkspaceSwitcherAction, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let serverID: String
    let request: ActionRequest
    let activates: Bool
    switch action {
    case .retry(let id):
      guard workspaceSections.contains(where: { $0.id == id }) else {
        return .unavailable(ForwardedWorkspaceGraph.offlineAction)
      }
      Task { try? await retry(serverID: id) }
      return .succeeded(ActionDispatchReceipt(actionID: "servers.retry"))
    case .select(let target):
      serverID = target.serverID
      request = ActionRequest(
        id: "workspace.select",
        payload: [
          "workspace_id": .string(target.resourceID)
        ])
      activates = true
    case .create(let id):
      serverID = id
      request = ActionRequest(id: "workspace.create")
      activates = true
    case .rename(let target, let name):
      serverID = target.serverID
      request = ActionRequest(
        id: "workspace.rename",
        payload: [
          "workspace_id": .string(target.resourceID),
          "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
        ])
      activates = false
    case .delete(let target):
      serverID = target.serverID
      request = ActionRequest(
        id: "workspace.delete",
        payload: [
          "workspace_id": .string(target.resourceID)
        ])
      activates = false
    case .addServer:
      return .unavailable(ForwardedWorkspaceGraph.unsupportedAction)
    }
    guard let graph = connectedGraph(for: serverID) else {
      return .unavailable(ForwardedWorkspaceGraph.offlineAction)
    }
    let result = graph.dispatch(request, confirmation: confirmation)
    if activates, case .succeeded = result, activeServerID != serverID {
      activeServerID = serverID
    }
    return result
  }

  func switcherModel(local: WorkspaceSwitcherModel) -> WorkspaceSwitcherModel {
    let remotes = workspaceSections
    guard let graph = activeGraph else {
      return WorkspaceSwitcherModel(
        local: local.local, remotes: remotes, selectedItem: local.selectedItem)
    }
    let selected = graph.workspaceStore.workspaceSwitcherModel().selectedItem.map { item in
      WorkspaceSwitcherItem(
        id: ServerResourceReference(serverID: graph.serverID, resourceID: item.id.resourceID),
        index: item.index, name: item.name, isSelected: true, isDefault: item.isDefault)
    }
    return WorkspaceSwitcherModel(local: local.local, remotes: remotes, selectedItem: selected)
  }

  init(
    client: ServerServiceClient, displayedFlag: OSAllocatedUnfairLock<Bool>? = nil,
    loadLayout: @escaping LayoutLoader = { try await $0.loadSession(expectedEpoch: $1) }
  ) {
    self.displayedFlag = displayedFlag
    self.loadLayout = loadLayout
    service = RemoteServersService(client: client)
    profilesService = ServerSSHService(client: client)
  }

  func configureWorkspaceLoading(
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?, trace: RuntimeTraceRecorder,
    adapter: @escaping @MainActor (ServerConnection) -> TerminalRuntimeAdapter =
      LocalTerminalServer.makeTerminalRuntimeAdapter
  ) {
    graphConfiguration = (viewStateRoot, configuration, trace, adapter)
  }

  func startObserving() {
    guard observer == nil else { return }
    observer = Task { [weak self] in await self?.observe() }
  }

  func finishWorkspaceSaving() async {
    isQuitting = true
    observer?.cancel()
    let current = entries.values
    for entry in current { entry.loading?.cancel() }
    let graphs = current.compactMap(\.graph)
    guard !graphs.isEmpty else { return }
    await withTaskGroup(of: Void.self) { group in
      for graph in graphs {
        group.addTask { await graph.sessionPersistenceCoordinator.finishSavingForAppTermination() }
      }
    }
    for graph in graphs { graph.retire() }
  }

  func observe() async {
    while !Task.isCancelled {
      do {
        let listing = try await service.list()
        try Task.checkCancellation()
        apply(listing.value, identity: listing.cursor.identity)
        loadFailed = false
        while try await service.waitForChanges(after: listing.cursor) == listing.cursor {
          try Task.checkCancellation()
        }
      } catch {
        guard !Task.isCancelled else { return }
        identity = nil
        loadFailed = true
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }

  func apply(_ listing: RemoteServersSnapshot, identity: ServerIdentity) {
    guard !isQuitting else { return }
    if let activeServerID, !listing.servers.contains(where: { $0.installationID == activeServerID })
    {
      activateLocal()
    }
    snapshot = listing
    self.identity = identity

    let savedIDs = Set(listing.servers.map(\.id))
    for id in Set(entries.keys).subtracting(savedIDs) {
      removeEntry(id)
    }

    for row in listing.servers {
      if row.status == .connected, let advertised = row.endpoint,
        row.installationID != identity.serverID
      {
        let endpoint = Endpoint(
          socketPath: advertised.socketPath, epoch: advertised.epoch,
          installationID: row.installationID)
        if entries[row.id]?.endpoint != endpoint { load(row, at: endpoint) }
      } else {
        var entry = entries[row.id] ?? Entry()
        entry.loading?.cancel()
        entry.loading = nil
        entry.generation = UUID()
        entry.endpoint = nil
        entry.graph?.suspend()
        entry.status = Self.status(for: row, viewerName: listing.local.hostname)
        entries[row.id] = entry
      }
    }
  }

  func retry(serverID: String) async throws {
    guard !isQuitting,
      let row = snapshot?.servers.first(where: { $0.installationID == serverID })
    else { throw ServerServiceError.disconnected }
    guard entries[row.id]?.loading == nil, retries.insert(row.id).inserted else { return }
    defer { retries.remove(row.id) }
    if case .unavailable = entries[row.id]?.status,
      let endpoint = entries[row.id]?.endpoint
    {
      load(row, at: endpoint)
    } else {
      try await retry(row.id)
    }
  }

  private func load(_ row: RemoteServerRow, at endpoint: Endpoint) {
    guard !isQuitting, let config = graphConfiguration else { return }
    var entry = entries[row.id] ?? Entry()
    entry.loading?.cancel()
    entry.graph?.suspend()
    entry.endpoint = endpoint
    let generation = UUID()
    entry.generation = generation
    entry.status = .loading
    entry.loading = Task { [weak self] in
      guard let self else { return }
      do {
        let forwarded = ServerConnection.Forwarded(
          socketPath: endpoint.socketPath, pinnedServerID: endpoint.installationID,
          expectedEpoch: endpoint.epoch)
        let loaded = try await loadLayout(forwarded, endpoint.epoch)
        guard !Task.isCancelled, entries[row.id]?.generation == generation else { return }
        guard
          loaded.handshake.cursor.identity
            == ServerIdentity(
              serverID: endpoint.installationID, epoch: endpoint.epoch),
          loaded.service.serverID == endpoint.installationID
        else { throw ServerServiceError.staleIdentity }
        // The live store is replaced only after a successful authoritative read.
        let graph = try ForwardedWorkspaceGraph(
          home: loaded.handshake.info.home, service: loaded.service, layout: loaded.layout,
          viewStateRoot: config.viewStateRoot, configuration: config.configuration,
          trace: config.trace, adapter: config.adapter(.forwarded(forwarded)),
          onWriteFailure: { [weak self] error in
            guard let self, entries[row.id]?.generation == generation else { return }
            if case ServerServiceError.remote("session_conflict", _) = error {
              load(row, at: endpoint)
            } else {
              entries[row.id]?.status = .unavailable(
                reason: "Could not save the workspace layout on \(row.displayName).")
            }
          },
          onOffline: { [weak self] in
            guard let self, entries[row.id]?.generation == generation else { return }
            entries[row.id]?.graph?.suspend()
            entries[row.id]?.status = .offline
          },
          onReconnect: { [weak self] in
            Task { try? await self?.retry(serverID: row.installationID) }
          })
        entries[row.id]?.graph?.retire()
        graph.isDisplayed = activeServerID == row.installationID
        entries[row.id]?.graph = graph
        entries[row.id]?.status = .connected
      } catch {
        guard !Task.isCancelled, entries[row.id]?.generation == generation else { return }
        let reason: String
        if case ServerServiceError.versionMismatch = error {
          reason =
            RemoteServerExplanation(
              error: error, viewerName: snapshot?.local.hostname, remoteName: row.displayName
            ).message
        } else {
          reason = ServerSessionService.forwardedUnavailableReason(
            for: error, serverName: row.displayName)
        }
        entries[row.id]?.status = .unavailable(reason: reason)
      }
      if entries[row.id]?.generation == generation { entries[row.id]?.loading = nil }
    }
    entries[row.id] = entry
  }

  private static func status(
    for row: RemoteServerRow, viewerName: String?
  ) -> WorkspaceSwitcherSection.Status {
    if let code = row.reason?.code, RemoteServerExplanation.isVersionMismatch(code) {
      return .unavailable(
        reason: RemoteServerExplanation(
          code: code, viewerName: viewerName, remoteName: row.displayName
        ).message)
    }
    switch row.status {
    case .connecting: return .connecting
    case .offline:
      guard let code = row.reason?.code, code != "connection_lost" else { return .offline }
      return .unavailable(reason: RemoteServerExplanation(code: code).message)
    case .connected:
      return .unavailable(reason: "Could not verify the connection to \(row.displayName).")
    }
  }

  func explanation(for row: RemoteServerRow) -> RemoteServerExplanation? {
    if let code = row.reason?.code {
      return RemoteServerExplanation(
        code: code, viewerName: snapshot?.local.hostname, remoteName: row.displayName)
    }
    if case .unavailable(let reason) = entries[row.id]?.status {
      return RemoteServerExplanation(unavailable: reason)
    }
    return nil
  }

  func profiles() async throws -> [SSHProfile] {
    let records = try await profilesService.profiles().value
    return records.compactMap {
      guard case .valid(let profile) = $0 else { return nil }
      return profile
    }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
  }

  func add(profileID: UUID, targetName: String? = nil) async throws {
    let listing = try await service.list()
    guard !listing.value.servers.contains(where: { $0.profileID == profileID }) else { return }
    do {
      _ = try await service.add(profileID: profileID, identity: listing.cursor.identity)
    } catch {
      try Task.checkCancellation()
      switch error {
      case ServerServiceError.remote(let code, _),
        ServerServiceError.remoteWithPhase(let code, _, _):
        if RemoteServerExplanation.isVersionMismatch(code), let targetName {
          throw RemoteServerExplanation(
            error: error, viewerName: listing.value.local.hostname, remoteName: targetName)
        }
        throw error
      default: break
      }
      // The save may have committed before the Add reply was lost.
      if let refreshed = try? await service.list(),
        refreshed.value.servers.contains(where: { $0.profileID == profileID })
      {
        return
      }
      throw error
    }
  }

  func retry(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.retry(id: id, identity: identity)
  }

  func remove(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.remove(id: id, identity: identity)
    if snapshot?.servers.first(where: { $0.id == id })?.installationID == activeServerID {
      activateLocal()
    }
    removeEntry(id)
  }

  private func removeEntry(_ id: UUID) {
    let removed = entries.removeValue(forKey: id)
    removed?.loading?.cancel()
    removed?.graph?.suspend()
    removed?.graph?.retire()
  }
}
