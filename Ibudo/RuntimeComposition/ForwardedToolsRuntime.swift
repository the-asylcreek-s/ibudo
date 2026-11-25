import Foundation
import IbudoCommands
import IbudoCore

@MainActor
final class ForwardedToolsRuntime {
  private static let methods: Set<String> = ["tools.read", "tools.action"]
  private static let scopeFields = [
    "forwarded_graph_id", "forwarded_pane_id", "pty_incarnation", "tool_binding_id",
  ]

  private struct Target: Equatable {
    let tabID: WorkspaceTabID
    let paneID: PaneContentID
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
  private var readTask: Task<Void, Never>?
  private var actions: [UUID: Task<Void, Error>] = [:]
  var onChange: (@MainActor () -> Void)?

  init(graph: ForwardedWorkspaceGraph) { self.graph = graph }

  private var isSupported: Bool {
    graph.map { Self.methods.isSubset(of: $0.handshake.info.methods) } ?? false
  }

  func descriptors() -> [ActionDescriptor] {
    guard isSupported else { return [] }
    return RemoteToolActions.descriptors(
      paneKind: .terminal,
      scopeFields: Dictionary(
        uniqueKeysWithValues: Self.scopeFields.map { ($0, ActionPayloadField(.string)) })
    ) { [weak self] request, action in
      guard let self else { throw RemoteToolBridgeError.unavailable }
      try await perform(request, action: action)
    }
  }

  func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let binding, target(in: context.capturedActionContext) == binding.target,
      let snapshot = RemoteToolActions.snapshot(
        in: context.capturedActionContext, paneKind: .terminal),
      snapshot.address.paneContentID == binding.target.paneID.rawValue,
      snapshot.address == observation?.snapshot?.address
    else { return [] }
    return RemoteToolRootSearchSource(
      paneKind: .terminal,
      scopePayload: scope(binding, incarnation: snapshot.address.remoteCapabilitySessionID)
    ).rows(context: context)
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
      }), let directory = graph.ownerDirectory(for: pane)
    else { return context }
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
    var result = context
    result.lastTerminalLikePane = TerminalLikeActionContext(
      id: pane.id, sourcePaneTitle: pane.effectiveTitle, sourcePaneIndex: pane.displayIndex,
      localCWD: cwd, resolvedTerminalContext: resolved)
    if snapshot != nil, let delivery = context.commandDeliveryTargetPane, delivery.id == pane.id {
      result.deliveryTargetPane = PaneActionContext(
        id: delivery.id, index: delivery.index, kind: delivery.kind, title: delivery.title,
        localCWD: cwd, remoteCWD: delivery.remoteCWD, resolvedTerminalContext: resolved)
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
    guard let pane = tab.paneContents.first(where: { $0.id == paneID }), pane.kind == .terminal
    else { return nil }
    return Target(tabID: tab.id, paneID: pane.id)
  }

  private func activeTarget() -> Target? {
    guard isSupported, let graph, graph.isDisplayed, graph.servicesAvailable else { return nil }
    return target()
  }

  func reconcile() {
    let target = activeTarget()
    guard binding?.target != target else { return }
    readTask?.cancel()
    readTask = nil
    actions.values.forEach { $0.cancel() }
    observation = nil
    binding = target.map { Binding(target: $0) }
    if let binding {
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

  private func scope(_ binding: Binding, incarnation: String) -> [String: ActionPayload] {
    guard let graph else { return [:] }
    return [
      "forwarded_graph_id": .string(graph.id.uuidString),
      "forwarded_pane_id": .string(binding.target.paneID.rawValue),
      "pty_incarnation": .string(incarnation),
      "tool_binding_id": .string(binding.id.uuidString),
    ]
  }

  private func perform(_ request: ActionRequest, action: RemoteToolActionRequest) async throws {
    let incarnation = action.address.remoteCapabilitySessionID
    guard let binding, activeTarget() == binding.target,
      scope(binding, incarnation: incarnation).allSatisfy({ request.payload[$0.key] == $0.value })
    else { throw RemoteToolBridgeError.staleRegistration }

    let id = UUID()
    let task = Task { [weak self] in
      guard let self, let graph else { throw RemoteToolBridgeError.unavailable }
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
