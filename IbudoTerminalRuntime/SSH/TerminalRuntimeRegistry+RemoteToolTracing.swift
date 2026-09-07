import IbudoCore

extension TerminalRuntimeRegistry {
  internal func recordRemoteToolDiagnostic(
    _ event: RemoteToolBridgeDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    guard sshRemoteCapabilityGenerations[paneContentID] == generation else { return }
    recordRemoteToolDiagnosticTrace(event)
  }

  internal func recordRemoteToolDiagnosticTrace(_ event: RemoteToolBridgeDiagnosticEvent) {
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.remote_tool_operation",
        paneContentID: "remote-tool",
        state: .recorded,
        metadataAttributes: event.attributes
      ))
  }
}
