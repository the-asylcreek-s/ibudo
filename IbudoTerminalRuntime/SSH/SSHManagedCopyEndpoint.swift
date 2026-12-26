import Foundation
import IbudoCore

/// A managed SSH connection and helper session captured independently of its terminal viewer.
public struct SSHManagedCopyEndpoint: Sendable {
  public let paneID: PaneContentID
  public let label: String
  public let resource: ServerSSHConnectionResource
  public let sessionID: String
  /// The owner advertises `files.mkdir`.
  public let supportsFolders: Bool
  public var owner: ServerIdentity { resource.owner }

  private let isCurrent: @MainActor @Sendable () -> Bool
  private let filesRequest: @Sendable (Data) async throws -> RemoteCapabilityFrame
  private let transferRequest: @Sendable (
    String, Data, (@Sendable () async throws -> Void)?
  ) async throws -> Data

  public init(
    paneID: PaneContentID, label: String, resource: ServerSSHConnectionResource, sessionID: String,
    supportsFolders: Bool = false,
    isCurrent: @escaping @MainActor @Sendable () -> Bool,
    filesRequest: @escaping @Sendable (Data) async throws -> RemoteCapabilityFrame,
    transferRequest: @escaping @Sendable (
      String, Data, (@Sendable () async throws -> Void)?
    ) async throws -> Data
  ) {
    self.paneID = paneID
    self.label = label
    self.resource = resource
    self.sessionID = sessionID
    self.supportsFolders = supportsFolders
    self.isCurrent = isCurrent
    self.filesRequest = filesRequest
    self.transferRequest = transferRequest
  }

  public func validate() async throws {
    guard await isCurrent() else { throw SSHFileUploadError.staleSession }
  }

  public func home() async throws -> String {
    struct Home: Decodable { let home: String }
    try await validate()
    let request = ServerSSHUploadRequest(resource: resource, sessionID: sessionID)
    let data = try await transferRequest("ssh.upload.home", JSONEncoder().encode(request), nil)
    try await validate()
    let home = try JSONDecoder().decode(Home.self, from: data).home
    guard SSHFileUploadTransfer.validDirectory(home) else {
      throw SSHFileUploadError.protocolFailure
    }
    return home
  }

  public func list(_ path: String) async throws -> SSHRemoteFilesResponse {
    try await files(SSHRemoteFilesRequest(method: .list, root: "/", path: path))
  }

  public func createFolder(_ path: String) async throws {
    guard supportsFolders else { throw SSHFileUploadError.destinationUnavailable }
    guard SSHFileUploadTransfer.validDirectory(path),
      SSHFileUploadTransfer.validBasename((path as NSString).lastPathComponent)
    else { throw SSHFileUploadError.invalidDestination }
    do {
      let request = try SSHRemoteFilesRequest(method: .mkdir, root: "/", path: path)
      guard case .stat(let folder) = try await files(request), folder.kind == .directory
      else { throw SSHFileUploadError.protocolFailure }
    } catch SSHRemoteFilesError.readFailure(let failure) {
      throw SSHFileUploadError.folderCreation(code: failure.rawValue)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func captureFile(path: String) async throws -> SSHFileCopyReader {
    try await captureCopyFile(path: path).reader
  }

  public func captureCopyFile(path: String) async throws -> SSHManagedCopyFile {
    do {
      let probe = try await read(path, offset: 0, count: 1, executable: supportsFolders)
      guard let revision = probe.revision else { throw SSHFileUploadError.protocolFailure }
      return SSHManagedCopyFile(
        endpoint: self, path: path, size: probe.size, revision: revision,
        isExecutable: probe.isExecutable)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func upload(
    _ reader: SSHFileCopyReader, to folder: String,
    policy: SSHFileUploadCollisionPolicy = .keepBoth, quiet: Bool = false,
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    do {
      return try await transfer.upload(
        reader, destination: folder, collisionPolicy: policy,
        executable: supportsFolders && reader.isExecutable, quiet: supportsFolders && quiet,
        validate: validate, progress: progress, finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func copy(
    _ file: SSHManagedCopyFile, to folder: String, policy: SSHFileUploadCollisionPolicy = .keepBoth,
    quiet: Bool = false,
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    do {
      try await validate()
      try await file.endpoint.validate()
      guard SSHFileUploadTransfer.validDirectory(folder) else {
        throw SSHFileUploadError.invalidDestination
      }
      if owner == file.endpoint.owner {
        let request = ServerSSHCopyRequest(
          source: ServerSSHTransferSession(
            resource: file.endpoint.resource, sessionID: file.endpoint.sessionID),
          destination: ServerSSHTransferSession(resource: resource, sessionID: sessionID),
          path: file.path, revision: file.revision, size: file.size, directory: folder,
          collisionPolicy: policy, quiet: supportsFolders && quiet)
        return try await transfer.copy(
          request, basename: file.basename,
          begin: { try await transferRequest("ssh.copy.begin", $0, $1) },
          validate: {
            try await file.endpoint.validate()
            try await validate()
          }, progress: progress, finalizing: finalizing)
      }
      let reader = file.reader
      let checked = SSHFileCopyReader(
        basename: reader.basename, size: reader.size, isExecutable: reader.isExecutable,
        validate: {
          try await reader.validate()
          if policy == .replace { try await refuseSameFile(file, in: folder) }
        }, readChunk: reader.readChunk)
      return try await upload(
        checked, to: folder, policy: policy, quiet: quiet, progress: progress,
        finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  private var transfer: SSHManagedTransfer {
    SSHManagedTransfer(
      request: { method, request, beforeSubmit in
        try await transferRequest(method, JSONEncoder().encode(request), beforeSubmit)
      },
      reference: ServerSSHUploadRequest(resource: resource, sessionID: sessionID))
  }

  private func files(_ request: SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse {
    try await validate()
    let frame = try await filesRequest(JSONEncoder().encode(request))
    try await validate()
    return try SSHRemoteFilesResponse.decode(frame: frame, for: request)
  }

  fileprivate func read(
    _ path: String, offset: Int64, count: Int, revision: String? = nil, executable: Bool = false
  ) async throws -> SSHRemoteFileRead {
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/", path: path, offset: offset, maxBytes: count,
      encoding: .base64, expectedRevision: revision, executable: executable ? true : nil)
    do {
      guard case .read(let read) = try await files(request) else {
        throw SSHFileUploadError.protocolFailure
      }
      return read
    } catch SSHRemoteFilesError.readFailure(.fileChanged) {
      throw SSHFileUploadError.sourceChanged
    }
  }

  private func refuseSameFile(_ file: SSHManagedCopyFile, in folder: String) async throws {
    let path = (folder == "/" ? "/" : folder + "/") + file.basename
    do {
      if try await read(path, offset: 0, count: 1).revision == file.revision {
        throw SSHFileUploadError.sameFile
      }
    } catch SSHRemoteFilesError.readFailure(let error)
      where error == .notFound || error == .isDirectory || error == .invalidPath
      || error == .permissionDenied
    {
      // The destination handles absent entries and non-regular collisions during publication.
    }
  }
}

/// Keeps the captured revision available for the owner's same-owner copy command.
public struct SSHManagedCopyFile: Sendable {
  fileprivate let endpoint: SSHManagedCopyEndpoint
  public let path: String
  public let size: Int64
  public let revision: String
  public let isExecutable: Bool
  public var basename: String { (path as NSString).lastPathComponent }
  public var reader: SSHFileCopyReader {
    .remote(basename: basename, size: size, isExecutable: isExecutable) { offset, count in
      do {
        return try await endpoint.read(path, offset: offset, count: count, revision: revision)
      } catch { throw SSHFileCopySource.normalizedError(error) }
    }
  }
}
