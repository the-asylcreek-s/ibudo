import Foundation
import IbudoCore

extension TerminalRuntimeRegistry {
  public var remoteToolDiagnostics: [RemoteToolDiagnosticHistory.Entry] {
    remoteToolDiagnosticHistory.entries
  }

  /// Current ownership only; ended capability snapshots remain available as historical state.
  public var activeRemoteCapabilityDiagnosticsCounts: (generations: Int, helperSessions: Int) {
    let sessions = sshRemoteCapabilityGenerations.filter { paneID, generation in
      guard let snapshot = sshRemoteCapabilitySnapshots[paneID] else { return false }
      return snapshot.generation == generation && snapshot.state != .ended
        && snapshot.sessionID != nil
    }.count
    return (sshRemoteCapabilityGenerations.count, sessions)
  }

  internal func recordRemoteToolDiagnostic(
    _ event: RemoteToolBridgeDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    if event.operation == .nvimComment {
      traceRecorder?(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.remote_tool_operation",
          workspaceTabID: entries[paneContentID]?.workspaceTabID,
          paneContentID: paneContentID, state: .recorded, metadataAttributes: event.attributes))
      return
    }
    guard sshRemoteCapabilityGenerations[paneContentID] == generation else { return }
    recordRemoteToolDiagnosticTrace(event)
  }

  internal func recordManagedRemoteToolAction(
    _ action: RemoteToolActionRequest, started: ContinuousClock.Instant, error: Error?
  ) {
    recordRemoteToolDiagnosticTrace(
      .init(
        operation: action.method == .selectTmux ? .selectTmux : .openNvim,
        result: error == nil ? .succeeded : .rejected,
        reason: error.map(RemoteToolDiagnosticLifecycle.reason) ?? .actionCompleted,
        toolKind: action.address.toolKind,
        durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
          since: started)))
  }

  internal func recordRemoteToolDiagnosticTrace(_ event: RemoteToolBridgeDiagnosticEvent) {
    remoteToolDiagnosticHistory.append(
      event, activeConnectionGenerationCount: sshRemoteCapabilityGenerations.count)
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.remote_tool_operation",
        paneContentID: "remote-tool",
        state: .recorded,
        metadataAttributes: event.attributes
      ))
  }
}
