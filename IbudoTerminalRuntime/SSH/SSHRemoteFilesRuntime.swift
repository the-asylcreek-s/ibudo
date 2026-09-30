import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public protocol SSHRemoteFilesRuntimeManaging: Sendable {
  func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse
  func readCapturedRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest, root: String,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse

}

extension SSHRemoteFilesRuntimeManaging {
  public func readCapturedRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest, root: String,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse {
    throw SSHRemoteFilesError.unavailable
  }
}

extension SSHRemoteCapabilityRuntimeCoordinator: SSHRemoteFilesRuntimeManaging {
  public func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse {
    let store = try remoteFilesStore(
      target: target, processGeneration: processGeneration, launchIdentity: launchIdentity)
    return try await store.readRemoteFiles(
      target: target, request: request,
      processGeneration: processGeneration, launchIdentity: launchIdentity)
  }
  public func readCapturedRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest, root: String,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity
  ) async throws -> SSHRemoteFilesResponse {
    let store = try remoteFilesStore(
      target: target, processGeneration: processGeneration, launchIdentity: launchIdentity)
    return try await store.readRemoteFiles(target: target, request: request,
      processGeneration: processGeneration, launchIdentity: launchIdentity, capturedRoot: root)
  }

}

enum SSHRemoteFilesContextValidation {
  static func accepts(
    target: TerminalContextTarget, root: String,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity,
    cwd: SSHRemoteCWDSnapshot?, tools: RemoteToolProviderSnapshot?
  ) -> Bool {
    guard target.locality == .remote,
      target.path.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
    else { return false }
    if let address = target.remoteTool {
      guard let tools, tools.isFresh(at: Date()), tools.address == target.remoteSession,
        address.session == tools.address,
        tools.address.remoteCapabilitySessionID == target.remoteCapabilitySessionID,
        tools.address.paneContentID == target.paneContentID.rawValue,
        (address.toolKind == .nvim && target.cwdSource == .nvimPlugin)
          || (address.toolKind == .tmux && target.cwdSource == .tmuxActivePane)
      else { return false }
      return tools.registrations.contains {
        $0.address == address && $0.registrationGeneration == target.registrationGeneration
          && $0.isCurrent && $0.cwd.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
      }
    }
    guard target.cwdSource == .sshRemote, let cwd,
      cwd.paneContentID == target.paneContentID,
      cwd.processGeneration == processGeneration,
      cwd.capabilityConnectionGeneration == target.remoteConnectionGeneration,
      cwd.remoteCapabilitySessionID == target.remoteCapabilitySessionID,
      cwd.location.trust == .reported,
      cwd.location.path.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
    else { return false }
    return true
  }

  static func error(_ error: Error) -> SSHRemoteFilesError {
    if let error = error as? SSHRemoteFilesError { return error }
    if error is CancellationError { return .cancelled }
    if let error = error as? RemoteCapabilityFrameValidationError {
      switch error {
      case .deadline: return .deadline
      case .postCancellation: return .cancelled
      case .staleGeneration: return .staleContext
      default: return .protocolFailure
      }
    }
    if let error = error as? SSHRemoteCapabilityTransportError {
      switch error {
      case .preHandshakeUnavailable: return .unavailable
      case .transportClosed: return .helperFailure
      default: return .protocolFailure
      }
    }
    return .helperFailure
  }
}

extension SSHRemoteCapabilityStore {
  public func readRemoteFiles(
    target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    processGeneration expectedProcess: SSHProcessGeneration,
    launchIdentity expectedIdentity: SSHPaneLaunchIdentity,
    capturedRoot: String? = nil, deadline: Duration = .seconds(30)
  ) async throws -> SSHRemoteFilesResponse {
    let contextRevision = remoteFilesContextRevision
    func validate(afterRequest: Bool, acceptingFailure: Bool = false) throws {
      guard capturedRoot != nil || remoteFilesContextRevision == contextRevision else {
        throw SSHRemoteFilesError.staleContext
      }
      guard !generation.isEnded, generation == target.remoteConnectionGeneration,
        paneContentID == target.paneContentID, processGeneration == expectedProcess,
        launchIdentity == expectedIdentity
      else { throw SSHRemoteFilesError.staleContext }
      if acceptingFailure && snapshot.state == .degraded { return }
      guard snapshot.state == .ready else {
        throw afterRequest ? SSHRemoteFilesError.helperFailure : .unavailable
      }
      guard snapshot.sessionID == target.remoteCapabilitySessionID else { throw SSHRemoteFilesError.staleContext }
      if let capturedRoot {
        guard SSHRemoteFilesRequest.pathsEqual(capturedRoot, request.root) else { throw SSHRemoteFilesError.staleContext }
        return
      }
      guard SSHRemoteFilesContextValidation.accepts(
          target: target, root: request.root, processGeneration: processGeneration,
          launchIdentity: expectedIdentity, cwd: remoteCWDSnapshot,
          tools: remoteToolBridge?.snapshot)
      else { throw SSHRemoteFilesError.staleContext }
    }
    try validate(afterRequest: false)
    do {
      try Task.checkCancellation()
      let frame = try await filesystem.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID("files-\(UUID().uuidString)"),
        payload: JSONEncoder().encode(request), deadline: deadline)
      try validate(afterRequest: true)
      try Task.checkCancellation()
      return try SSHRemoteFilesResponse.decode(frame: frame, for: request)
    } catch {
      try validate(afterRequest: true, acceptingFailure: true)
      throw SSHRemoteFilesContextValidation.error(error)
    }
  }
}
