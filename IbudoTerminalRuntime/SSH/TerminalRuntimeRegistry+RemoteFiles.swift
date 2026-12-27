import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public struct SSHCapturedPreviewSourceIdentity: Sendable {
  fileprivate let target: TerminalContextTarget
  fileprivate let processGeneration: SSHProcessGeneration
  fileprivate let launchIdentity: SSHPaneLaunchIdentity
  fileprivate let projectionRevision: UInt64?
  fileprivate var capturedRoot: String? = nil
}

public struct SSHSelectedRemoteFilesAuthorization: Sendable {
  public let sourceIdentity: SSHCapturedPreviewSourceIdentity
  public let selectionRevision: UInt64
  public let currentSelectionRevision: @MainActor @Sendable () -> UInt64?

  public init(
    sourceIdentity: SSHCapturedPreviewSourceIdentity, selectionRevision: UInt64,
    currentSelectionRevision: @escaping @MainActor @Sendable () -> UInt64?
  ) {
    self.sourceIdentity = sourceIdentity
    self.selectionRevision = selectionRevision
    self.currentSelectionRevision = currentSelectionRevision
  }
}

public struct SSHCapturedPreviewReadAuthorization: Sendable {
  public let sourceIdentity: SSHCapturedPreviewSourceIdentity
  public let previewPaneContentID: PaneContentID
  public let sourceLaunchIdentity: SSHPaneLaunchIdentity
  let requiresStableTerminalFocus: Bool
  public let focusRevision: UInt64
  public let currentFocusRevision: @MainActor @Sendable (PaneContentID) -> UInt64?

  public init(
    previewPaneContentID: PaneContentID, sourceLaunchIdentity: SSHPaneLaunchIdentity,
    sourceIdentity: SSHCapturedPreviewSourceIdentity,
    focusRevision: UInt64, requiresStableTerminalFocus: Bool = true,
    currentFocusRevision: @escaping @MainActor @Sendable (PaneContentID) -> UInt64?
  ) {
    self.sourceIdentity = sourceIdentity
    self.previewPaneContentID = previewPaneContentID
    self.sourceLaunchIdentity = sourceLaunchIdentity
    self.focusRevision = focusRevision
    self.requiresStableTerminalFocus = requiresStableTerminalFocus
    self.currentFocusRevision = currentFocusRevision
  }
}

extension TerminalRuntimeRegistry {
  public func managedSSHPreviewContext(
    _ location: RemoteFileLocation, resource: ServerSSHConnectionResource,
    workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> ResolvedTerminalContextSnapshot? {
    let paneID = location.sourcePaneContentID
    guard managedSSHResource(for: paneID) == resource,
      let capability = sshRemoteCapabilitySnapshot(for: paneID), capability.state == .ready,
      let sessionID = capability.sessionID, !sessionID.isEmpty
    else { return nil }
    return ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID, workspaceTabID: tabID, paneContentID: paneID,
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: capability.generation, remoteCapabilitySessionID: sessionID,
      remoteCWD: RemoteLocation(
        authority: location.launchIdentity.address, path: location.rootPath, trust: .reported),
      cwdSource: .sshRemote)
  }

  public func captureRemotePreviewSource(
    target: TerminalContextTarget
  ) throws -> SSHCapturedPreviewSourceIdentity {
    let paneID = target.paneContentID
    guard let root = target.path, let binding = sshRemoteCWDBindings[paneID],
      let process = sshProcessLifecycleStore.snapshot(for: paneID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running,
      let generation = sshRemoteCapabilityGenerations[paneID], !generation.isEnded,
      generation == target.remoteConnectionGeneration,
      let snapshot = sshRemoteCapabilitySnapshots[paneID], snapshot.state == .ready,
      snapshot.sessionID == target.remoteCapabilitySessionID,
      SSHRemoteFilesContextValidation.accepts(
        target: target, root: root, processGeneration: binding.processGeneration,
        launchIdentity: binding.launchIdentity, cwd: sshRemoteCWDSnapshots[paneID],
        fallback: sshRemoteFallbackCWDs[paneID], tools: remoteToolSnapshots[paneID])
    else { throw SSHRemoteFilesError.staleContext }
    return .init(
      target: target, processGeneration: binding.processGeneration,
      launchIdentity: binding.launchIdentity,
      projectionRevision: target.remoteTool == nil
        ? sshRemoteCWDTransitionRevisions[paneID] : remoteToolTransitionRevisions[paneID])
  }

  public func captureRemoteResourceSource(
    target: TerminalContextTarget, root: String
  ) throws -> SSHCapturedPreviewSourceIdentity {
    _ = try SSHRemoteFilesRequest(method: .stat, root: root, path: root)
    let paneID = target.paneContentID
    guard target.locality == .remote, let binding = sshRemoteCWDBindings[paneID],
      let process = sshProcessLifecycleStore.snapshot(for: paneID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running,
      let generation = sshRemoteCapabilityGenerations[paneID], !generation.isEnded,
      generation == target.remoteConnectionGeneration,
      let snapshot = sshRemoteCapabilitySnapshots[paneID], snapshot.state == .ready,
      snapshot.sessionID == target.remoteCapabilitySessionID
    else { throw SSHRemoteFilesError.staleContext }
    return .init(
      target: target, processGeneration: binding.processGeneration,
      launchIdentity: binding.launchIdentity, projectionRevision: nil, capturedRoot: root)
  }

  public func isCurrentRemotePreviewSource(
    _ sourceIdentity: SSHCapturedPreviewSourceIdentity
  ) -> Bool {
    let current: SSHCapturedPreviewSourceIdentity?
    if let root = sourceIdentity.capturedRoot {
      current = try? captureRemoteResourceSource(target: sourceIdentity.target, root: root)
    } else {
      current = try? captureRemotePreviewSource(target: sourceIdentity.target)
    }
    guard let current else {
      return false
    }
    return current.processGeneration == sourceIdentity.processGeneration
      && current.launchIdentity == sourceIdentity.launchIdentity
      && current.projectionRevision == sourceIdentity.projectionRevision
  }

  public func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest
  ) async throws -> SSHRemoteFilesResponse {
    try await readRemoteFiles(target: target, request: request, capturedPreview: nil)
  }

  public func readSelectedRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    authorization: SSHSelectedRemoteFilesAuthorization
  ) async throws -> SSHRemoteFilesResponse {
    try await readRemoteFiles(
      target: target, request: request, capturedPreview: nil, selectedSource: authorization)
  }

  public func readCapturedRemotePreview(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    authorization: SSHCapturedPreviewReadAuthorization
  ) async throws -> SSHRemoteFilesResponse {
    try await readRemoteFiles(target: target, request: request, capturedPreview: authorization)
  }

  /// A folder's file index, read under the same rules as any other read of that folder: the
  /// pane's focus, session and connection generation must be the ones the caller captured, before
  /// the request and after the reply.
  public func readRemoteIndex(
    target: TerminalContextTarget, request: SSHFileIndexRequest,
    selected: SSHSelectedRemoteFilesAuthorization? = nil,
    captured: SSHCapturedPreviewReadAuthorization? = nil
  ) async throws -> SSHFileIndexResponse {
    try await performRemoteFiles(
      target: target, root: request.root, capturedPreview: captured, selectedSource: selected,
      record: { _, _, _ in }
    ) { resource, sessionID in
      guard let managedSSHIndexRequest else { throw SSHRemoteFilesError.unavailable }
      return try await managedSSHIndexRequest(resource, sessionID, request)
    }
  }

  private func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    capturedPreview: SSHCapturedPreviewReadAuthorization?,
    selectedSource: SSHSelectedRemoteFilesAuthorization? = nil
  ) async throws -> SSHRemoteFilesResponse {
    try await performRemoteFiles(
      target: target, root: request.root, capturedPreview: capturedPreview,
      selectedSource: selectedSource,
      record: { response, error, started in
        recordRemoteFiles(request: request, response: response, error: error, started: started)
      }
    ) { resource, sessionID in
      guard let managedSSHFilesRequest else { throw SSHRemoteFilesError.unavailable }
      let frame = try await managedSSHFilesRequest(
        resource, sessionID, JSONEncoder().encode(request))
      return try SSHRemoteFilesResponse.decode(frame: frame, for: request)
    }
  }

  private func performRemoteFiles<Response: Sendable>(
    target: TerminalContextTarget, root: String,
    capturedPreview: SSHCapturedPreviewReadAuthorization?,
    selectedSource: SSHSelectedRemoteFilesAuthorization?,
    record: (Response?, SSHRemoteFilesError?, ContinuousClock.Instant) -> Void,
    send: (ServerSSHConnectionResource, String) async throws -> Response
  ) async throws -> Response {
    let started = ContinuousClock.now
    do {
      guard let binding = sshRemoteCWDBindings[target.paneContentID] else {
        throw SSHRemoteFilesError.staleContext
      }
      let focusRevision = remoteFilesFocusRevision
      let projectionRevision =
        target.remoteTool == nil
        ? sshRemoteCWDTransitionRevisions[target.paneContentID]
        : remoteToolTransitionRevisions[target.paneContentID]
      try validateRemoteFiles(
        target, root: root, binding: binding, focusRevision: focusRevision,
        projectionRevision: projectionRevision, capturedPreview: capturedPreview,
        selectedSource: selectedSource)
      do {
        guard let resource = binding.managedResource,
          let sessionID = target.remoteCapabilitySessionID
        else { throw SSHRemoteFilesError.unavailable }
        let response = try await send(resource, sessionID)
        try validateRemoteFiles(
          target, root: root, binding: binding, focusRevision: focusRevision,
          projectionRevision: projectionRevision, capturedPreview: capturedPreview,
          selectedSource: selectedSource)
        try Task.checkCancellation()
        record(response, nil, started)
        return response
      } catch {
        try validateRemoteFiles(
          target, root: root, binding: binding, focusRevision: focusRevision,
          projectionRevision: projectionRevision, capturedPreview: capturedPreview,
          selectedSource: selectedSource, failure: SSHRemoteFilesContextValidation.error(error))
        throw error
      }
    } catch {
      let mapped = SSHRemoteFilesContextValidation.error(error)
      record(nil, mapped, started)
      throw mapped
    }
  }

  private func validateRemoteFiles(
    _ target: TerminalContextTarget, root: String,
    binding: SSHRemoteCWDProcessBinding, focusRevision: UInt64, projectionRevision: UInt64?,
    capturedPreview: SSHCapturedPreviewReadAuthorization?,
    selectedSource: SSHSelectedRemoteFilesAuthorization?, failure: SSHRemoteFilesError? = nil
  ) throws {
    let paneID = target.paneContentID
    let savedRoot = capturedPreview?.sourceIdentity.capturedRoot
    if let source = capturedPreview?.sourceIdentity ?? selectedSource?.sourceIdentity {
      let currentProjectionRevision =
        target.remoteTool == nil
        ? sshRemoteCWDTransitionRevisions[paneID] : remoteToolTransitionRevisions[paneID]
      guard source.target == target,
        source.processGeneration == binding.processGeneration,
        source.launchIdentity == binding.launchIdentity,
        savedRoot != nil || source.projectionRevision == currentProjectionRevision
      else { throw SSHRemoteFilesError.staleContext }
    }
    if let selectedSource {
      guard selectedSource.currentSelectionRevision() == selectedSource.selectionRevision else {
        throw SSHRemoteFilesError.staleContext
      }
    } else if let capturedPreview {
      guard capturedPreview.previewPaneContentID != paneID,
        capturedPreview.sourceLaunchIdentity == binding.launchIdentity,
        capturedPreview.currentFocusRevision(capturedPreview.previewPaneContentID)
          == capturedPreview.focusRevision
      else { throw SSHRemoteFilesError.staleContext }
    } else {
      guard focusedPaneContentID == paneID else { throw SSHRemoteFilesError.staleContext }
    }
    guard target.locality == .remote,
      (savedRoot ?? target.path).map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true,
      selectedSource != nil || capturedPreview?.requiresStableTerminalFocus == false
        || remoteFilesFocusRevision == focusRevision,
      let current = sshRemoteCWDBindings[paneID],
      current.processGeneration == binding.processGeneration,
      current.launchIdentity == binding.launchIdentity,
      current.managedResource == binding.managedResource,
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
    if savedRoot != nil { return }
    let currentRevision =
      target.remoteTool == nil
      ? sshRemoteCWDTransitionRevisions[paneID] : remoteToolTransitionRevisions[paneID]
    guard currentRevision == projectionRevision,
      snapshot.sessionID == target.remoteCapabilitySessionID,
      SSHRemoteFilesContextValidation.accepts(
        target: target, root: root, processGeneration: binding.processGeneration,
        launchIdentity: binding.launchIdentity, cwd: sshRemoteCWDSnapshots[paneID],
        fallback: sshRemoteFallbackCWDs[paneID], tools: remoteToolSnapshots[paneID])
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
            SSHRemoteCapabilityDiagnosticEvent.elapsedMilliseconds(since: started)))),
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
    switch response {
    case .list(let entries, _), .truncatedList(let entries, _):
      attributes["files_count"] = String(min(SSHRemoteFilesLimits.maximumEntries, entries.count))
    default: break
    }
    if case .read(let read) = response,
      let byteCount = read.data?.count ?? read.text?.utf8.count
    {
      attributes["files_bytes"] = String(min(65_536, byteCount))
    }
    traceRecorder?(
      .init(
        name: "terminal.ssh.remote_files_operation", paneContentID: "remote-files",
        state: .recorded, metadataAttributes: attributes))
  }
}
