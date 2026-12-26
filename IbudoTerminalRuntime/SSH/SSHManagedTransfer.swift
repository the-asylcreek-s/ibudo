import CryptoKit
import Foundation
import IbudoCore

/// Moves bounded bytes and observes owner receipts; publication stays in the owner.
struct SSHManagedTransfer: Sendable {
  let request: @Sendable (
    String, ServerSSHUploadRequest, (@Sendable () async throws -> Void)?
  ) async throws -> Data
  let reference: ServerSSHUploadRequest

  func status(
    _ method: String, _ request: ServerSSHUploadRequest,
    beforeSubmit: (@Sendable () async throws -> Void)? = nil
  ) async throws -> ServerSSHUploadStatus
  {
    let value = try JSONDecoder().decode(
      ServerSSHUploadStatus.self, from: await self.request(method, request, beforeSubmit))
    guard UUID(uuidString: value.id) != nil, value.expectedSize >= 0,
      value.received >= 0, value.received <= value.expectedSize,
      request.id == nil || value.id == request.id
    else { throw SSHFileUploadError.protocolFailure }
    return value
  }

  func validateAcceptance(_ value: ServerSSHUploadStatus, expectedSize: Int64) throws {
    guard UUID(uuidString: value.id) != nil, value.expectedSize == expectedSize,
      value.received >= 0, value.received <= expectedSize,
      ["starting", "receiving", "finalizing", "completed", "failed", "cancelled", "unconfirmed"]
        .contains(value.state)
    else { throw SSHFileUploadError.unconfirmed }
  }

  func upload(
    _ source: SSHFileCopyReader, destination: String, collisionPolicy: SSHFileUploadCollisionPolicy,
    executable: Bool = false, quiet: Bool = false,
    validate: @escaping @Sendable () async throws -> Void,
    progress: @Sendable (Int64) async -> Void, finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    guard SSHFileUploadTransfer.validDirectory(destination),
      SSHFileUploadTransfer.validBasename(source.basename), source.size >= 0
    else { throw SSHFileUploadError.invalidDestination }
    try await validate()
    try await source.validate()
    try await validate()
    try Task.checkCancellation()
    var begin = reference
    begin.destination = destination
    begin.basename = source.basename
    begin.expectedSize = source.size
    begin.collisionPolicy = collisionPolicy
    begin.executable = executable ? true : nil
    begin.quiet = quiet ? true : nil
    let accepted: ServerSSHUploadStatus
    do {
      accepted = try await status("ssh.upload.begin", begin, beforeSubmit: validate)
    } catch is CancellationError { throw SSHFileUploadError.cancelled }
    var command = try acceptedCommand(accepted, expectedSize: source.size)
    var committing = false
    let terminal: ServerSSHUploadStatus
    do {
      var current = accepted
      let deadline = ContinuousClock.now.advanced(by: .seconds(35))
      while current.state == "starting" {
        guard ContinuousClock.now < deadline else { throw SSHFileUploadError.idleTimeout }
        try await Task.sleep(for: .milliseconds(50))
        try await validate()
        current = try await status("ssh.upload.status", command)
      }
      try checkFailure(current)
      guard current.state == "receiving", current.received == 0,
        current.expectedSize == source.size
      else { throw SSHFileUploadError.protocolFailure }
      var hash = SHA256()
      var sent: Int64 = 0
      while sent < source.size {
        try Task.checkCancellation()
        try await validate()
        let bytes = try await source.read(
          offset: sent,
          maxBytes: min(
            ServerSSHUploadRequest.maximumChunkBytes, source.chunkSize, source.share()))
        try await validate()
        hash.update(data: bytes)
        var append = command
        append.offset = sent
        append.data = bytes
        let reply = try await status("ssh.upload.append", append)
        try checkFailure(reply)
        sent += Int64(bytes.count)
        guard reply.state == "receiving", reply.received == sent,
          reply.expectedSize == source.size
        else { throw SSHFileUploadError.protocolFailure }
        await progress(sent)
      }
      try await source.validate()
      try await validate()
      try Task.checkCancellation()
      await finalizing()
      try await source.validate()
      try await validate()
      try Task.checkCancellation()
      command.sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()
      // Even a lost commit reply can mean publication. Never start a replacement transfer.
      committing = true
      current = try await status("ssh.upload.commit", command)
      command.sha256 = nil
      terminal = try await wait(
        current, command: command, validate: validate, progress: progress, finalizing: {})
    } catch {
      if committing {
        if Task.isCancelled {
          // The owner may have finished before the cancel arrived, so ask it.
          command.sha256 = nil
          let query = command
          let receipt = await Task.detached { try? await status("ssh.upload.status", query) }.value
          if let receipt, ["completed", "failed", "cancelled"].contains(receipt.state) {
            return try await finish(
              receipt, command: query, basename: source.basename, size: source.size,
              destination: destination, policy: collisionPolicy, validate: validate)
          }
        }
        if case SSHFileUploadError.remote = error { throw error }
        if case SSHFileUploadError.cancelled = error { throw error }
        throw SSHFileUploadError.unconfirmed
      }
      await cancel(command)
      if Task.isCancelled { throw SSHFileUploadError.cancelled }
      throw error
    }
    return try await finish(
      terminal, command: command, basename: source.basename, size: source.size,
      destination: destination, policy: collisionPolicy, validate: validate)
  }

  func copy(
    _ copy: ServerSSHCopyRequest, basename: String,
    begin: @Sendable (Data, (@Sendable () async throws -> Void)?) async throws -> Data,
    validate: @escaping @Sendable () async throws -> Void,
    progress: @Sendable (Int64) async -> Void, finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    try await validate()
    try Task.checkCancellation()
    let payload = try JSONEncoder().encode(copy)
    let reply: Data
    do {
      reply = try await begin(payload, validate)
    } catch is CancellationError { throw SSHFileUploadError.cancelled }
    let accepted = try JSONDecoder().decode(ServerSSHUploadStatus.self, from: reply)
    let command = try acceptedCommand(accepted, expectedSize: copy.size)
    let terminal: ServerSSHUploadStatus
    do {
      terminal = try await wait(
        accepted, command: command, validate: validate, progress: progress, finalizing: finalizing)
    } catch {
      // Cancel the transfer while leaving the owner connection and helper session intact.
      let cancelled = await cancel(command)
      if Task.isCancelled, let cancelled, cancelled.state == "completed" {
        // Published before the cancel arrived. `cancel` has already released the receipt.
        do {
          let published = try result(
            cancelled, basename: basename, size: copy.size, destination: copy.directory,
            policy: copy.collisionPolicy)
          try await validate()
          return published
        } catch { throw SSHFileUploadError.unconfirmed }
      }
      if cancelled?.state == "completed" || cancelled?.state == "unconfirmed" || cancelled == nil {
        throw SSHFileUploadError.unconfirmed
      }
      if Task.isCancelled { throw SSHFileUploadError.cancelled }
      throw error
    }
    return try await finish(
      terminal, command: command, basename: basename, size: copy.size,
      destination: copy.directory, policy: copy.collisionPolicy, validate: validate)
  }

  private func finish(
    _ receipt: ServerSSHUploadStatus, command: ServerSSHUploadRequest,
    basename: String, size: Int64, destination: String, policy: SSHFileUploadCollisionPolicy,
    validate: @Sendable () async throws -> Void
  ) async throws -> SSHFileUploadResult {
    if receipt.state == "failed" || receipt.state == "cancelled" {
      await release(command)
      try checkFailure(receipt)
    }
    do {
      let result = try result(
        receipt, basename: basename, size: size, destination: destination, policy: policy)
      await release(command)
      try await validate()
      return result
    } catch { throw SSHFileUploadError.unconfirmed }
  }

  private func acceptedCommand(_ accepted: ServerSSHUploadStatus, expectedSize: Int64)
    throws -> ServerSSHUploadRequest
  {
    try validateAcceptance(accepted, expectedSize: expectedSize)
    var command = reference
    command.id = accepted.id
    return command
  }

  func wait(
    _ accepted: ServerSSHUploadStatus, command: ServerSSHUploadRequest,
    validate: @Sendable () async throws -> Void, progress: @Sendable (Int64) async -> Void,
    finalizing: @Sendable () async -> Void
  ) async throws -> ServerSSHUploadStatus {
    var value = accepted
    var wasFinalizing = false
    while ["starting", "receiving", "finalizing"].contains(value.state) {
      try Task.checkCancellation()
      try await validate()
      if value.state == "finalizing", !wasFinalizing {
        await finalizing()
        wasFinalizing = true
      }
      await progress(value.received)
      try await Task.sleep(for: .milliseconds(100))
      value = try await status("ssh.upload.status", command)
    }
    if value.state == "completed" {
      do {
        try await validate()
      } catch {
        // Publication may already have happened even when this viewer became stale.
        throw SSHFileUploadError.unconfirmed
      }
    }
    return value
  }

  private func result(
    _ status: ServerSSHUploadStatus, basename: String, size: Int64,
    destination: String, policy: SSHFileUploadCollisionPolicy
  ) throws -> SSHFileUploadResult {
    try checkFailure(status)
    guard status.state == "completed", status.expectedSize == size, status.received == size,
      let reply = status.result, reply.type == "result", reply.operationID == status.id,
      reply.bytes == size, let name = reply.basename, SSHFileUploadTransfer.validBasename(name),
      SSHFileUploadTransfer.validResultName(name, original: basename, policy: policy),
      let outcome = reply.outcome, outcome != .skipped || policy == .skip,
      let path = reply.path,
      path.utf8.elementsEqual(((destination == "/" ? "/" : destination + "/") + name).utf8)
    else { throw SSHFileUploadError.protocolFailure }
    return SSHFileUploadResult(outcome: outcome, basename: name, path: path, bytes: size)
  }

  func checkFailure(_ status: ServerSSHUploadStatus) throws {
    switch status.state {
    case "unconfirmed": throw SSHFileUploadError.unconfirmed
    case "cancelled": throw SSHFileUploadError.cancelled
    case "failed":
      if status.error == "source_changed" { throw SSHFileUploadError.sourceChanged }
      if status.error == "same_file" { throw SSHFileUploadError.sameFile }
      // The owner marks the codes it got from the helper, such as `remote:create_failed`.
      let code = status.error ?? "transfer_failed"
      throw SSHFileUploadError.remote(code.hasPrefix("remote:") ? String(code.dropFirst(7)) : code)
    case "starting", "receiving", "finalizing", "completed": break
    default: throw SSHFileUploadError.protocolFailure
    }
  }

  @discardableResult
  func cancel(_ command: ServerSSHUploadRequest) async -> ServerSSHUploadStatus? {
    await Task.detached {
      let status = try? await self.status("ssh.upload.cancel", command)
      if let status, ["completed", "failed", "cancelled"].contains(status.state) {
        await release(command)
      }
      return status
    }.value
  }

  func release(_ command: ServerSSHUploadRequest) async {
    await Task.detached { _ = try? await self.request("ssh.upload.release", command, nil) }.value
  }
}

extension TerminalRuntimeRegistry {
  func managedTransferRequest(
    _ method: String, session: SSHCapturedUploadSession,
    update: (inout ServerSSHUploadRequest) -> Void = { _ in }
  ) async throws -> Data {
    try validateUploadSession(session)
    guard let resource = session.managedResource, let managedSSHTransferRequest else {
      throw SSHFileUploadError.helperUnavailable
    }
    var request = ServerSSHUploadRequest(resource: resource, sessionID: session.sessionID)
    update(&request)
    let result = try await managedSSHTransferRequest(
      resource, session.sessionID, method, JSONEncoder().encode(request), nil)
    try validateUploadSession(session)
    return result
  }

  func managedTransfer(_ session: SSHCapturedUploadSession) throws -> SSHManagedTransfer {
    guard let resource = session.managedResource, let managedSSHTransferRequest else {
      throw SSHFileUploadError.helperUnavailable
    }
    return SSHManagedTransfer(
      request: { method, request, beforeSubmit in
        try await managedSSHTransferRequest(
          resource, session.sessionID, method, JSONEncoder().encode(request), beforeSubmit)
      }, reference: ServerSSHUploadRequest(resource: resource, sessionID: session.sessionID))
  }

  func managedUpload(
    _ reader: SSHFileCopyReader, destination: String, session: SSHCapturedUploadSession,
    collisionPolicy: SSHFileUploadCollisionPolicy, progress: @Sendable (Int64) async -> Void,
    finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    let transfer = try managedTransfer(session)
    let supportsFolders = await managedSSHSupportsFolders()
    return try await transfer.upload(
      reader, destination: destination, collisionPolicy: collisionPolicy,
      executable: supportsFolders && reader.isExecutable,
      validate: { [weak self] in
        guard let self else { throw SSHFileUploadError.staleSession }
        try await self.validateUploadSession(session)
      }, progress: progress, finalizing: finalizing)
  }

  func managedTransferFiles(_ request: SSHRemoteFilesRequest, session: SSHCapturedUploadSession)
    async throws -> SSHRemoteFilesResponse
  {
    try validateUploadSession(session)
    guard let resource = session.managedResource, let managedSSHFilesRequest else {
      throw SSHFileUploadError.helperUnavailable
    }
    let frame = try await managedSSHFilesRequest(
      resource, session.sessionID, JSONEncoder().encode(request))
    try validateUploadSession(session)
    return try SSHRemoteFilesResponse.decode(frame: frame, for: request)
  }
}
