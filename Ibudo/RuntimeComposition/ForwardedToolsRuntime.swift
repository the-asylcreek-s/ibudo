import Foundation
import OSLog
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
final class ForwardedToolsRuntime {
  private static let methods: Set<String> = ["tools.read", "tools.action"]
  // `ssh.tools.action` travels over the SSH exchange, so servers advertise only the exchange methods.
  private static let sshMethods = CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods
  private static let scopeFields = [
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
    let expiresAtUnixMs: Int64?
    let snapshot: RemoteToolSnapshotEvent?

    func provider(for pane: PaneContentID, epoch: String, now: Date) -> RemoteToolProviderSnapshot?
    {
      guard terminalID == pane.rawValue, state == "available", let incarnation,
        !incarnation.isEmpty,
        let snapshot, snapshot.method == "tool.snapshot",
        snapshot.address.paneContentID == terminalID,
        snapshot.address.remoteCapabilitySessionID == incarnation,
        snapshot.address.connectionGeneration == epoch, let expiresAtUnixMs,
        expiresAtUnixMs > Int64(now.timeIntervalSince1970 * 1000)
      else { return nil }
      return .init(
        address: snapshot.address, revision: snapshot.revision,
        registrations: snapshot.registrations.filter {
          $0.isCurrent && $0.address.session == snapshot.address
        },
        receivedAt: now)
    }
  }

  private struct ReadRequest: Encodable, Sendable { let terminalID: String }
  private struct Dispatch: Encodable, Sendable {
    let terminalID: String
    let incarnation: String
    let action: RemoteToolActionRequest
  }
  private struct Receipt: Decodable, Sendable {}

  private weak var graph: ForwardedWorkspaceGraph?
  private var binding: Binding?
  private var observation: Read?
  private var managedSnapshot: RemoteToolProviderSnapshot?
  private var readTask: Task<Void, Never>?
  private var actions: [UUID: Task<Void, Error>] = [:]
  private var lastPayloadMiss: String?
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "ForwardedTools")
  var onChange: (@MainActor () -> Void)?

  init(graph: ForwardedWorkspaceGraph) { self.graph = graph }

  private func supports(_ kind: PaneKind) -> Bool {
    guard let graph else { return false }
    let methods = kind == .sshTerminal ? Self.sshMethods : Self.methods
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
    guard let graph, let (binding, snapshot) = boundSnapshot(in: context.capturedActionContext).value
    else { return [] }
    let endpoint = graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
      .first { $0.id == binding.target.paneID }?.sshTerminalContext?.launchIdentity
    return RemoteToolRootSearchSource(
      endpoint: endpoint.map { .ssh($0) }, paneKind: binding.target.kind,
      scopePayload: scope(binding, address: snapshot.address)
    ).rows(context: context)
  }

  func nvimFilePayload(
    in context: ActionContextSnapshot, paneKind: PaneKind = .terminal
  ) -> [String: ActionPayload]? {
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
        ? observation?.snapshot?.address : managedSnapshot?.address)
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
      onChange?()
    }
  }

  func resolve(_ context: ActionContextSnapshot) -> ActionContextSnapshot {
    resolve(context, reading: nil)
  }

  private func resolve(
    _ context: ActionContextSnapshot, reading read: Read?
  ) -> ActionContextSnapshot {
    guard let graph, let workspace = context.workspace, let target = target(in: context),
      let pane = graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first(where: {
        $0.id == target.paneID
      })
    else { return context }
    if target.kind == .sshTerminal {
      guard binding?.target == target,
        let resource = graph.terminalRuntimeRegistry.managedSSHResource(for: pane.id),
        let capability = graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id),
        capability.state == .ready,
        let snapshot = graph.terminalRuntimeRegistry.remoteToolSnapshot(for: pane.id),
        snapshot.address.remoteCapabilitySessionID == capability.sessionID,
        snapshot.address.connectionGeneration == resource.generation,
        snapshot.isFresh(at: Date())
      else { return context }
      let delivery = context.commandDeliveryTargetPane
      let lastTerminal = context.lastTerminalLikePane
      guard var resolved = (delivery?.id == pane.id ? delivery?.resolvedTerminalContext : nil)
        ?? (lastTerminal?.id == pane.id ? lastTerminal?.resolvedTerminalContext : nil)
      else { return context }
      resolved.remoteTools = snapshot
      return applying(resolved, to: context, pane: pane)
    }
    guard let directory = graph.ownerDirectory(for: pane) else { return context }
    let now = Date()
    let snapshot = (read ?? (binding?.target == target ? observation : nil))?.provider(
      for: target.paneID, epoch: graph.handshake.cursor.identity.epoch, now: now)
    let active = snapshot?.registrations.filter(\.isCurrent) ?? []
    let toolDirectory = [RemoteToolKind.nvim, .tmux].compactMap { kind in
      active.first { $0.address.toolKind == kind && $0.cwd?.hasPrefix("/") == true }
    }.first
    let cwd = toolDirectory?.cwd ?? directory.path
    let source =
      toolDirectory.map {
        $0.address.toolKind == .nvim ? TerminalContextCWDSource.nvimPlugin : .tmuxActivePane
      } ?? directory.source
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: workspace.id, workspaceTabID: target.tabID, paneContentID: target.paneID,
      paneKind: .terminal, resolvedAt: snapshot == nil ? .distantPast : now,
      remoteTools: snapshot, localCWD: cwd, cwdSource: source)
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
    if resolved.remoteTools != nil, let delivery = context.commandDeliveryTargetPane, delivery.id == pane.id {
      result.deliveryTargetPane = PaneActionContext(
        id: delivery.id, index: delivery.index, kind: delivery.kind, title: delivery.title,
        localCWD: resolved.localCWD, remoteCWD: delivery.remoteCWD, resolvedTerminalContext: resolved)
    }
    return result
  }

  private func target(in context: ActionContextSnapshot) -> Target? {
    guard let target = target(), context.workspaceTab?.id == target.tabID else { return nil }
    return target
  }

  private func target() -> Target? {
    guard let tab = graph?.workspaceStore.selectedTabStore.selectedTab else { return nil }
    let selected = tab.paneContents.first { $0.id == tab.focusState.selectedPaneContentID }
    let paneID =
      selected?.kind.isTerminalLike == true
      ? selected?.id : tab.focusState.lastFocusedTerminalLikePaneContentID
    guard let pane = tab.paneContents.first(where: { $0.id == paneID }), pane.kind.isTerminalLike
    else { return nil }
    return Target(tabID: tab.id, paneID: pane.id, kind: pane.kind)
  }

  private func activeTarget() -> Target? {
    guard let graph, graph.isDisplayed, graph.servicesAvailable,
      let target = target(), supports(target.kind)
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
      readTask = Task { [weak self] in
        while !Task.isCancelled {
          guard await self?.update(binding) == true else { return }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
    onChange?()
  }

  private func update(_ binding: Binding) async -> Bool {
    guard self.binding == binding, activeTarget() == binding.target else {
      reconcile()
      return false
    }
    let read = try? await read(binding.target)
    guard !Task.isCancelled, self.binding == binding, activeTarget() == binding.target else {
      reconcile()
      return false
    }
    let epoch = graph?.handshake.cursor.identity.epoch ?? ""
    let now = Date()
    let old = observation?.provider(for: binding.target.paneID, epoch: epoch, now: now)
    let new = read?.provider(for: binding.target.paneID, epoch: epoch, now: now)
    let expired = observation != nil && old == nil
    observation = new == nil ? nil : read
    if expired || RemoteToolPaletteContext.rowsChanged(previous: old, current: new) {
      onChange?()
    }
    return true
  }

  private func read(_ target: Target) async throws -> Read {
    guard let graph else { throw RemoteToolBridgeError.unavailable }
    return try await graph.serviceClient.execute(
      method: "tools.read", payload: ReadRequest(terminalID: target.paneID.rawValue),
      identity: graph.handshake.cursor.identity, returning: Read.self
    ).value
  }

  private func scope(_ binding: Binding, address: RemoteToolSessionAddress) -> [String: ActionPayload] {
    guard let graph else { return [:] }
    return [
      "forwarded_graph_id": .string(graph.id.uuidString),
      "forwarded_pane_id": .string(binding.target.paneID.rawValue),
      "pty_incarnation": .string(address.remoteCapabilitySessionID),
      "tool_connection_generation": .string(address.connectionGeneration),
      "tool_binding_id": .string(binding.id.uuidString),
    ]
  }

  private func perform(_ request: ActionRequest, action: RemoteToolActionRequest) async throws {
    let incarnation = action.address.remoteCapabilitySessionID
    guard let binding, activeTarget() == binding.target,
      scope(binding, address: action.address.session).allSatisfy({ request.payload[$0.key] == $0.value })
    else { throw RemoteToolBridgeError.staleRegistration }

    let id = UUID()
    let task = Task { [weak self] in
      guard let self, let graph else { throw RemoteToolBridgeError.unavailable }
      if binding.target.kind == .sshTerminal {
        guard self.binding == binding, activeTarget() == binding.target,
          graph.terminalRuntimeRegistry.managedSSHResource(for: binding.target.paneID) != nil,
          RemoteToolActions.action(request, context: graph.actionContext(), paneKind: .sshTerminal)
            == action
        else { throw RemoteToolBridgeError.staleRegistration }
        try Task.checkCancellation()
        try await graph.terminalRuntimeRegistry.performRemoteToolAction(action)
        return
      }
      let latest = try await read(binding.target)
      guard self.binding == binding, activeTarget() == binding.target,
        RemoteToolActions.action(
          request, context: resolve(graph.actionContext(), reading: latest), paneKind: .terminal
        ) == action
      else { throw RemoteToolBridgeError.staleRegistration }
      try Task.checkCancellation()
      _ = try await graph.serviceClient.execute(
        method: "tools.action",
        payload: Dispatch(
          terminalID: binding.target.paneID.rawValue, incarnation: incarnation, action: action),
        identity: graph.handshake.cursor.identity, returning: Receipt.self)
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
