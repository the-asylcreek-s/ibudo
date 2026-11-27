import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func captureRemoteCopyFile(_ path: String, session: SSHCapturedUploadSession) async throws
    -> SSHRemoteCopyFile
  {
    do {
      try validateUploadSession(session)
      let read = try await readCopyFile(path, session: session, offset: 0, maxBytes: 1)
      try validateUploadSession(session)
      guard let revision = read.revision else { throw SSHFileUploadError.protocolFailure }
      return SSHRemoteCopyFile(path: path, size: read.size, revision: revision, session: session)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func copyFile(
    _ source: SSHFileCopySource, to destination: SSHFileCopyDestination,
    operationID: UUID = UUID(), collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    do {
      return try await performCopyFile(
        source, to: destination, operationID: operationID, collisionPolicy: collisionPolicy,
        progress: progress, finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  private func performCopyFile(
    _ source: SSHFileCopySource, to destination: SSHFileCopyDestination,
    operationID: UUID, collisionPolicy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    let reader = copyReader(source)
    switch destination {
    case .local(let folder):
      guard case .remote = source else { throw SSHFileUploadError.invalidDestination }
      return try await SSHFileDownloadTransfer.copy(
        reader, to: folder, collisionPolicy: collisionPolicy,
        progress: progress, finalizing: finalizing)
    case .remote(let path, let session):
      let validate: @Sendable () async throws -> Void = { [weak self] in
        guard let self else { throw SSHFileUploadError.staleSession }
        try await self.validateUploadSession(session)
        if case .remote(let file) = source {
          try await self.validateUploadSession(file.session)
        }
      }
      try await validate()
      if collisionPolicy == .replace, case .remote(let file) = source {
        try await refuseSameRemoteFile(file, destination: path, session: session)
      }
      let checkedReader = SSHFileCopyReader(
        basename: reader.basename, size: reader.size,
        validate: { [weak self] in
          try await reader.validate()
          if collisionPolicy == .replace, case .remote(let file) = source {
            guard let self else { throw SSHFileUploadError.staleSession }
            try await self.refuseSameRemoteFile(file, destination: path, session: session)
          }
        }, readChunk: reader.readChunk)
      if case .remote(let file) = source,
        let sourceOwner = file.session.managedResource?.owner,
        sourceOwner == session.managedResource?.owner
      {
        return try await managedCopy(
          file, destination: path, session: session,
          collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
      }
      return try await uploadCopyReader(
        checkedReader, to: path, session: session, operationID: operationID,
        collisionPolicy: collisionPolicy, validate: validate,
        progress: progress, finalizing: finalizing)
    }
  }

  public func uploadCopyReader(
    _ reader: SSHFileCopyReader, to folder: String, session: SSHCapturedUploadSession,
    operationID: UUID, collisionPolicy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    do {
      try validateUploadSession(session)
      return try await uploadCopyReader(
        reader, to: folder, session: session, operationID: operationID,
        collisionPolicy: collisionPolicy,
        validate: { [weak self] in
          guard let self else { throw SSHFileUploadError.staleSession }
          try await self.validateUploadSession(session)
        }, progress: progress, finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  private func uploadCopyReader(
    _ reader: SSHFileCopyReader, to folder: String, session: SSHCapturedUploadSession,
    operationID: UUID, collisionPolicy: SSHFileUploadCollisionPolicy,
    validate: @escaping @Sendable () async throws -> Void,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    if session.managedResource != nil {
      return try await managedUpload(
        reader, destination: folder, session: session,
        collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
    }
    let handle = try await uploadStore(session).startUploadCommand(.upload, session: session)
    return try await SSHFileUploadTransfer.upload(
      reader, destination: folder, operationID: operationID,
      collisionPolicy: collisionPolicy, handle: handle, validateSession: validate,
      progress: progress, finalizing: finalizing)
  }

  public func copyReader(_ source: SSHFileCopySource) -> SSHFileCopyReader {
    switch source {
    case .local(let file): return .local(file)
    case .remote(let file):
      return .remote(basename: file.basename, size: file.size) { [weak self] offset, count in
        guard let self else { throw SSHFileUploadError.staleSession }
        try await self.validateUploadSession(file.session)
        let read = try await self.readCopyFile(
          file.path, session: file.session, offset: offset, maxBytes: count,
          revision: file.revision)
        try await self.validateUploadSession(file.session)
        return read
      }
    }
  }

  func readCopyFile(
    _ path: String, session: SSHCapturedUploadSession,
    offset: Int64, maxBytes: Int, revision: String? = nil
  ) async throws -> SSHRemoteFileRead {
    if session.managedResource == nil {
      return try await uploadStore(session).readCopyFile(
        path, session: session,
        offset: offset, maxBytes: maxBytes, revision: revision)
    }
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/", path: path,
      offset: offset, maxBytes: maxBytes, encoding: .base64, expectedRevision: revision)
    do {
      guard case .read(let read) = try await managedTransferFiles(request, session: session) else {
        throw SSHFileUploadError.protocolFailure
      }
      return read
    } catch SSHRemoteFilesError.readFailure(.fileChanged) { throw SSHFileUploadError.sourceChanged }
  }

  private func managedCopy(
    _ file: SSHRemoteCopyFile, destination: String,
    session: SSHCapturedUploadSession, collisionPolicy: SSHFileUploadCollisionPolicy,
    progress: @Sendable (Int64) async -> Void, finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    guard let source = file.session.managedResource, let target = session.managedResource,
      source.owner == target.owner, let managedSSHTransferRequest
    else {
      throw SSHFileUploadError.staleSession
    }
    let transfer = try managedTransfer(session)
    let request = ServerSSHCopyRequest(
      source: ServerSSHTransferSession(resource: source, sessionID: file.session.sessionID),
      destination: ServerSSHTransferSession(resource: target, sessionID: session.sessionID),
      path: file.path, revision: file.revision, size: file.size, directory: destination,
      collisionPolicy: collisionPolicy)
    return try await transfer.copy(
      request, basename: file.basename,
      begin: { payload, beforeSubmit in
        try await managedSSHTransferRequest(
          target, session.sessionID, "ssh.copy.begin", payload, beforeSubmit)
      },
      validate: { [weak self] in
        guard let self else { throw SSHFileUploadError.staleSession }
        try await self.validateUploadSession(session)
        try await self.validateUploadSession(file.session)
      }, progress: progress, finalizing: finalizing)
  }

  private func refuseSameRemoteFile(
    _ source: SSHRemoteCopyFile, destination: String, session: SSHCapturedUploadSession
  ) async throws {
    guard source.session.refersToSameHost(as: session) else { return }
    let path = (destination == "/" ? "/" : destination + "/") + source.basename
    if source.session.managedResource?.owner == session.managedResource?.owner,
      SSHRemoteFilesRequest.pathsEqual(path, source.path)
    {
      throw SSHFileUploadError.sameFile
    }
    do {
      let target = try await readCopyFile(
        path, session: session, offset: 0, maxBytes: 1)
      if target.revision == source.revision { throw SSHFileUploadError.sameFile }
    } catch SSHRemoteFilesError.readFailure(let error)
      where error == .notFound || error == .isDirectory || error == .invalidPath
      || error == .permissionDenied
    {
      // Missing entries and non-regular collisions are handled atomically by the destination.
    }
  }
}

extension SSHCapturedUploadSession {
  func refersToSameHost(as other: Self) -> Bool {
    if let connection, connection === other.connection { return true }
    if let managedResource, managedResource == other.managedResource { return true }
    switch (launchIdentity, other.launchIdentity) {
    case (.profile(_, _, let lhs), .profile(_, _, let rhs)):
      return lhs.address.lowercased() == rhs.address.lowercased()
        && (lhs.port ?? 22) == (rhs.port ?? 22)
    }
  }
}

extension SSHRemoteCapabilityStore {
  func readCopyFile(
    _ path: String, session: SSHCapturedUploadSession, offset: Int64, maxBytes: Int,
    revision: String? = nil
  ) async throws -> SSHRemoteFileRead {
    try validateUpload(session)
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/", path: path, offset: offset, maxBytes: maxBytes,
      encoding: .base64, expectedRevision: revision)
    do {
      let response = try await filesystem.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID("copy-read-\(UUID().uuidString)"),
        payload: JSONEncoder().encode(request), deadline: .seconds(30))
      try validateUpload(session)
      guard case .read(let read) = try SSHRemoteFilesResponse.decode(frame: response, for: request)
      else {
        throw SSHFileUploadError.protocolFailure
      }
      return read
    } catch SSHRemoteFilesError.readFailure(.fileChanged) {
      throw SSHFileUploadError.sourceChanged
    }
  }
}
