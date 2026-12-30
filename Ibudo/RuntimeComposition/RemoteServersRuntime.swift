import AppKit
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
  static var retryDelayForTesting: Duration?
  var prepareUploadPicker: @MainActor (
    ForwardedWorkspaceGraph, ActionRequest, ActionContextSnapshot
  ) -> (@MainActor () -> Void)? = { _, _, _ in nil }

  /// Called for each graph as it loads, before it is displayed: the palette follows its sources.
  var bindPalette: @MainActor (ForwardedWorkspaceGraph) -> Void = { _ in }
  var floatingPane: @MainActor () -> FloatingPaneController? = { nil }
  var panePopup: @MainActor () -> PanePopupController? = { nil }

  typealias LayoutLoad = (
    handshake: ServerHandshake, service: ServerSessionService,
    layout: ServerServiceResult<ServerSessionService.ReadResult>
  )
  typealias LayoutLoader =
    @MainActor (ServerConnection.Forwarded, String) async throws -> LayoutLoad

  typealias LocalActivityMonitorInstaller =
    @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void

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
    /// Set when the graph's stores can no longer be trusted, so the next load replaces it.
    var needsRebuild = false
  }

  let service: RemoteServersService
  private let profilesService: ServerSSHService
  let networkAccess: NetworkAccessRuntime
  private let viewStateLogger = Logger(subsystem: "com.ibudo.app", category: "SessionViewState")
  private(set) var snapshot: RemoteServersSnapshot?
  private(set) var snapshotRevision = 0
  private(set) var loadFailed = false
  @ObservationIgnored var displayedFlag: OSAllocatedUnfairLock<Bool>? {
    didSet { updateDisplayedFlag() }
  }
  @ObservationIgnored var onLocalWorkspaceDisplayChanged: ((Bool) -> Void)? {
    didSet { onLocalWorkspaceDisplayChanged?(activeServerID == nil) }
  }
  /// Runs after a server's workspaces were loaded again or dropped, so panes may be gone.
  @ObservationIgnored var onGraphsChanged: (() -> Void)?
  private(set) var workspaceSelectionRevision = UUID()
  private(set) var activeServerID: String? {
    didSet {
      guard oldValue != activeServerID else { return }
      pendingDisplayedServerID = nil
      saveDisplayedServerID()
      workspaceSelectionRevision = UUID()
      updateDisplayedFlag()
      if let oldValue { graph(for: oldValue)?.isDisplayed = false }
      activeGraph?.isDisplayed = true
      onLocalWorkspaceDisplayChanged?(activeServerID == nil)
    }
  }
  private func updateDisplayedFlag() {
    let isDisplayed = activeServerID != nil
    displayedFlag?.withLock { $0 = isDisplayed }
  }

  private(set) var identity: ServerIdentity?
  private var entries: [UUID: Entry] = [:]
  /// Nil until the app binds it at launch.
  @ObservationIgnored var notices: ImagePasteNotificationService?
  @ObservationIgnored var showServerSettings: (@MainActor () -> Void)?
  /// Servers turned on that have not connected yet, by row ID.
  @ObservationIgnored var connectingNotices: [UUID: (notice: BellNotice, hasFailed: Bool)] = [:]
  private var observer: Task<Void, Never>?
  private var retries: Set<UUID> = []
  /// Servers the user asked to reconnect, until that attempt ends.
  private var requestedReconnects: Set<UUID> = []
  private var isQuitting = false
  @ObservationIgnored private var networkWatch: NetworkRecoveryWatch?
  @ObservationIgnored private var removeLocalActivityMonitor: (@MainActor () -> Void)?
  private var pendingDisplayedServerID: String? {
    didSet {
      if pendingDisplayedServerID == nil {
        removeLocalActivityMonitor?()
        removeLocalActivityMonitor = nil
      }
    }
  }

  private let loadLayout: LayoutLoader
  private let pasteboard: NSPasteboard
  @ObservationIgnored var filePreviewDownloads: (@MainActor () -> FilePreviewDownloadService?)?
  /// The live configuration, so graphs prepare panes with current fonts and theme.
  @ObservationIgnored var configurationProvider: (() -> ConfigurationBootstrapResult?)?
  var liveGraphs: [ForwardedWorkspaceGraph] {
    entries.values.compactMap(\.graph).filter { !$0.retired }
  }
  private typealias GraphConfiguration = (
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?,
    trace: RuntimeTraceRecorder, clientDatabase: AppDatabase?,
    adapter: @MainActor (ServerConnection) -> TerminalRuntimeAdapter,
    streamSource: (@MainActor () -> SessionEventSource)?
  )
  private var graphConfiguration: GraphConfiguration?

  var workspaceSections: [WorkspaceSwitcherSection] {
    (snapshot?.servers ?? []).map { row in
      let entry = entries[row.id]
      let status = entry?.status ?? Self.status(for: row, viewerName: snapshot?.local.hostname)
      let workspaces =
        status == .connected ? entry?.graph?.switcherModel.local.workspaces ?? [] : []
      return WorkspaceSwitcherSection(
        id: row.installationID, name: row.displayName, status: status, workspaces: workspaces,
        graphID: entry?.graph?.connectionID,
        deviceKind: ServerDeviceKind(reported: row.deviceKind),
        color: row.color.flatMap(RemoteServerColor.init(hex:)))
    }
  }

  func connectedWorkspaceSections(local: WorkspaceStore) -> [WorkspaceSwitcherSection] {
    [local.workspaceSwitcherModel().local] + workspaceSections.filter {
      connectedGraph(for: $0.id) != nil
    }
  }

  enum WorkspaceMachine {
    case local
    case remote(ForwardedWorkspaceGraph)
    case unavailable(ActionUnavailable)
  }

  enum ResolvedRemoteServer {
    case row(RemoteServerRow)
    case unavailable(ActionUnavailable)
  }

  func remoteServer(named target: String) -> ResolvedRemoteServer {
    let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .unavailable(
        ActionUnavailable(reason: "Missing linked server.", diagnosticCode: "missing_server"))
    }
    if trimmed.caseInsensitiveCompare("local") == .orderedSame {
      return .unavailable(
        ActionUnavailable(
          reason: "This Mac cannot be turned on or off.",
          diagnosticCode: "local_server_not_toggleable"))
    }
    guard let rows = snapshot?.servers else {
      return .unavailable(
        ActionUnavailable(
          reason: "Linked servers are unavailable.",
          diagnosticCode: "remote_servers_unavailable"))
    }
    let byRowID = rows.filter { $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame }
    let byInstallID =
      byRowID.isEmpty
      ? rows.filter { $0.installationID.caseInsensitiveCompare(trimmed) == .orderedSame }
      : byRowID
    let matches =
      byInstallID.isEmpty
      ? rows.filter { $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame }
      : byInstallID
    guard let row = matches.first else {
      return .unavailable(
        ActionUnavailable(
          reason: "Unknown machine: \(trimmed).", diagnosticCode: "unknown_server"))
    }
    guard matches.count == 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "More than one machine matches \(trimmed). Use its installation ID.",
          diagnosticCode: "ambiguous_server"))
    }
    return .row(row)
  }

  func workspaceMachine(named target: String) -> WorkspaceMachine {
    if target.caseInsensitiveCompare("local") == .orderedSame { return .local }
    let rows = snapshot?.servers ?? []
    let ids = rows.filter { $0.installationID.caseInsensitiveCompare(target) == .orderedSame }
    let matches = ids.isEmpty
      ? rows.filter { $0.displayName.caseInsensitiveCompare(target) == .orderedSame }
      : ids
    guard let row = matches.first else {
      return .unavailable(
        ActionUnavailable(reason: "Unknown machine: \(target).", diagnosticCode: "unknown_server"))
    }
    guard matches.count == 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "More than one machine matches \(target). Use its installation ID.",
          diagnosticCode: "ambiguous_server"))
    }
    guard let graph = connectedGraph(for: row.installationID) else {
      let reason =
        row.isEnabled ? "\(row.displayName) is not connected." : "\(row.displayName) is turned off."
      return .unavailable(
        ActionUnavailable(
          reason: reason,
          diagnosticCode: ForwardedWorkspaceGraph.offlineAction.diagnosticCode))
    }
    return .remote(graph)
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

  /// This Mac's server installation ID. It is stable, so it outlives listing failures.
  var localServerID: String?

  var activeGraph: ForwardedWorkspaceGraph? {
    activeServerID.flatMap(graph(for:))
  }

  /// For display only: the graph whose content the window may show, online or not.
  var displayedGraph: ForwardedWorkspaceGraph? {
    activeGraph.flatMap { $0.sessionWriter.hidesContent ? nil : $0 }
  }

  /// For the offline card: the Mac whose workspace is on screen but cut off.
  var offlineNotice: RemoteServerOfflineNotice? {
    guard displayedGraph?.outage.isShown == true,
      let row = snapshot?.servers.first(where: { $0.installationID == activeServerID })
    else { return nil }
    let isMismatch = RemoteServerExplanation.isVersionMismatch(row.reason?.code ?? "")
    var problem: String?
    if row.status == .connected || isMismatch || row.needsNewCode,
      case .unavailable(let reason) = entries[row.id]?.status
    {
      problem = reason
    }
    return RemoteServerOfflineNotice(
      name: row.displayName, problem: problem,
      isReconnecting: requestedReconnects.contains(row.id) || entries[row.id]?.loading != nil)
  }

  func reconnectDisplayedServer() {
    guard let activeServerID else { return }
    Task { try? await retry(serverID: activeServerID) }
  }

  func connectedGraph(for serverID: String) -> ForwardedWorkspaceGraph? {
    guard let row = snapshot?.servers.first(where: { $0.installationID == serverID }),
      let entry = entries[row.id], entry.status == .connected,
      let graph = entry.graph, graph.servicesAvailable
    else { return nil }
    return graph
  }

  func copyPickerServers(origin: UploadPickerOrigin) -> [UploadPickerServer] {
    (snapshot?.servers ?? []).compactMap { row in
      guard let graph = connectedGraph(for: row.installationID) else { return nil }
      return graph.copyPickerServer(origin: origin, label: row.displayName) { [weak self, weak graph] in
        guard let graph else { return false }
        return self?.isCurrent(graph) == true
      }
    }
  }

  func isCurrent(_ graph: ForwardedWorkspaceGraph) -> Bool {
    connectedGraph(for: graph.serverID) === graph
  }

  func activateLocal() {
    cancelPendingDisplayRestore()
    activeServerID = nil
  }

  func noteLocalUserActivity() {
    guard activeServerID == nil, pendingDisplayedServerID != nil else { return }
    cancelPendingDisplayRestore()
  }

  func cancelPendingDisplayRestore() {
    guard pendingDisplayedServerID != nil else { return }
    pendingDisplayedServerID = nil
    saveDisplayedServerID()
  }

  func dispatchSwitcherAction(
    _ action: WorkspaceSwitcherAction, confirmation: ActionDispatchConfirmation,
    reportDeleteFailure: @escaping @MainActor (String) async -> Void = {
      await ImagePasteNotificationService.shared.notifyCloseFailure(message: $0)
    },
    confirmDelete: @escaping @MainActor (ActionConfirmationPrompt) -> Bool = {
      RuntimeLaunchBootstrap.confirmAction($0)
    }
  ) -> ActionDispatchResult {
    let serverID: String
    let request: ActionRequest
    let activates: Bool
    let expectedGraphID: UUID?
    switch action {
    case .retry(let id):
      guard let section = workspaceSections.first(where: { $0.id == id }) else {
        return .unavailable(ForwardedWorkspaceGraph.offlineAction)
      }
      Task {
        await GestureFailurePresenter.reporting("\(section.name) could not be contacted.") {
          try await retry(serverID: id)
        }
      }
      return .succeeded(ActionDispatchReceipt(actionID: "servers.retry"))
    case .select(let target):
      expectedGraphID = nil
      serverID = target.serverID
      request = ActionRequest(
        id: "workspace.select",
        payload: [
          "workspace_id": .string(target.resourceID)
        ])
      activates = true
    case .create(let id):
      expectedGraphID = nil
      serverID = id
      request = ActionRequest(id: "workspace.create")
      activates = true
    case .rename(let target, let name, let graphID):
      expectedGraphID = graphID
      serverID = target.serverID
      request = ActionRequest(
        id: "workspace.rename",
        payload: [
          "workspace_id": .string(target.resourceID),
          "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
        ])
      activates = false
    case .delete(let target, let graphID):
      if case .confirmed = confirmation, graphID == nil {
        return .unavailable(ForwardedWorkspaceGraph.offlineAction)
      }
      expectedGraphID = graphID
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
    let reportsFailure = request.id == "workspace.rename" || request.id == "workspace.create"
    guard let graph = connectedGraph(for: serverID),
      expectedGraphID == nil || expectedGraphID == graph.connectionID
    else {
      let refusal = ForwardedWorkspaceGraph.offlineAction
      if reportsFailure { GestureFailurePresenter.report(refusal.diagnosticCode) }
      return .unavailable(refusal)
    }
    // The server decides whether the delete needs the user's confirmation, so every delete runs
    // the confirm loop.
    if case .delete = action {
      Task {
        await finishWorkspaceDeletion(
          request, on: graph, confirmation: confirmation, confirm: confirmDelete,
          reportFailure: reportDeleteFailure)
      }
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    let result = graph.dispatch(request, confirmation: confirmation)
    if reportsFailure { GestureFailurePresenter.report(result) }
    if activates, case .succeeded = result, activeServerID != serverID {
      activeServerID = serverID
    }
    return result
  }

  private func finishWorkspaceDeletion(
    _ request: ActionRequest, on graph: ForwardedWorkspaceGraph,
    confirmation: ActionDispatchConfirmation, confirm: @MainActor (ActionConfirmationPrompt) -> Bool,
    reportFailure: @MainActor (String) async -> Void
  ) async {
    var confirmation = confirmation
    let connection = graph.connectionID
    while isCurrent(graph), graph.connectionID == connection {
      let result = try? await Self.$actionTarget.withValue(.forwarded(graph)) {
        let context = graph.actionContext(focusedWindowID: "main-window")
        let span = graph.trace.startSpan(
          name: "action.dispatch", category: .action,
          attributes: RuntimeLaunchBootstrap.dispatchSpanAttributes(
            request: request, source: "workspace_switcher", context: context))
        do {
          let result = try await graph.dispatchAsync(request, context: context, confirmation: confirmation)
          span.finish(
            status: RuntimeLaunchBootstrap.traceStatus(for: result),
            attributes: RuntimeLaunchBootstrap.traceAttributes(for: result))
          return result
        } catch {
          if error is CancellationError { span.cancel() } else { span.fail(error: error) }
          throw error
        }
      }
      switch result {
      case .succeeded:
        return
      case .requiresConfirmation(let prompt):
        guard isCurrent(graph) else { continue }
        guard confirm(prompt) else { return }
        confirmation = .confirmed(prompt.id)
      case .unavailable(let reason):
        await reportFailure(reason.reason)
        return
      case .failed(let failure):
        await reportFailure(failure.message)
        return
      case nil:
        await reportFailure(ImagePasteNotificationService.closeUnconfirmed)
        return
      }
    }
    await reportFailure(ForwardedWorkspaceGraph.offlineAction.reason)
  }

  func switcherModel(local: WorkspaceSwitcherModel) -> WorkspaceSwitcherModel {
    let localSection = WorkspaceSwitcherSection(
      id: local.local.id, name: local.local.name, status: local.local.status,
      workspaces: local.local.workspaces, graphID: local.local.graphID,
      deviceKind: ServerDeviceKind(reported: snapshot?.local.deviceKind))
    let remotes = workspaceSections
    guard let activeServerID else {
      return WorkspaceSwitcherModel(
        local: localSection, remotes: remotes, selectedItem: local.selectedItem)
    }
    let selected = activeGraph.flatMap { graph in
      graph.switcherModel.selectedItem.map { item in
        WorkspaceSwitcherItem(
          id: ServerResourceReference(serverID: activeServerID, resourceID: item.id.resourceID),
          index: item.index, name: item.name, isSelected: true, isDefault: item.isDefault,
          graphID: graph.connectionID, paneIDs: item.paneIDs)
      }
    }
    return WorkspaceSwitcherModel(
      local: localSection, remotes: remotes, selectedItem: selected,
      selectedServerID: activeServerID)
  }

  init(
    client: ServerServiceClient, displayedFlag: OSAllocatedUnfairLock<Bool>? = nil,
    pasteboard: NSPasteboard = .general,
    loadLayout: @escaping LayoutLoader = { try await $0.loadSession(expectedEpoch: $1) }
  ) {
    self.pasteboard = pasteboard
    self.displayedFlag = displayedFlag
    self.loadLayout = loadLayout
    service = RemoteServersService(client: client)
    profilesService = ServerSSHService(client: client)
    networkAccess = NetworkAccessRuntime(client: client, pasteboard: pasteboard)
  }

  func configureWorkspaceLoading(
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?, trace: RuntimeTraceRecorder,
    clientDatabase: AppDatabase? = nil,
    installLocalActivityMonitor: LocalActivityMonitorInstaller? = nil,
    adapter: @escaping @MainActor (ServerConnection) -> TerminalRuntimeAdapter =
      LocalTerminalServer.makeTerminalRuntimeAdapter,
    streamSource: (@MainActor () -> SessionEventSource)? = nil
  ) {
    graphConfiguration = (viewStateRoot, configuration, trace, clientDatabase, adapter, streamSource)
    guard let displayedServerFile else { return }
    do {
      pendingDisplayedServerID = try JSONDecoder().decode(
        String.self, from: Data(contentsOf: displayedServerFile))
    } catch CocoaError.fileReadNoSuchFile {
      pendingDisplayedServerID = nil
    } catch {
      pendingDisplayedServerID = nil
      viewStateLogger.warning("Could not read the displayed server: \(error)")
    }
    if pendingDisplayedServerID != nil, removeLocalActivityMonitor == nil {
      removeLocalActivityMonitor = installLocalActivityMonitor? { [weak self] in
        self?.noteLocalUserActivity()
      }
    }
  }

  private var displayedServerFile: URL? {
    graphConfiguration?.viewStateRoot.appendingPathComponent("displayed-server.json")
  }

  private func saveDisplayedServerID() {
    guard let displayedServerFile else { return }
    do {
      if let activeServerID {
        try FileManager.default.createDirectory(
          at: displayedServerFile.deletingLastPathComponent(), withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(activeServerID).write(to: displayedServerFile, options: .atomic)
      } else {
        try FileManager.default.removeItem(at: displayedServerFile)
      }
    } catch CocoaError.fileNoSuchFile where activeServerID == nil {
      // This Mac is already the default.
    } catch {
      viewStateLogger.warning("Could not save the displayed server: \(error)")
    }
  }

  func startObserving() {
    guard observer == nil else { return }
    observer = Task { [weak self] in await self?.observe() }
    networkWatch = NetworkRecoveryWatch { [weak self] in self?.networkMayHaveChanged() }
  }

  /// Wake or a network change: the server checks its links, and workspaces that failed to load try again.
  func networkMayHaveChanged() {
    guard !isQuitting, let identity else { return }
    Task { [service] in try? await service.kick(identity: identity) }
    for row in snapshot?.servers ?? [] {
      guard case .unavailable = entries[row.id]?.status, entries[row.id]?.endpoint != nil else {
        continue
      }
      Task { try? await retry(serverID: row.installationID) }
    }
  }

  func beginWorkspaceShutdown() {
    guard !isQuitting else { return }
    isQuitting = true
    // Keep the saved server available for the next launch.
    pendingDisplayedServerID = nil
    observer?.cancel()
    networkWatch?.cancel()
    networkWatch = nil
    for entry in entries.values { entry.loading?.cancel() }
  }

  func finishWorkspaceSaving() async {
    beginWorkspaceShutdown()
    let graphs = entries.values.compactMap(\.graph)
    guard !graphs.isEmpty else { return }
    await withTaskGroup(of: Void.self) { group in
      for graph in graphs {
        group.addTask {
          await graph.finishSavingForAppTermination()
        }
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
        do { try await Task.sleep(for: Self.retryDelayForTesting ?? .seconds(1)) } catch { return }
      }
    }
  }

  func apply(_ listing: RemoteServersSnapshot, identity: ServerIdentity) {
    guard !isQuitting else { return }
    if let pendingDisplayedServerID {
      let row = listing.servers.first { $0.installationID == pendingDisplayedServerID }
      switch row?.status {
      case .connecting:
        break
      case .connected where row?.endpoint != nil:
        break
      default:
        cancelPendingDisplayRestore()
      }
    }
    if let activeServerID,
      !listing.servers.contains(where: { $0.installationID == activeServerID && $0.isEnabled })
    {
      activateLocal()
    }
    snapshot = listing
    for row in listing.servers where row.status != .connecting {
      requestedReconnects.remove(row.id)
    }
    snapshotRevision &+= 1
    self.identity = identity
    localServerID = identity.serverID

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
      } else if !row.isEnabled {
        retireEntry(row.id, status: .off)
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
    settleConnectionNotices()
  }

  func retry(serverID: String) async throws {
    guard !isQuitting,
      let row = snapshot?.servers.first(where: { $0.installationID == serverID })
    else { throw ServerServiceError.disconnected }
    guard row.isEnabled else { return }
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

  private func load(
    _ row: RemoteServerRow, at endpoint: Endpoint, recoveringWriteFailure: Bool = false,
    resetWaits: Int = 10
  ) {
    guard !isQuitting, let config = graphConfiguration else { return }
    var entry = entries[row.id] ?? Entry()
    entry.loading?.cancel()
    entry.graph?.suspend()
    entry.graph?.sessionWriter.hidesContent =
      entry.graph?.handshake.cursor.identity
      != ServerIdentity(serverID: endpoint.installationID, epoch: endpoint.epoch)
    // An already suspended graph that just became stale still holds its SSH viewers.
    entry.graph?.refreshManagedSSHViewers()
    entry.endpoint = endpoint
    let generation = UUID()
    entry.generation = generation
    if !recoveringWriteFailure { entry.status = .loading }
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
          loaded.service.identity == loaded.handshake.cursor.identity
        else { throw ServerServiceError.staleIdentity }
        // The live store changes only after a successful authoritative read.
        let previous = entries[row.id]?.graph
        previous?.sessionWriter.viewState?.flush()
        var resumed: ForwardedWorkspaceGraph?
        if let previous, entries[row.id]?.needsRebuild == false,
          previous.handshake.cursor.identity == loaded.handshake.cursor.identity,
          case .forwarded(let kept)? = previous.serverConnection
        {
          kept.redirect(socketPath: endpoint.socketPath)
          // Set first: Git reads again only for a connected graph.
          entries[row.id]?.status = .connected
          // A layout that will not install leaves the stores half changed, so build them again.
          if (try? previous.resume(loaded.layout.value)) != nil { resumed = previous }
        }
        let graph =
          try resumed
          ?? makeGraph(row, loaded, over: forwarded, config, replacing: previous)
        entries[row.id]?.needsRebuild = false
        entries[row.id]?.graph = graph
        onGraphsChanged?()
        entries[row.id]?.status = .connected
        if pendingDisplayedServerID == row.installationID {
          activeServerID = row.installationID
        } else {
          graph.isDisplayed = activeServerID == row.installationID
        }
        graph.observeLayout(loaded: loaded.layout, isCurrent: { [weak self, weak graph] in
          guard let self, let graph else { return false }
          return !isQuitting && entries[row.id]?.generation == generation && isCurrent(graph)
        }, reload: { [weak self] error in
          let transport = Self.isLayoutTransportFailure(error)
          if !transport { self?.entries[row.id]?.needsRebuild = true }
          self?.load(row, at: endpoint, recoveringWriteFailure: transport)
        }, streamSource: config.streamSource)
      } catch {
        guard !Task.isCancelled, entries[row.id]?.generation == generation else { return }
        if recoveringWriteFailure, Self.isLayoutTransportFailure(error) {
          // A transient layout failure can outlast the write's timeout without changing the endpoint.
          do { try await Task.sleep(for: Self.retryDelayForTesting ?? .seconds(1)) } catch { return }
          guard !Task.isCancelled, entries[row.id]?.generation == generation else { return }
          load(row, at: endpoint, recoveringWriteFailure: true)
          return
        }
        if resetWaits > 0, case ServerSessionService.ForwardedLayoutError.ownerResetPending = error {
          // A running owner finishes its reset within moments. One that is not running never does.
          do { try await Task.sleep(for: Self.retryDelayForTesting ?? .seconds(1)) } catch { return }
          guard !Task.isCancelled, entries[row.id]?.generation == generation else { return }
          load(
            row, at: endpoint, recoveringWriteFailure: recoveringWriteFailure,
            resetWaits: resetWaits - 1)
          return
        }
        if pendingDisplayedServerID == row.installationID {
          cancelPendingDisplayRestore()
        }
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
      settleConnectionNotices()
    }
    entries[row.id] = entry
  }

  private func makeGraph(
    _ row: RemoteServerRow, _ loaded: LayoutLoad, over forwarded: ServerConnection.Forwarded,
    _ config: GraphConfiguration, replacing previous: ForwardedWorkspaceGraph?
  ) throws -> ForwardedWorkspaceGraph {
    let identity = loaded.handshake.cursor.identity
    let composerRemovals =
      previous?.handshake.cursor.identity == identity
      ? previous?.composerCommentObserver?.removalQueue : nil
    weak var built: ForwardedWorkspaceGraph?
    let graph = try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: config.viewStateRoot, configuration: config.configuration,
      trace: config.trace, adapter: config.adapter(.forwarded(forwarded)),
      onWriteFailure: { [weak self] error in
        // A reconnect keeps this graph and moves its endpoint, so both come from the entry.
        guard let self, let built, entries[row.id]?.graph === built,
          let endpoint = entries[row.id]?.endpoint
        else { return }
        built.suspend()
        entries[row.id]?.needsRebuild = true
        entries[row.id]?.status = .unavailable(
          reason: "Could not load the workspace layout on \(row.displayName).")
        if Self.isLayoutTransportFailure(error) {
          load(row, at: endpoint, recoveringWriteFailure: true)
        }
      },
      onReconnect: { [weak self] in
        Task { try? await self?.retry(serverID: row.installationID) }
      }, serverConnection: .forwarded(forwarded), clientDatabase: config.clientDatabase,
      composerRemovalQueue: composerRemovals,
      // Nothing kept from one server is shown under another.
      replacing: previous?.serverID == identity.serverID ? previous : nil,
      configurationProvider: configurationProvider, pasteboard: pasteboard,
      serverName: row.displayName)
    built = graph
    if let previous {
      graph.inheritComposerDrafts(from: previous)
      previous.retire()
    }
    graph.files.downloads = filePreviewDownloads
    graph.prepareUploadPicker = { [weak self, weak graph] request, context in
      guard let graph else { return nil }
      return self?.prepareUploadPicker(graph, request, context)
    }
    graph.ownsDisplayedGit = { [weak self, weak graph] in
      guard let self, let graph else { return false }
      return activeGraph === graph && isCurrent(graph)
    }
    graph.floatingPane = { [weak self] in self?.floatingPane() }
    graph.panePopup = { [weak self] in self?.panePopup() }
    bindPalette(graph)
    return graph
  }

  private static func isLayoutTransportFailure(_ error: Error) -> Bool {
    switch error {
    case ServerServiceError.timeout, ServerServiceError.disconnected, ServerServiceError.transport:
      return true
    // The terminal socket connects separately after the service handshake and
    // surfaces a forward that dropped in between as a raw POSIX error.
    case is POSIXError:
      return true
    default:
      return false
    }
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
    case .off: return .off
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

  func add(profileID: UUID, displayName: String? = nil, targetName: String? = nil) async throws {
    let listing = try await service.list()
    guard !listing.value.servers.contains(where: { $0.profileID == profileID }) else { return }
    do {
      _ = try await service.add(
        profileID: profileID, displayName: displayName, identity: listing.cursor.identity)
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

  func add(address: String, code: String, displayName: String?) async throws {
    let listing = try await service.list()
    _ = try await service.add(
      address: address, code: code, displayName: displayName, identity: listing.cursor.identity)
  }

  func rename(_ displayName: String, id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.rename(displayName, id: id, identity: identity)
  }

  func setColor(_ color: RemoteServerColor, for id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.setColor(color.hex, id: id, identity: identity)
  }

  func retry(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    requestedReconnects.insert(id)
    do { try await service.retry(id: id, identity: identity) } catch {
      requestedReconnects.remove(id)
      throw error
    }
  }

  func remove(_ id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    try await service.remove(id: id, identity: identity)
    if let serverID = snapshot?.servers.first(where: { $0.id == id })?.installationID {
      if serverID == activeServerID {
        activateLocal()
      } else if serverID == pendingDisplayedServerID {
        cancelPendingDisplayRestore()
      }
    }
    removeEntry(id)
  }

  private func retireEntry(_ id: UUID, status: WorkspaceSwitcherSection.Status) {
    if let existing = entries[id], existing.status == status,
      existing.graph == nil, existing.loading == nil, existing.endpoint == nil
    {
      return
    }
    var entry = entries[id] ?? Entry()
    entry.loading?.cancel()
    entry.loading = nil
    entry.generation = UUID()
    entry.endpoint = nil
    entry.graph?.suspend()
    entry.graph?.retire()
    entry.graph = nil
    entry.status = status
    entries[id] = entry
    onGraphsChanged?()
  }

  private func removeEntry(_ id: UUID) {
    let removed = entries.removeValue(forKey: id)
    removed?.loading?.cancel()
    removed?.graph?.suspend()
    removed?.graph?.retire()
    onGraphsChanged?()
  }
}
