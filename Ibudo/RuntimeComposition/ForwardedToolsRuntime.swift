import Foundation
import Observation
import OSLog
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// A counter views read so that changes outside observable state redraw them.
@MainActor @Observable
final class ObservedRevision {
  var value = 0
  func bump() { value &+= 1 }
}

@MainActor
final class ForwardedToolsRuntime {
  static let ordinaryMethods: Set<String> = ["tools.read", "tools.action"]
  // `ssh.tools.action` travels over the SSH exchange, so servers advertise only the exchange methods.
  private static let sshMethods = CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods
  static let scopeFields = [
    "forwarded_graph_id", "forwarded_pane_id", "pty_incarnation", "tool_binding_id",
    "tool_connection_generation",
  ]

  private struct Target: Equatable {
    let tabID: WorkspaceTabID
    let paneID: PaneContentID
    let kind: PaneKind
  }

  private struct Binding: Equatable {
    let id = UUID()
    let target: Target
  }

  private struct Read: Decodable, Sendable {
    let terminalID: String
    let state: String
    let incarnation: String?
    let expiresInMs: Int64?
    let toolsRevision: UInt64?
    let snapshot: RemoteToolSnapshotEvent?

    func provider(
      for pane: PaneContentID, epoch: String, requestedAt: ContinuousClock.Instant
    ) -> RemoteToolProviderSnapshot? {
      guard terminalID == pane.rawValue, state == "available", let incarnation,
        !incarnation.isEmpty,
        let snapshot, snapshot.method == "tool.snapshot",
        snapshot.address.paneContentID == terminalID,
        snapshot.address.remoteCapabilitySessionID == incarnation,
        snapshot.address.connectionGeneration == epoch, let expiresInMs, expiresInMs >= 0
      else { return nil }
      return .init(
        address: snapshot.address, revision: snapshot.revision,
        registrations: snapshot.registrations.filter {
          $0.isCurrent && $0.address.session == snapshot.address
        },
        receivedAt: Date(), expiresAt: requestedAt + .milliseconds(expiresInMs))
    }
  }

  /// What `changes.wait` needs to wake on the next tools change after a read.
  private struct ToolsWake: Sendable {
    let cursor: ServerChangeCursor
    let revision: UInt64
    /// When the registrations read last stop being valid, if any were.
    let leaseEnd: ContinuousClock.Instant?
  }

  private struct ReadRequest: Encodable, Sendable { let terminalID: String }
  private struct Dispatch: Encodable, Sendable {
    let terminalID: String
    let incarnation: String
    let action: RemoteToolActionRequest
  }
  private struct Receipt: Decodable, Sendable {}

  private weak var graph: ForwardedWorkspaceGraph?
  private weak var local: IbudoRuntime?
  private let localService: ServerSessionService?

  private var ownerIdentity: ServerIdentity? {
    graph?.handshake.cursor.identity ?? localService?.client.pinnedLocalOwnerIdentity
  }
  private var serviceClient: ServerServiceClient? { graph?.serviceClient ?? localService?.client }
  private var workspaceStore: WorkspaceStore? { graph?.workspaceStore ?? local?.workspaceStore }
  private var binding: Binding?
  private var observation: RemoteToolProviderSnapshot?
  private var managedSnapshot: RemoteToolProviderSnapshot?
  private var readTask: Task<Void, Never>?
  private var toolsWake: ToolsWake?
  private var actions: [UUID: Task<Void, Error>] = [:]
  private var lastPayloadMiss: String?
  /// The last on-demand read of each local pane, and when it was taken.
  private var paneReads: [PaneContentID: (at: ContinuousClock.Instant, snapshot: RemoteToolProviderSnapshot?)] = [:]
  /// How long a read of one pane answers the next ask for it.
  var paneReadReuse: Duration = .milliseconds(300)
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "ForwardedTools")
  /// Views that offer Neovim actions read this, so a registration that arrives later redraws them.
  private let revision = ObservedRevision()
  var onChange: (@MainActor () -> Void)?
  static var defaultPollIntervalForTesting: Duration?
  var pollInterval: Duration = ForwardedToolsRuntime.defaultPollIntervalForTesting ?? .seconds(1) {
    didSet {
      guard pollInterval != oldValue, let binding, binding.target.kind == .terminal, readTask != nil
      else { return }
      startReadTask(for: binding)
    }
  }

  private func changed() {
    revision.bump()
    onChange?()
  }

  init(graph: ForwardedWorkspaceGraph) {
    self.graph = graph
    localService = nil
  }

  init(local: IbudoRuntime, service: ServerSessionService) {
    self.local = local
    localService = service
  }

  private func supports(_ kind: PaneKind) -> Bool {
    guard let graph else { return localService != nil && kind == .terminal }
    let methods = kind == .sshTerminal ? Self.sshMethods : Self.ordinaryMethods
    return methods.isSubset(of: graph.handshake.info.methods)
  }

  func descriptors() -> [ActionDescriptor] {
    let kinds = [PaneKind.terminal, .sshTerminal].filter { supports($0) }
    guard !kinds.isEmpty else { return [] }
    return RemoteToolActions.descriptors(
      paneKinds: kinds,
      scopeFields: Dictionary(
        uniqueKeysWithValues: Self.scopeFields.map { ($0, ActionPayloadField(.string)) })
    ) { [weak self] request, action in
      guard let self else { throw RemoteToolBridgeError.unavailable }
      try await perform(request, action: action)
    }
  }

  func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let (binding, snapshot) = boundSnapshot(in: context.capturedActionContext).value
    else { return [] }
    let endpoint = workspaceStore?.selectedTabStore.selectedTab?.paneContents
      .first { $0.id == binding.target.paneID }?.sshTerminalContext?.launchIdentity
    return RemoteToolRootSearchSource(
      endpoint: endpoint.map { .ssh($0) }, paneKind: binding.target.kind,
      scopePayload: scope(binding, address: snapshot.address),
      isRemote: graph != nil || binding.target.kind == .sshTerminal
    ).rows(context: context)
  }

  func nvimFilePayload(
    in context: ActionContextSnapshot, paneKind: PaneKind = .terminal
  ) -> [String: ActionPayload]? {
    _ = revision.value
    guard let (binding, _, nvim) = nvimFileRegistration(in: context, paneKind: paneKind)
    else { return nil }
    var payload = scope(binding, address: nvim.address.session)
    payload["registration_id"] = .string(nvim.registrationID)
    return payload
  }

  func sshNvimFileRegistration(in context: ActionContextSnapshot)
    -> (snapshot: RemoteToolProviderSnapshot, registration: RemoteToolRegistration)?
  {
    guard let (_, snapshot, nvim) = nvimFileRegistration(in: context, paneKind: .sshTerminal)
    else { return nil }
    return (snapshot, nvim)
  }

  /// The one current tmux registration of the bound SSH pane's session.
  func sshTmuxRegistration(in context: ActionContextSnapshot)
    -> (snapshot: RemoteToolProviderSnapshot, registration: RemoteToolRegistration)?
  {
    guard let (binding, snapshot) = boundSnapshot(in: context).value,
      binding.target.kind == .sshTerminal
    else { return nil }
    let registrations = snapshot.registrations.filter {
      $0.address.session == snapshot.address && $0.address.toolKind == .tmux && $0.isCurrent
    }
    guard registrations.count == 1, let tmux = registrations.first else { return nil }
    return (snapshot, tmux)
  }

  private func nvimFileRegistration(in context: ActionContextSnapshot, paneKind: PaneKind)
    -> (Binding, RemoteToolProviderSnapshot, RemoteToolRegistration)?
  {
    let bound = boundSnapshot(in: context)
    guard let (binding, snapshot) = bound.value, binding.target.kind == paneKind else {
      notePayloadMiss(bound.value == nil ? bound.miss : "pane_kind_mismatch")
      return nil
    }
    let registrations = snapshot.registrations.filter {
      $0.address.session == snapshot.address && $0.address.toolKind == .nvim
        && $0.isCurrent && $0.capabilities.contains("nvim.open")
    }
    guard paneKind != .sshTerminal || registrations.count == 1, let nvim = registrations.first
    else {
      notePayloadMiss("no_nvim_registration")
      return nil
    }
    notePayloadMiss(nil)
    return (binding, snapshot, nvim)
  }

  /// IBD-328: logs which check hid the forwarded Neovim actions, once per change.
  private func notePayloadMiss(_ reason: String?) {
    guard reason != lastPayloadMiss else { return }
    lastPayloadMiss = reason
    Self.logger.info(
      "forwarded nvim payload \(reason ?? "available", privacy: .public) binding=\(self.binding?.target.paneID.rawValue ?? "nil", privacy: .public) observation=\(self.observation == nil ? "nil" : "set", privacy: .public)"
    )
  }

  private func boundSnapshot(in context: ActionContextSnapshot)
    -> (value: (Binding, RemoteToolProviderSnapshot)?, miss: String)
  {
    guard let binding else { return (nil, "no_binding") }
    guard target(in: context) == binding.target else { return (nil, "target_mismatch") }
    guard let snapshot = RemoteToolActions.snapshot(in: context, paneKind: binding.target.kind)
    else { return (nil, "no_context_snapshot") }
    guard snapshot.address.paneContentID == binding.target.paneID.rawValue
    else { return (nil, "pane_mismatch") }
    guard snapshot.address == (binding.target.kind == .terminal
        ? liveObservation?.address : managedSnapshot?.address)
    else { return (nil, observation == nil ? "no_observation" : "address_mismatch") }
    return ((binding, snapshot), "")
  }

  func managedSnapshotChanged(_ pane: PaneContentID, snapshot: RemoteToolProviderSnapshot?) {
    guard let target = binding?.target, target.kind == .sshTerminal, target.paneID == pane
    else { return }
    let previous = managedSnapshot
    managedSnapshot = snapshot
    if RemoteToolPaletteContext.rowsChanged(previous: previous, current: snapshot)
      || (previous?.isFresh(at: Date()) == false && snapshot != nil)
    {
      changed()
    }
  }

  func resolve(_ context: ActionContextSnapshot) -> ActionContextSnapshot {
    if local != nil { reconcile() }
    return resolve(context, reading: nil)
  }

  private func resolve(
    _ context: ActionContextSnapshot, reading read: RemoteToolProviderSnapshot?
  ) -> ActionContextSnapshot {
    guard let workspace = context.workspace, let target = target(in: context),
      let pane = workspaceStore?.selectedTabStore.selectedTab?.paneContents.first(where: {
        $0.id == target.paneID
      })
    else { return context }
    if target.kind == .sshTerminal {
      guard let resolved = graph?.liveSSHContext(paneID: pane.id, tabID: target.tabID) else {
        return context
      }
      return applying(resolved, to: context, pane: pane)
    }
    let captured = context.lastTerminalLikePane?.resolvedTerminalContext
    if local != nil && captured?.paneContentID != target.paneID { return context }
    let directory = graph?.ownerDirectory(for: pane)
    if graph != nil && directory == nil { return context }
    let now = Date()
    let candidate = read ?? (binding?.target == target ? liveObservation : nil)
    let snapshot = candidate.flatMap { $0.isFresh(at: now) ? $0 : nil }
    if local != nil && snapshot == nil && captured?.remoteTools == nil { return context }
    let base =
      if let local, captured?.remoteTools != nil {
        local.refreshedTerminalLikeContext(paneID: target.paneID, tabID: target.tabID)?
          .resolvedTerminalContext
      } else {
        captured
      }
    let active = snapshot?.registrations ?? []
    let toolDirectory = [RemoteToolKind.nvim, .tmux].compactMap { kind in
      active.first { $0.address.toolKind == kind && $0.cwd?.hasPrefix("/") == true }
    }.first
    let cwd = toolDirectory?.cwd ?? directory?.path ?? base?.localCWD
    let source =
      toolDirectory.map {
        $0.address.toolKind == .nvim ? TerminalContextCWDSource.nvimPlugin : .tmuxActivePane
      } ?? directory?.source ?? base?.cwdSource ?? .none
    var resolved = (graph == nil ? base : nil) ?? ResolvedTerminalContextSnapshot(
      workspaceID: workspace.id, workspaceTabID: target.tabID, paneContentID: target.paneID,
      paneKind: .terminal, resolvedAt: snapshot?.receivedAt ?? .distantPast)
    resolved.resolvedAt = snapshot?.receivedAt ?? .distantPast
    resolved.remoteTools = snapshot
    resolved.localCWD = cwd
    resolved.cwdSource = source
    return applying(resolved, to: context, pane: pane)
  }

  private func applying(
    _ resolved: ResolvedTerminalContextSnapshot, to context: ActionContextSnapshot,
    pane: PaneContentRecord
  ) -> ActionContextSnapshot {
    var result = context
    result.lastTerminalLikePane = TerminalLikeActionContext(
      id: pane.id, sourcePaneTitle: pane.effectiveTitle, sourcePaneIndex: pane.displayIndex,
      localCWD: resolved.localCWD, remoteCWD: resolved.remoteCWD?.path,
      resolvedTerminalContext: resolved)
    func updated(_ original: PaneActionContext?) -> PaneActionContext? {
      guard let original, original.id == pane.id else { return original }
      return PaneActionContext(
        id: original.id, index: original.index, kind: original.kind, title: original.title,
        localCWD: resolved.localCWD, remoteCWD: original.remoteCWD, resolvedTerminalContext: resolved)
    }
    if pane.kind == .terminal || resolved.remoteTools != nil {
      result.deliveryTargetPane = updated(context.commandDeliveryTargetPane)
    }
    if pane.kind == .terminal {
      result.selectedPane = updated(context.selectedPane)
      result.keyboardOwnerPane = updated(context.keyboardOwnerPane)
    }
    return result
  }

  private func target(in context: ActionContextSnapshot) -> Target? {
    guard let target = target(), context.workspaceTab?.id == target.tabID else { return nil }
    return target
  }

  private func target() -> Target? {
    guard let tab = workspaceStore?.selectedTabStore.selectedTab else { return nil }
    let selected = tab.paneContents.first { $0.id == tab.focusState.selectedPaneContentID }
    let paneID =
      selected?.kind.isTerminalLike == true
      ? selected?.id : tab.focusState.lastFocusedTerminalLikePaneContentID
    guard let pane = tab.paneContents.first(where: { $0.id == paneID }), pane.kind.isTerminalLike
    else { return nil }
    return Target(tabID: tab.id, paneID: pane.id, kind: pane.kind)
  }

  private func activeTarget() -> Target? {
    let displaysOwner = graph.map { $0.isDisplayed && $0.servicesAvailable }
      ?? (local?.workspaceServices.isLocal == true)
    guard displaysOwner, let target = target(), supports(target.kind)
    else { return nil }
    return target
  }

  func reconcile() {
    let target = activeTarget()
    guard binding?.target != target else { return }
    readTask?.cancel()
    readTask = nil
    actions.values.forEach { $0.cancel() }
    observation = nil
    managedSnapshot = target.flatMap { target in
      graph?.terminalRuntimeRegistry.remoteToolSnapshot(for: target.paneID)
    }
    binding = target.map { Binding(target: $0) }
    if let binding, binding.target.kind == .terminal {
      startReadTask(for: binding)
    }
    if local == nil { changed() }
  }

  private func startReadTask(for binding: Binding) {
    readTask?.cancel()
    readTask = Task { [weak self] in
      var idleReads = 0
      while !Task.isCancelled {
        guard await self?.update(binding) == true else { return }
        if let self, let wake = await self.toolsWake {
          await self.waitForToolsChange(wake)
          continue
        }
        // A registration expires after its lease, so live tools keep the configured cadence.
        // With none, back off to 4x: nothing to keep fresh, and a new one only needs noticing.
        // Rebinding (focus, server or pane change) starts a new task and so resets this.
        idleReads = await self?.hasLiveObservation == true ? 0 : idleReads + 1
        let base = self?.pollInterval ?? .seconds(1)
        try? await Task.sleep(for: base * (1 << min(max(idleReads - 1, 0), 2)))
      }
    }
  }

  private var hasLiveObservation: Bool { liveObservation != nil }

  /// Heartbeats that only extend a lease do not wake the server, so re-read before the lease ends.
  /// With nothing live, a change still wakes the wait; the cap only bounds a missed one.
  private func toolsRefreshDelay(_ wake: ToolsWake) -> Duration {
    let cap = pollInterval * 10
    guard let leaseEnd = wake.leaseEnd else { return cap }
    return min(max(leaseEnd - ContinuousClock.now - .seconds(2), pollInterval), cap)
  }

  private func waitForToolsChange(_ wake: ToolsWake) async {
    guard let client = serviceClient else { return }
    let refresh = toolsRefreshDelay(wake)
    let woke = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        (try? await client.waitForChanges(
          after: wake.cursor, domains: [.tools], toolsAfter: wake.revision)) != nil
      }
      group.addTask {
        try? await Task.sleep(for: refresh)
        return true
      }
      let first = await group.next() ?? true
      group.cancelAll()
      return first
    }
    // A wait that failed outright must not turn the loop into a tight retry.
    if !woke { try? await Task.sleep(for: pollInterval) }
  }

  private var toolsDomainAdvertised: Bool {
    get async {
      if let graph { return graph.handshake.info.changeDomains?.contains("tools") == true }
      let handshake = try? await localService?.client.verifiedHandshake()
      return handshake?.info.changeDomains?.contains("tools") == true
    }
  }

  private func update(_ binding: Binding) async -> Bool {
    guard self.binding == binding, activeTarget() == binding.target else {
      reconcile()
      return false
    }
    // A failed poll has no new observation. Keep the previous deadline.
    let read: RemoteToolProviderSnapshot?
    var wake: ToolsWake?
    do {
      let result = try await self.read(binding.target.paneID)
      read = result.snapshot
      wake = result.wake
      ingest(result.snapshot, for: binding.target.paneID)
    } catch {
      read = observation
    }
    if wake != nil, await !toolsDomainAdvertised { wake = nil }
    toolsWake = wake
    guard !Task.isCancelled, self.binding == binding, activeTarget() == binding.target else {
      reconcile()
      return false
    }
    let now = Date()
    let old = liveObservation
    let new = read.flatMap {
      $0.address.connectionGeneration == ownerIdentity?.epoch && $0.isFresh(at: now) ? $0 : nil
    }
    let expired = observation != nil && old == nil
    observation = new
    if expired || RemoteToolPaletteContext.rowsChanged(previous: old, current: new) {
      changed()
    }
    return true
  }

  private var liveObservation: RemoteToolProviderSnapshot? {
    guard let observation, observation.address.connectionGeneration == ownerIdentity?.epoch,
      observation.isFresh(at: Date())
    else { return nil }
    return observation
  }

  private func read(_ paneID: PaneContentID) async throws -> (
    snapshot: RemoteToolProviderSnapshot?, wake: ToolsWake?
  ) {
    guard let serviceClient, let identity = ownerIdentity else {
      throw RemoteToolBridgeError.unavailable
    }
    let requestedAt = ContinuousClock.now
    let result = try await serviceClient.execute(
      method: "tools.read", payload: ReadRequest(terminalID: paneID.rawValue),
      identity: identity, returning: Read.self)
    let read = result.value
    let wake = read.toolsRevision.map {
      ToolsWake(
        cursor: result.cursor, revision: $0,
        leaseEnd: read.expiresInMs.map { requestedAt + .milliseconds($0) })
    }
    if read.terminalID == paneID.rawValue && read.state == "unavailable" {
      return (nil, wake)
    }
    guard let provider = read.provider(for: paneID, epoch: identity.epoch, requestedAt: requestedAt)
    else { throw ServerServiceError.invalidResponse }
    return (provider, wake)
  }

  /// Keeps a local pane's last read where the context resolver looks.
  private func ingest(_ snapshot: RemoteToolProviderSnapshot?, for paneID: PaneContentID) {
    guard let local else { return }
    let before = local.terminalContextProviderSnapshot().generation(for: paneID)
    local.recordRemoteToolProvider(snapshot, for: paneID)
    if local.terminalContextProviderSnapshot().generation(for: paneID) != before {
      local.refreshActionContextProjectionWithoutCommandPaletteRefresh()
    }
  }

  /// Reads any local pane's tools now, focused or not, so a context built next resolves from them.
  /// Asking again within `paneReadReuse` of the last on-demand read of the pane reuses it.
  @discardableResult
  func refresh(pane paneID: PaneContentID, reusingRecent: Bool = true) async
    -> RemoteToolProviderSnapshot?
  {
    guard local != nil else { return nil }
    if reusingRecent, let last = paneReads[paneID],
      ContinuousClock.now - last.at < paneReadReuse
    {
      return last.snapshot
    }
    guard let read = try? await read(paneID) else { return nil }
    paneReads[paneID] = (ContinuousClock.now, read.snapshot)
    ingest(read.snapshot, for: paneID)
    return read.snapshot
  }

  /// Whether a local pane's tools offer a way to open files in Neovim.
  func nvimOpenRegistration(in snapshot: RemoteToolProviderSnapshot?) -> RemoteToolRegistration? {
    let nvims = (snapshot?.registrations ?? []).filter {
      $0.address.toolKind == .nvim && $0.isCurrent && $0.capabilities.contains("nvim.open")
    }
    return nvims.count == 1 ? nvims.first : nil
  }

  /// Opens `path` in the Neovim of any local pane, reading that pane's tools first.
  func openNvimFile(path: String, mode: NvimOpenFileMode, in paneID: PaneContentID) async
    -> ActionDispatchResult
  {
    guard let serviceClient, let identity = ownerIdentity,
      let nvim = nvimOpenRegistration(in: await refresh(pane: paneID, reusingRecent: false))
    else { return .unavailable(RemoteToolActions.unavailable) }
    let action = RemoteToolActionRequest(
      registration: nvim, method: .openNvim, absoluteRemotePath: path,
      openMode: RemoteNvimOpenMode(rawValue: mode.rawValue))
    do {
      _ = try await serviceClient.execute(
        method: "tools.action",
        payload: Dispatch(
          terminalID: paneID.rawValue, incarnation: nvim.address.remoteCapabilitySessionID,
          action: action),
        identity: identity, returning: Receipt.self)
      return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
    } catch {
      return RemoteToolActions.actionFailure(error, for: RemoteToolActions.openNvim)
    }
  }

  private func scope(_ binding: Binding, address: RemoteToolSessionAddress) -> [String: ActionPayload] {
    guard let graphID = graph?.id ?? local?.localGraphID else { return [:] }
    return [
      "forwarded_graph_id": .string(graphID.uuidString),
      "forwarded_pane_id": .string(binding.target.paneID.rawValue),
      "pty_incarnation": .string(address.remoteCapabilitySessionID),
      "tool_connection_generation": .string(address.connectionGeneration),
      "tool_binding_id": .string(binding.id.uuidString),
    ]
  }

  func perform(_ request: ActionRequest, action: RemoteToolActionRequest) async throws {
    let incarnation = action.address.remoteCapabilitySessionID
    guard let binding, activeTarget() == binding.target,
      scope(binding, address: action.address.session).allSatisfy({ request.payload[$0.key] == $0.value })
    else { throw RemoteToolBridgeError.staleRegistration }

    let id = UUID()
    let task = Task { [weak self] in
      guard let self else { throw RemoteToolBridgeError.unavailable }
      if binding.target.kind == .sshTerminal {
        guard let graph, self.binding == binding, activeTarget() == binding.target,
          graph.terminalRuntimeRegistry.managedSSHResource(for: binding.target.paneID) != nil,
          RemoteToolActions.action(request, context: graph.actionContext(), paneKind: .sshTerminal)
            == action
        else { throw RemoteToolBridgeError.staleRegistration }
        try Task.checkCancellation()
        try await graph.terminalRuntimeRegistry.performRemoteToolAction(action)
        return
      }
      guard let serviceClient, let identity = ownerIdentity,
        let latest = try await read(binding.target.paneID).snapshot,
        self.binding == binding, activeTarget() == binding.target, ownerIdentity == identity,
        let current = graph?.actionContext() ?? local?.currentActionContextSnapshot(),
        RemoteToolActions.action(
          request, context: resolve(current, reading: latest), paneKind: .terminal
        ) == action
      else { throw RemoteToolBridgeError.staleRegistration }
      try Task.checkCancellation()
      _ = try await serviceClient.execute(
        method: "tools.action",
        payload: Dispatch(
          terminalID: binding.target.paneID.rawValue, incarnation: incarnation, action: action),
        identity: identity, returning: Receipt.self)
    }
    actions[id] = task
    defer { actions[id] = nil }
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
