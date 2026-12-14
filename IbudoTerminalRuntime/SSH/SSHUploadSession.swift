import AppKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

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
      let user = snapshot.username ?? uri?.user ?? (target.count == 2 ? String(target[0]) : nil)
      let port = snapshot.port.map(Int.init) ?? uri?.port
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
      guard binding.managedResource != nil,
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
      launchIdentity: binding.launchIdentity,
      managedResource: binding.managedResource, generation: generation,
      sessionID: sessionID)
  }

  public func validateUploadSession(_ session: SSHCapturedUploadSession) throws {
    guard !session.generation.isEnded, session.managedResource != nil else {
      throw SSHFileUploadError.staleSession
    }
    let current = try captureUploadSession(session.option.paneContentID)
    guard current.managedResource == session.managedResource,
      current.processGeneration == session.processGeneration,
      current.launchIdentity == session.launchIdentity, current.generation == session.generation,
      current.sessionID == session.sessionID
    else { throw SSHFileUploadError.staleSession }
  }

  public func uploadRemoteHome(_ session: SSHCapturedUploadSession) async throws -> String {
    try validateUploadSession(session)
    struct Home: Decodable { let home: String }
    let data = try await managedTransferRequest("ssh.upload.home", session: session)
    let home = try JSONDecoder().decode(Home.self, from: data).home
    guard SSHFileUploadTransfer.validDirectory(home) else {
      throw SSHFileUploadError.protocolFailure
    }
    try validateUploadSession(session)
    return home
  }

  public func listUploadRemoteFolder(_ path: String, session: SSHCapturedUploadSession) async throws
    -> SSHRemoteFilesResponse
  {
    try validateUploadSession(session)
    let result = try await managedTransferFiles(
      SSHRemoteFilesRequest(method: .list, root: "/", path: path), session: session)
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
    return try await managedUpload(
      .local(file), destination: destination, session: session,
      collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
  }
}
