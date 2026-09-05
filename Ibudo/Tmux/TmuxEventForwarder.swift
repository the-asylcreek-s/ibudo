import Foundation
import IbudoCore

struct TmuxEventBinding: Equatable {
  let paneID: PaneContentID
  let session: TmuxObservationSession
  let clientName: String

  init?(paneID: PaneContentID, provider: TmuxTerminalContextProviderSnapshot) {
    guard provider.status == .available,
      let socketPath = provider.socketPath, socketPath.hasPrefix("/"),
      let serverPID = provider.serverPID,
      let sessionID = provider.activeSessionID, sessionID.hasPrefix("$"),
      let client = provider.clientIdentity,
      let clientName = client.clientTarget,
      let proofSource = client.proofSource, ["tty", "pane_tty"].contains(proofSource),
      client.proofValue?.isEmpty == false
    else { return nil }
    self.paneID = paneID
    self.session = TmuxObservationSession(
      socketPath: socketPath, serverPID: serverPID, sessionID: sessionID)
    self.clientName = clientName
  }
}

@MainActor
final class TmuxEventForwarder {
  typealias ObserverFactory = (
    URL, TmuxObservationSession, @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws -> (any TmuxEventObserving)?

  private struct Observation {
    let token: UUID
    let observer: any TmuxEventObserving
  }

  private var bindings: [PaneContentID: TmuxEventBinding] = [:]
  private var bindingTokens: [PaneContentID: UUID] = [:]
  private var observations: [TmuxObservationSession: Observation] = [:]
  private var pendingDelivery: Task<Void, Never>?
  private let runner: any TmuxCommandRunning
  private let makeObserver: ObserverFactory
  private let isCurrent: (TmuxEventBinding) -> Bool
  private let isSelected: (PaneContentID) -> Bool
  private let deliver: (TmuxPaneEvent, String, PaneContentID, Bool) -> Void
  private let clientChanged: (PaneContentID) -> Void

  init(
    runner: any TmuxCommandRunning,
    makeObserver: ObserverFactory? = nil,
    isCurrent: @escaping (TmuxEventBinding) -> Bool,
    isSelected: @escaping (PaneContentID) -> Bool,
    deliver: @escaping (TmuxPaneEvent, String, PaneContentID, Bool) -> Void,
    clientChanged: @escaping (PaneContentID) -> Void
  ) {
    self.runner = runner
    self.makeObserver =
      makeObserver ?? { url, session, receive in
        try runner.observe(executableURL: url, session: session, onEvents: receive)
      }
    self.isCurrent = isCurrent
    self.isSelected = isSelected
    self.deliver = deliver
    self.clientChanged = clientChanged
  }

  func reconcile(_ binding: TmuxEventBinding?, for paneID: PaneContentID, executableURL: URL?) {
    if bindings[paneID] != binding {
      bindingTokens[paneID] = binding.map { _ in UUID() }
    }
    bindings[paneID] = binding
    removeUnusedObservers()
    guard let binding, let executableURL else { return }
    if observations[binding.session]?.observer.isRunning == true { return }
    let token = UUID()
    let session = binding.session
    guard
      let observer = try? makeObserver(
        executableURL, session,
        { [weak self] events in
          guard let self, self.observations[session]?.token == token else { return }
          self.receiveClientChanges(events, session: session)
          let bindingTokens = self.bindingTokens
          let previous = self.pendingDelivery
          self.pendingDelivery = Task { @MainActor [weak self] in
            await previous?.value
            await self?.receive(
              events, session: session, token: token, bindingTokens: bindingTokens,
              executableURL: executableURL)
          }
        })
    else { return }
    observations[session] = Observation(token: token, observer: observer)
  }

  func remove(_ paneID: PaneContentID) {
    bindings.removeValue(forKey: paneID)
    bindingTokens.removeValue(forKey: paneID)
    removeUnusedObservers()
  }

  func invalidateUnlessMatching(_ hint: TmuxTerminalIdentityHint?, for paneID: PaneContentID) {
    guard let binding = bindings[paneID] else { return }
    guard let hint, hint.socketPath == binding.session.socketPath,
      hint.serverPID == binding.session.serverPID,
      let proofSource = hint.focusedTerminalProofSource, ["tty", "pane_tty"].contains(proofSource),
      hint.focusedTerminalProofValue?.isEmpty == false
    else {
      remove(paneID)
      return
    }
  }

  func stop() {
    bindings.removeAll()
    bindingTokens.removeAll()
    removeUnusedObservers()
  }

  func waitForPendingEvents() async {
    await pendingDelivery?.value
  }

  private func removeUnusedObservers() {
    let sessions = Set(bindings.values.map(\.session))
    for session in observations.keys where !sessions.contains(session) {
      observations.removeValue(forKey: session)?.observer.stop()
    }
  }

  private func receiveClientChanges(_ events: [TmuxControlEvent], session: TmuxObservationSession) {
    for event in events {
      let changedClient: String?
      switch event {
      case .clientDetached(let name): changedClient = name
      case .clientSessionChanged(let name, let newSession):
        changedClient = newSession == session.sessionID ? nil : name
      case .pane: changedClient = nil
      }
      if let changedClient {
        let removed = bindings.values.filter {
          $0.session == session && $0.clientName == changedClient
        }.map(\.paneID)
        for paneID in removed {
          remove(paneID)
          clientChanged(paneID)
        }
      }
    }
  }

  private func receive(
    _ events: [TmuxControlEvent], session: TmuxObservationSession, token: UUID,
    bindingTokens receivedBindingTokens: [PaneContentID: UUID], executableURL: URL
  ) async {
    guard observations[session]?.token == token else { return }
    let paneEvents = events.compactMap { event -> (String, TmuxPaneEvent)? in
      guard case .pane(let paneID, let kind) = event else { return nil }
      return (paneID, kind)
    }
    guard !paneEvents.isEmpty, observations[session]?.token == token else { return }
    let result = await runner.run(
      TmuxCommandRequest(
        executableURL: executableURL,
        argv: [
          "-S", session.socketPath, "list-clients", "-f", "#{==:#{client_control_mode},0}", "-F",
          "client|#{pid}|#{client_name}|#{client_tty}|#{pane_tty}|#{session_id}|#{pane_id}",
          ";", "list-panes", "-a", "-F", "pane|#{pane_id}|#{session_id}",
        ], timeout: 0.75))
    guard case .success(let output) = result, observations[session]?.token == token else { return }
    let candidates = bindings.values.filter {
      $0.session.socketPath == session.socketPath && $0.session.serverPID == session.serverPID
        && receivedBindingTokens[$0.paneID] == bindingTokens[$0.paneID]
        && isCurrent($0)
    }
    let rows = output.split(separator: "\n").map {
      $0.split(separator: "|", omittingEmptySubsequences: false)
    }
    for (tmuxPaneID, kind) in paneEvents {
      let owners = candidates.compactMap { binding -> (TmuxEventBinding, Bool)? in
        guard bindings[binding.paneID] == binding, isCurrent(binding),
          let client = rows.first(where: {
            $0.count == 7 && $0[0] == "client" && Int($0[1]) == binding.session.serverPID
              && $0[2] == binding.clientName && $0[5] == binding.session.sessionID
          }),
          rows.contains(where: {
            $0.count == 3 && $0[0] == "pane" && $0[1] == tmuxPaneID
              && $0[2] == binding.session.sessionID
          })
        else { return nil }
        return (binding, client[6] == tmuxPaneID)
      }.sorted {
        if $0.1 != $1.1 { return $0.1 }
        let leftSelected = isSelected($0.0.paneID)
        let rightSelected = isSelected($1.0.paneID)
        if leftSelected != rightSelected { return leftSelected }
        return $0.0.paneID.rawValue < $1.0.paneID.rawValue
      }
      guard let owner = owners.first, owner.0.session == session else { continue }
      deliver(kind, tmuxPaneID, owner.0.paneID, owner.1)
    }
  }
}
