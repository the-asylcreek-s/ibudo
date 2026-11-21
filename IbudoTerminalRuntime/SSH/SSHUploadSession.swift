import AppKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public enum SSHUploadHelperCommand: String, Sendable {
  case upload = "internal-upload"
  case home = "internal-upload-home"
}

public struct SSHUploadSessionOption: Sendable, Identifiable {
  public var id: PaneContentID { paneContentID }
  public let paneContentID: PaneContentID
  public let profileID: UUID
  public let label: String
  public let helperAvailable: Bool
}

public struct SSHCapturedUploadSession: Sendable {
  public let option: SSHUploadSessionOption
  public var approvalAddress: String {
    switch launchIdentity {
    case .profile(_, _, let snapshot):
      let uri = snapshot.address.hasPrefix("ssh://") ? URLComponents(string: snapshot.address) : nil
      let target = snapshot.address.split(separator: "@", maxSplits: 1)
      let user = uri?.user ?? (target.count == 2 ? String(target[0]) : snapshot.username)
      let port = uri?.port ?? snapshot.port.map(Int.init)
      var address = uri?.host ?? String(target.last ?? Substring(snapshot.address))
      if address.contains(":"), !address.hasPrefix("[") { address = "[\(address)]" }
      if let user { address = "\(user)@\(address)" }
      if let port { address += ":\(port)" }
      if user == nil || port == nil { address += " (SSH configuration supplies unset fields)" }
      return address
    }
  }
  let processGeneration: SSHProcessGeneration
  let launchIdentity: SSHPaneLaunchIdentity
  let connection: SSHOwnedConnection?
  var managedResource: ServerSSHConnectionResource? = nil
  let generation: SSHCapabilityConnectionGeneration
  let sessionID: String
}

extension TerminalRuntimeRegistry {
  public func uploadApprovalWindow(for pane: PaneContentID) -> NSWindow? {
    hostViews[pane]?.window
  }

  public func uploadSessionOptions() -> [SSHUploadSessionOption] {
    sshRemoteCWDBindings.compactMap { pane, binding in
      guard binding.managedResource != nil || binding.ownedConnection?.isClosed == false,
        entries[pane]?.state == .running,
        let process = sshProcessLifecycleStore.snapshot(for: pane),
        process.state == .running, process.generation == binding.processGeneration
      else { return nil }
      let profileID: UUID
      switch binding.launchIdentity {
      case .profile(let id, _, _): profileID = id
      }
      return SSHUploadSessionOption(
        paneContentID: pane, profileID: profileID,
        label: binding.launchIdentity.displayLabel,
        helperAvailable: sshRemoteCapabilitySnapshots[pane]?.state == .ready)
    }.sorted { $0.label < $1.label }
  }

  public func captureUploadSession(_ pane: PaneContentID) throws -> SSHCapturedUploadSession {
    guard let option = uploadSessionOptions().first(where: { $0.paneContentID == pane }),
      let binding = sshRemoteCWDBindings[pane]
    else { throw SSHFileUploadError.staleSession }
    guard option.helperAvailable, let generation = sshRemoteCapabilityGenerations[pane],
      !generation.isEnded,
      let sessionID = sshRemoteCapabilitySnapshots[pane]?.sessionID
    else { throw SSHFileUploadError.helperUnavailable }
    return SSHCapturedUploadSession(
      option: option, processGeneration: binding.processGeneration,
      launchIdentity: binding.launchIdentity, connection: binding.ownedConnection,
      managedResource: binding.managedResource, generation: generation,
      sessionID: sessionID)
  }

  public func validateUploadSession(_ session: SSHCapturedUploadSession) throws {
    guard !session.generation.isEnded,
      session.managedResource != nil || session.connection?.isClosed == false
    else {
      throw SSHFileUploadError.staleSession
    }
    let current: SSHCapturedUploadSession
    do {
      current = try captureUploadSession(session.option.paneContentID)
    } catch SSHFileUploadError.helperUnavailable {
      // An unavailable helper cannot validate a previously captured session.
      throw SSHFileUploadError.staleSession
    }
    guard current.connection === session.connection,
      current.managedResource == session.managedResource,
      current.processGeneration == session.processGeneration,
      current.launchIdentity == session.launchIdentity, current.generation == session.generation,
      current.sessionID == session.sessionID
    else { throw SSHFileUploadError.staleSession }
  }

  public func uploadRemoteHome(_ session: SSHCapturedUploadSession) async throws -> String {
    try validateUploadSession(session)
    if session.managedResource != nil {
      struct Home: Decodable { let home: String }
      let data = try await managedTransferRequest("ssh.upload.home", session: session)
      let home = try JSONDecoder().decode(Home.self, from: data).home
      guard SSHFileUploadTransfer.validDirectory(home) else {
        throw SSHFileUploadError.protocolFailure
      }
      try validateUploadSession(session)
      return home
    }
    let store = try uploadStore(session)
    let handle = try await store.startUploadCommand(.home, session: session)
    defer { handle.cancel() }
    let data = try await withTaskCancellationHandler {
      try await SSHFileUploadTransfer.readFrame(handle)
    } onCancel: {
      handle.cancel()
    }
    struct Home: Decodable { let home: String }
    guard let value = try? JSONDecoder().decode(Home.self, from: data),
      SSHFileUploadTransfer.validDirectory(value.home)
    else { throw SSHFileUploadError.protocolFailure }
    try validateUploadSession(session)
    return value.home
  }

  public func listUploadRemoteFolder(_ path: String, session: SSHCapturedUploadSession) async throws
    -> SSHRemoteFilesResponse
  {
    try validateUploadSession(session)
    let result: SSHRemoteFilesResponse
    if session.managedResource != nil {
      result = try await managedTransferFiles(
        SSHRemoteFilesRequest(method: .list, root: "/", path: path), session: session)
    } else {
      result = try await uploadStore(session).listUploadFolder(path, session: session)
    }
    try validateUploadSession(session)
    return result
  }

  public func uploadFile(
    _ file: SSHLocalUploadFile, destination: String, session: SSHCapturedUploadSession,
    operationID: UUID = UUID(),
    collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    try validateUploadSession(session)
    if session.managedResource != nil {
      return try await managedUpload(
        .local(file), destination: destination, session: session,
        collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
    }
    let handle = try await uploadStore(session).startUploadCommand(.upload, session: session)
    return try await SSHFileUploadTransfer.upload(
      file, destination: destination, operationID: operationID,
      collisionPolicy: collisionPolicy, handle: handle,
      validateSession: { [weak self] in
        guard let self else { throw SSHFileUploadError.staleSession }
        try await self.validateUploadSession(session)
      }, progress: progress, finalizing: finalizing)
  }

  func uploadStore(_ session: SSHCapturedUploadSession) throws -> SSHRemoteCapabilityStore {
    guard let runtime = sshRemoteCapabilityRuntime as? SSHRemoteCapabilityRuntimeCoordinator else {
      throw SSHFileUploadError.helperUnavailable
    }
    return try runtime.uploadStore(session)
  }
}

extension SSHRemoteCapabilityRuntimeCoordinator {
  func uploadStore(_ session: SSHCapturedUploadSession) throws -> SSHRemoteCapabilityStore {
    try lock.withLock {
      guard let entry = entries[session.option.paneContentID],
        entry.processGeneration == session.processGeneration,
        entry.generation == session.generation,
        entry.launchIdentity == session.launchIdentity
      else { throw SSHFileUploadError.staleSession }
      guard let store = entry.store else { throw SSHFileUploadError.helperUnavailable }
      return store
    }
  }
}

extension SSHRemoteCapabilityStore {
  func validateUpload(_ session: SSHCapturedUploadSession) throws {
    guard !generation.isEnded, generation == session.generation,
      paneContentID == session.option.paneContentID,
      processGeneration == session.processGeneration, launchIdentity == session.launchIdentity,
      snapshot.sessionID == session.sessionID
    else { throw SSHFileUploadError.staleSession }
    guard snapshot.state == .ready else { throw SSHFileUploadError.staleSession }
  }

  func startUploadCommand(_ command: SSHUploadHelperCommand, session: SSHCapturedUploadSession)
    async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    try validateUpload(session)
    try Task.checkCancellation()
    guard let uploadFactory else { throw SSHFileUploadError.helperUnavailable }
    let handle = try await uploadFactory(command)
    do {
      try validateUpload(session)
      try Task.checkCancellation()
      return handle
    } catch {
      handle.cancel()
      throw error
    }
  }

  func listUploadFolder(_ path: String, session: SSHCapturedUploadSession) async throws
    -> SSHRemoteFilesResponse
  {
    try validateUpload(session)
    guard SSHFileUploadTransfer.validDirectory(path) else {
      throw SSHFileUploadError.invalidDestination
    }
    let request = try SSHRemoteFilesRequest(method: .list, root: "/", path: path)
    let response = try await filesystem.request(
      channel: .filesystem,
      requestID: RemoteCapabilityRequestID("upload-list-\(UUID().uuidString)"),
      payload: JSONEncoder().encode(request), deadline: .seconds(30))
    try validateUpload(session)
    return try SSHRemoteFilesResponse.decode(frame: response, for: request)
  }
}
