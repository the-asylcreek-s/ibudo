import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest
  ) async throws -> SSHRemoteFilesResponse {
    let started = ContinuousClock.now
    do {
      guard let runtime = sshRemoteCapabilityRuntime as? any SSHRemoteFilesRuntimeManaging else {
        throw SSHRemoteFilesError.unavailable
      }
      guard let binding = sshRemoteCWDBindings[target.paneContentID] else {
        throw SSHRemoteFilesError.staleContext
      }
      let focusRevision = remoteFilesFocusRevision
      let projectionRevision =
        target.remoteTool == nil
        ? sshRemoteCWDTransitionRevisions[target.paneContentID]
        : remoteToolTransitionRevisions[target.paneContentID]
      try validateRemoteFiles(
        target, request: request, binding: binding, focusRevision: focusRevision,
        projectionRevision: projectionRevision)
      do {
        let response = try await runtime.readRemoteFiles(
          target: target, request: request, processGeneration: binding.processGeneration,
          launchIdentity: binding.launchIdentity)
        try validateRemoteFiles(
          target, request: request, binding: binding, focusRevision: focusRevision,
          projectionRevision: projectionRevision)
        try Task.checkCancellation()
        recordRemoteFiles(request: request, response: response, error: nil, started: started)
        return response
      } catch {
        try validateRemoteFiles(
          target, request: request, binding: binding, focusRevision: focusRevision,
          projectionRevision: projectionRevision,
          failure: SSHRemoteFilesContextValidation.error(error))
        throw error
      }
    } catch {
      let mapped = SSHRemoteFilesContextValidation.error(error)
      recordRemoteFiles(request: request, response: nil, error: mapped, started: started)
      throw mapped
    }
  }

  private func validateRemoteFiles(
    _ target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    binding: SSHRemoteCWDProcessBinding, focusRevision: UInt64, projectionRevision: UInt64?,
    failure: SSHRemoteFilesError? = nil
  ) throws {
    let paneID = target.paneContentID
    guard target.locality == .remote,
      target.path.map { SSHRemoteFilesRequest.pathsEqual($0, request.root) } == true,
      focusedPaneContentID == paneID, remoteFilesFocusRevision == focusRevision,
      let current = sshRemoteCWDBindings[paneID],
      current.processGeneration == binding.processGeneration,
      current.launchIdentity == binding.launchIdentity,
      let process = sshProcessLifecycleStore.snapshot(for: paneID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running,
      let generation = sshRemoteCapabilityGenerations[paneID], !generation.isEnded,
      generation == target.remoteConnectionGeneration
    else { throw SSHRemoteFilesError.staleContext }
    guard let snapshot = sshRemoteCapabilitySnapshots[paneID] else {
      throw SSHRemoteFilesError.unavailable
    }
    guard snapshot.sessionID == target.remoteCapabilitySessionID else {
      throw SSHRemoteFilesError.staleContext
    }
    if failure != nil && snapshot.state == .degraded { return }
    let projectionWasCleared =
      target.remoteTool == nil
      ? sshRemoteCWDSnapshots[paneID] == nil : remoteToolSnapshots[paneID] == nil
    if projectionWasCleared,
      failure == .deadline || failure == .protocolFailure || failure == .helperFailure
    {
      return
    }
    guard snapshot.state == .ready else { throw SSHRemoteFilesError.unavailable }
    let currentRevision =
      target.remoteTool == nil
      ? sshRemoteCWDTransitionRevisions[paneID] : remoteToolTransitionRevisions[paneID]
    guard currentRevision == projectionRevision,
      snapshot.sessionID == target.remoteCapabilitySessionID,
      SSHRemoteFilesContextValidation.accepts(
        target: target, root: request.root, processGeneration: binding.processGeneration,
        launchIdentity: binding.launchIdentity, cwd: sshRemoteCWDSnapshots[paneID],
        tools: remoteToolSnapshots[paneID])
    else { throw SSHRemoteFilesError.staleContext }
  }

  private func recordRemoteFiles(
    request: SSHRemoteFilesRequest, response: SSHRemoteFilesResponse?,
    error: SSHRemoteFilesError?, started: ContinuousClock.Instant
  ) {
    var attributes = [
      "files_method": request.method.rawValue,
      "files_result": "success",
      "files_duration_ms": String(
        min(
          600_000,
          max(
            0,
            SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(since: started)))),
    ]
    if let error {
      switch error {
      case .unavailable: attributes["files_result"] = "unavailable"
      case .staleContext: attributes["files_result"] = "stale_context"
      case .helperFailure: attributes["files_result"] = "helper_failure"
      case .protocolFailure: attributes["files_result"] = "protocol_failure"
      case .deadline: attributes["files_result"] = "deadline"
      case .cancelled: attributes["files_result"] = "cancelled"
      case .readFailure(let code):
        attributes["files_result"] = "read_failure"
        attributes["files_read_error"] = code.rawValue
      }
    }
    if case .list(let entries) = response {
      attributes["files_count"] = String(min(1024, entries.count))
    }
    if case .read(let read) = response, let text = read.text {
      attributes["files_bytes"] = String(min(65_536, text.utf8.count))
    }
    traceRecorder?(
      .init(
        name: "terminal.ssh.remote_files_operation", paneContentID: "remote-files",
        state: .recorded, metadataAttributes: attributes))
  }
}
