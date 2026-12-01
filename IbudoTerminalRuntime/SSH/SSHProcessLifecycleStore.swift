import IbudoCore

@MainActor
final class SSHProcessLifecycleStore {
  var transitionHandler: SSHProcessTransitionHandler?

  private var snapshots: [PaneContentID: SSHProcessLifecycleSnapshot] = [:]

  func beginGeneration(for paneContentID: PaneContentID) -> SSHProcessLifecycleSnapshot {
    let initial = SSHProcessLifecycleSnapshot(generation: SSHProcessGeneration())
    snapshots[paneContentID] = initial
    transitionHandler?(paneContentID, initial)

    guard let launching = SSHProcessLifecycleReducer.reduce(
      initial,
      event: .launchRequested(generation: initial.generation)
    ) else {
      return initial
    }

    snapshots[paneContentID] = launching
    transitionHandler?(paneContentID, launching)
    return launching
  }

  func publishManaged(_ snapshot: ServerSSHConnectionSnapshot, for paneID: PaneContentID) {
    let process = SSHProcessLifecycleSnapshot(managed: snapshot)
    guard snapshots[paneID] != process else { return }
    snapshots[paneID] = process
    transitionHandler?(paneID, process)
  }

  func snapshot(for paneContentID: PaneContentID) -> SSHProcessLifecycleSnapshot? {
    snapshots[paneContentID]
  }

  @discardableResult
  func cancel(
    paneContentID: PaneContentID,
    generation: SSHProcessGeneration
  ) -> SSHProcessLifecycleSnapshot? {
    guard let current = snapshots[paneContentID], current.generation == generation,
      let next = SSHProcessLifecycleReducer.reduce(
        current,
        event: .cancelled(generation: generation)
      )
    else {
      return nil
    }
    snapshots[paneContentID] = next
    transitionHandler?(paneContentID, next)
    return next
  }

  @discardableResult
  func apply(
    _ evidence: SSHProcessEvidence,
    paneContentID: PaneContentID,
    generation: SSHProcessGeneration
  ) -> SSHProcessLifecycleSnapshot? {
    guard let current = snapshots[paneContentID], current.generation == generation else {
      return nil
    }

    let event: SSHProcessLifecycleEvent
    switch evidence {
    case .execSucceeded:
      event = .execSucceeded(generation: generation)
    case .launchFailed(let code):
      event = .launchFailed(generation: generation, code: code)
    case .exited(let status, let runtimeDurationNanos):
      event = .processExited(
        generation: generation,
        disposition: Self.disposition(for: status),
        runtimeDurationNanos: runtimeDurationNanos
      )
    }

    guard let next = SSHProcessLifecycleReducer.reduce(current, event: event) else {
      return nil
    }
    snapshots[paneContentID] = next
    transitionHandler?(paneContentID, next)
    return next
  }

  private static func disposition(for status: TerminalProcessExitStatus) -> SSHProcessExitDisposition {
    switch status {
    case .exited(let code):
      .exitStatus(code)
    case .signaled(let signal):
      .signal(signal)
    case .unknown:
      .unknown
    }
  }
}
