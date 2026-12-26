import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func captureRemoteCopyFile(_ path: String, session: SSHCapturedUploadSession) async throws
    -> SSHRemoteCopyFile
  {
    do {
      try validateUploadSession(session)
      let read = try await readCopyFile(
        path, session: session, offset: 0, maxBytes: 1, executable: managedSSHSupportsFolders())
      try validateUploadSession(session)
      guard let revision = read.revision else { throw SSHFileUploadError.protocolFailure }
      return SSHRemoteCopyFile(
        path: path, size: read.size, revision: revision, isExecutable: read.isExecutable,
        session: session)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func copyFile(
    _ source: SSHFileCopySource, to destination: SSHFileCopyDestination,
    collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    do {
      return try await performCopyFile(
        source, to: destination, collisionPolicy: collisionPolicy,
        progress: progress, finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  private func performCopyFile(
    _ source: SSHFileCopySource, to destination: SSHFileCopyDestination,
    collisionPolicy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    let reader = copyReader(source)
    switch destination {
    case .local(let folder):
      var original: SSHLocalUploadFile?
      if case .local(let file) = source {
        if collisionPolicy == .replace, file.isInside(folder) { throw SSHFileUploadError.sameFile }
        original = file
      }
      return try await SSHFileDownloadTransfer.copy(
        reader, to: folder, collisionPolicy: collisionPolicy, attributesOf: original,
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
        basename: reader.basename, size: reader.size, chunkSize: reader.chunkSize,
        isExecutable: reader.isExecutable,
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
      return try await managedUpload(
        checkedReader, destination: path, session: session,
        collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
    }
  }

  public func uploadCopyReader(
    _ reader: SSHFileCopyReader, to folder: String, session: SSHCapturedUploadSession,
    collisionPolicy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    do {
      try validateUploadSession(session)
      return try await managedUpload(
        reader, destination: folder, session: session,
        collisionPolicy: collisionPolicy, progress: progress, finalizing: finalizing)
    } catch { throw SSHFileCopySource.normalizedError(error) }
  }

  public func copyReader(_ source: SSHFileCopySource) -> SSHFileCopyReader {
    switch source {
    case .local(let file): return .local(file)
    case .remote(let file):
      return .remote(
        basename: file.basename, size: file.size, isExecutable: file.isExecutable
      ) { [weak self] offset, count in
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
    offset: Int64, maxBytes: Int, revision: String? = nil, executable: Bool = false
  ) async throws -> SSHRemoteFileRead {
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/", path: path,
      offset: offset, maxBytes: maxBytes, encoding: .base64, expectedRevision: revision,
      executable: executable ? true : nil)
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
    if let managedResource, managedResource == other.managedResource { return true }
    switch (launchIdentity, other.launchIdentity) {
    case (.profile(_, _, let lhs), .profile(_, _, let rhs)):
      return lhs.address.lowercased() == rhs.address.lowercased()
        && (lhs.port ?? 22) == (rhs.port ?? 22)
    }
  }
}
