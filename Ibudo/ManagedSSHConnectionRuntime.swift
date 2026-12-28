import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// The owner launches and retires connections and writes their state on the pane rows. This
/// runtime attaches viewers to the connection a row names and starts a reconnect on request.
@MainActor
final class ManagedSSHConnectionRuntime {
  static var retryDelayForTesting: Duration?
  private struct Attempt: Hashable {
    let connectionID: String
    let generation: String

    init(_ resource: ServerSSHConnectionResource) {
      connectionID = resource.connectionID
      generation = resource.generation
    }
  }

  private struct Viewer {
    var attempt: Attempt?
  }

  private let service: ServerSSHService
  private let registry: TerminalRuntimeRegistry
  private let workspaceStore: () -> WorkspaceStore
  private let didUpdate: (PaneContentRecord, WorkspaceTabID) -> Void
  private let didPrepare: (PaneContentID) -> Void
  private let didConnect: () -> Void
  private let sessionCommands: () -> ServerSessionCommands?
  /// The configuration a renderer is prepared with, read when the renderer is made so a reconnect
  /// uses the current one.
  private let configuration: () -> EffectiveTerminalConfiguration?
  private let supportsClose: Bool
  private let isActive: () -> Bool
  private var viewers: [PaneContentID: Viewer] = [:]
  private var connections: [Attempt: ServerSSHConnectionSnapshot] = [:]
  private var owner: ServerIdentity?
  private var observation: Task<Void, Never>?
  private var listingCursor: ServerChangeCursor?
  private var toolsWatch: Task<Void, Never>?
  private var watchedTools: [String: UInt64] = [:]
  private var reconnecting: Set<PaneContentID> = []

  init(
    service: ServerSSHService, registry: TerminalRuntimeRegistry,
    workspaceStore: @escaping () -> WorkspaceStore,
    didUpdate: @escaping (PaneContentRecord, WorkspaceTabID) -> Void,
    didPrepare: @escaping (PaneContentID) -> Void = { _ in },
    didConnect: @escaping () -> Void = {},
    sessionCommands: @escaping () -> ServerSessionCommands? = { nil },
    configuration: @escaping () -> EffectiveTerminalConfiguration? = { nil },
    supportsClose: Bool = true,
    isActive: @escaping () -> Bool = { true }
  ) {
    self.isActive = isActive
    self.service = service
    self.registry = registry
    self.workspaceStore = workspaceStore
    self.didUpdate = didUpdate
    self.didPrepare = didPrepare
    self.didConnect = didConnect
    self.sessionCommands = sessionCommands
    self.configuration = configuration
    self.supportsClose = supportsClose
  }

  func prepare(_ pane: PaneContentRecord) {
    // A hidden, suspended or retired graph has no viewers; observing for it would poll the server forever.
    guard pane.sshTerminalContext != nil, isActive() else { return }
    if viewers[pane.id] == nil { viewers[pane.id] = Viewer() }
    if owner != nil { reconcile(pane.id) }
    observe()
  }

  /// A viewer's pane rows changed: the row names the attempt to show.
  func rowsChanged() {
    // Before the first listing there is nothing to attach to; the listing reconciles every viewer.
    guard owner != nil else { return }
    for paneID in Array(viewers.keys) { reconcile(paneID, refreshUnwatched: false) }
  }

  /// Whether `reconnect` would run now for a pane this runtime views; only viewers are rebound afterwards.
  func canReconnect(_ paneID: PaneContentID) -> Bool {
    guard viewers[paneID] != nil, let context = currentPane(paneID)?.sshTerminalContext,
      case .profile = context.launchIdentity
    else { return false }
    return context.canReconnect
  }

  func reconnect(_ paneID: PaneContentID) async -> Bool {
    guard canReconnect(paneID), let commands = sessionCommands(),
      let context = currentPane(paneID)?.sshTerminalContext
    else { return false }
    // A second press joins the attempt under way, which reports its own failure.
    guard reconnecting.insert(paneID).inserted else { return true }
    defer { reconnecting.remove(paneID) }
    do {
      try await commands.reconnectSSH(
        paneID: paneID.rawValue, expectedGeneration: context.serverResource?.generation)
      didConnect()
      return true
    } catch {
      return false
    }
  }

  private func observe() {
    guard observation == nil, !viewers.isEmpty else { return }
    observation = Task { [weak self, service] in
      var backoff = RetryBackoff()
      while !Task.isCancelled {
        do {
          let listing = try await service.connections()
          try Task.checkCancellation()
          backoff.reset()
          self?.apply(listing)
          let cursor = listing.cursor
          while !Task.isCancelled {
            let next = try await service.client.waitForChanges(after: cursor, domains: [.sshConnections])
            if next != cursor { break }
          }
        } catch {
          if Task.isCancelled { return }
          // A transport failure is not a process transition. Re-establish the observation.
          guard self?.isActive() == true else {
            self?.observation = nil
            self?.toolsWatch?.cancel()
            self?.toolsWatch = nil
            return
          }
          try? await Task.sleep(for: Self.retryDelayForTesting ?? backoff.nextDelay())
        }
      }
    }
  }

  private func apply(_ listing: ServerServiceResult<[ServerSSHConnectionSnapshot]>) {
    owner = listing.cursor.identity
    listingCursor = listing.cursor
    connections = [:]
    for snapshot in listing.value where !snapshot.closed {
      connections[Attempt(snapshot.resource)] = snapshot
    }
    for paneID in Array(viewers.keys) { reconcile(paneID, refreshUnwatched: true) }
  }

  private func reconcile(_ paneID: PaneContentID, refreshUnwatched: Bool = true) {
    guard let owner, let viewer = viewers[paneID],
      let pane = currentPane(paneID), let context = pane.sshTerminalContext,
      let workspace = workspaceStore().workspace(containingPaneContentID: paneID),
      let tabID = workspace.workspaceTabID
    else {
      viewers.removeValue(forKey: paneID)
      return
    }
    guard let rowResource = context.serverResource else {
      if registry.managedSSHResource(for: paneID) != nil {
        registry.detachFromLayout(paneID)
        publish(paneID, tabID: tabID)
      }
      viewers[paneID]?.attempt = nil
      return
    }
    let attempt = Attempt(rowResource)
    let attached = registry.managedSSHResource(for: paneID).map(Attempt.init)
    var changed = false
    // A down process can have already cleared its capability binding while leaving the old
    // terminal renderer alive to show the failure.
    if attached.map({ $0 != attempt }) ?? false || viewer.attempt.map({ $0 != attempt }) ?? false {
      registry.detachRenderer(paneID)
      changed = true
    }
    viewers[paneID]?.attempt = attempt
    guard let snapshot = connections[attempt] else {
      if changed { publish(paneID, tabID: tabID) }
      return
    }
    if isActive(), registry.managedSSHResource(for: paneID) == nil,
      snapshot.resource.owner == owner,
      snapshot.state == .authenticating || snapshot.state == .connected
    {
      registry.discardDestroyedEntry(paneID)
      _ = registry.prepareManagedSSHTerminal(ManagedSSHTerminalPreparationRequest(
        workspaceTabID: tabID, paneContentID: paneID, paneIndex: pane.displayIndex,
        launchIdentity: context.launchIdentity, resource: snapshot.resource,
        effectiveConfiguration: configuration()))
      didPrepare(paneID)
      changed = true
    }
    registry.applyManagedSSHConnection(snapshot, for: paneID)
    if changed { publish(paneID, tabID: tabID) }
    // A watched pane is refreshed by its tools wait; a listing only reads one that has no cursor yet.
    if snapshot.helper?.state == "ready",
      changed || (refreshUnwatched && registry.managedSSHToolsTarget(for: paneID) == nil)
    {
      Task {
        await registry.refreshManagedSSHTools(for: paneID)
        syncToolsWatch()
      }
    }
  }

  /// The owner terminals to wait on, each with the lowest stamp any viewer of it has read.
  private func toolsTargets() -> [String: UInt64] {
    var targets: [String: UInt64] = [:]
    for paneID in viewers.keys {
      guard let target = registry.managedSSHToolsTarget(for: paneID) else { continue }
      targets[target.terminalID] = min(targets[target.terminalID] ?? .max, target.after)
    }
    return targets
  }

  /// Parks one wait over every viewer's terminal; a wake reads only the panes whose terminal changed.
  /// Cursors live in the registry, so restarting the wait cannot lose a change.
  private func syncToolsWatch() {
    guard isActive(), listingCursor != nil else { return }
    let targets = toolsTargets()
    if toolsWatch != nil, targets == watchedTools { return }
    toolsWatch?.cancel()
    toolsWatch = nil
    watchedTools = targets
    if targets.isEmpty { return }
    toolsWatch = Task { [weak self, service] in
      var backoff = RetryBackoff()
      var waitCursor = self?.listingCursor
      while !Task.isCancelled {
        // No strong self across the parked wait. Nothing suspends between the cancellation check
        // above and a `toolsWatch = nil` below, so a replaced task never clears its successor.
        guard let cursor = waitCursor ?? self?.listingCursor, let targets = self?.toolsTargets()
        else { return }
        self?.watchedTools = targets
        guard !targets.isEmpty else {
          self?.toolsWatch = nil
          return
        }
        do {
          let reply = try await service.client.waitForToolsChange(
            after: cursor,
            terminals: targets.map { ServerToolsWaitTarget(terminalID: $0.key, after: $0.value) })
          try Task.checkCancellation()
          // An old server cannot name the terminals; listings keep refreshing its panes.
          guard let changed = reply.toolsTerminalIDs else {
            self?.toolsWatch = nil
            return
          }
          waitCursor = reply.cursor
          await self?.refreshChangedTools(Set(changed))
          // A successful read moves its cursor past the stamp. One that did not move failed, or was
          // merged into a read still in flight; back off rather than wake on the same stamp at once.
          let read = self?.toolsTargets() ?? [:]
          if changed.contains(where: { read[$0] == targets[$0] }) {
            try? await Task.sleep(for: Self.retryDelayForTesting ?? backoff.nextDelay())
          } else {
            backoff.reset()
          }
        } catch {
          if Task.isCancelled { return }
          // Re-read the latest listing cursor; this also recovers a stale one.
          waitCursor = nil
          guard self?.isActive() == true else {
            self?.toolsWatch = nil
            return
          }
          try? await Task.sleep(for: Self.retryDelayForTesting ?? backoff.nextDelay())
        }
      }
    }
  }

  private func refreshChangedTools(_ terminalIDs: Set<String>) async {
    for paneID in Array(viewers.keys) {
      guard !Task.isCancelled else { break }
      guard let target = registry.managedSSHToolsTarget(for: paneID),
        terminalIDs.contains(target.terminalID)
      else { continue }
      // Unstructured, so a restarted watch cannot cancel a read halfway.
      await Task { await registry.refreshManagedSSHTools(for: paneID) }.value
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
    toolsWatch?.cancel()
    toolsWatch = nil
    watchedTools = [:]
    listingCursor = nil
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
