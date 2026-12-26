import CryptoKit
import Foundation
import IbudoCore
import IbudoServices

/// A write stays on the captured installation and epoch, through cleanup and recovery.
public struct HostFileUpload: Sendable {
  public static let methods: Set<String> = [
    "files.upload.begin", "files.upload.append", "files.upload.commit",
    "files.upload.status", "files.upload.release",
  ]
  public static let hostMethods = methods.subtracting(["files.upload.begin"])
    .union(["files.upload.beginHost"])
  public static let pasteMethods = methods.union(["files.paste.begin", "files.paste.finish"])

  let client: ServerServiceClient
  let identity: ServerIdentity
  let terminalID: String?
  /// The server advertises `files.mkdir`.
  public let supportsFolders: Bool

  public init(
    client: ServerServiceClient, identity: ServerIdentity, terminalID: String,
    supportsFolders: Bool = false
  ) {
    self.client = client
    self.identity = identity
    self.terminalID = terminalID
    self.supportsFolders = supportsFolders
  }

  public init(
    client: ServerServiceClient, identity: ServerIdentity, advertisedMethods: some Sequence<String>
  ) throws {
    guard Self.hostMethods.isSubset(of: advertisedMethods) else {
      throw ServerServiceError.unsupported
    }
    self.client = client
    self.identity = identity
    terminalID = nil
    supportsFolders = advertisedMethods.contains("files.mkdir")
  }

  public struct Destination: Decodable, Sendable {
    public let home: String
    public let directory: String
    public let source: String
  }

  public struct DestinationIdentity: Codable, Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
  }

  public func destination() async throws -> Destination {
    guard let terminalID else { throw ServerServiceError.unsupported }
    let result: Destination = try await call("destination", TerminalID(terminalID: terminalID))
    guard Self.validPath(result.home),
      result.source == "unusable" ? result.directory.isEmpty :
        (result.source == "osc7" || result.source == "launch") && Self.validPath(result.directory)
    else { throw SSHFileUploadError.protocolFailure }
    return result
  }

  public func createFolder(_ path: String) async throws {
    guard supportsFolders else { throw SSHFileUploadError.destinationUnavailable }
    guard Self.validPath(path),
      SSHFileUploadTransfer.validBasename((path as NSString).lastPathComponent)
    else { throw SSHFileUploadError.invalidDestination }
    let folder: ServerFilesService.Metadata
    do {
      folder = try await client.execute(
        method: "files.mkdir", payload: Folder(path: path), identity: identity,
        returning: ServerFilesService.Metadata.self
      ).value
    } catch ServerServiceError.remote(let code, _) {
      throw SSHFileUploadError.folderCreation(code: code)
    } catch { throw Self.normalize(error) }
    guard folder.kind == "directory" else { throw SSHFileUploadError.protocolFailure }
  }

  public func upload(
    _ file: SSHLocalUploadFile, to directory: String, policy: SSHFileUploadCollisionPolicy,
    destinationIdentity: DestinationIdentity? = nil,
    onBegin: @escaping @MainActor @Sendable (DestinationIdentity) throws -> Void = { _ in },
    isCurrent: @escaping @MainActor @Sendable () -> Bool,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    try await upload(
      .local(file), to: directory, policy: policy,
      destinationIdentity: destinationIdentity, onBegin: onBegin,
      isCurrent: isCurrent, progress: progress, finalizing: finalizing)
  }

  public func upload(
    _ reader: SSHFileCopyReader, to directory: String, policy: SSHFileUploadCollisionPolicy,
    destinationIdentity: DestinationIdentity? = nil,
    onBegin: @MainActor @Sendable (DestinationIdentity) throws -> Void = { _ in },
    isCurrent: @MainActor @Sendable () -> Bool,
    progress: @Sendable (Int64) async -> Void = { _ in },
    finalizing: @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    try await upload(
      reader, directory: directory, policy: policy,
      destinationIdentity: destinationIdentity, onBegin: onBegin,
      isCurrent: isCurrent, progress: progress, finalizing: finalizing)
  }

  private func upload(
    _ reader: SSHFileCopyReader, directory: String, stageID: String? = nil,
    policy: SSHFileUploadCollisionPolicy,
    destinationIdentity: DestinationIdentity? = nil,
    onBegin: @MainActor @Sendable (DestinationIdentity) throws -> Void = { _ in },
    isCurrent: @MainActor @Sendable () -> Bool,
    progress: @Sendable (Int64) async -> Void,
    finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    guard Self.validPath(directory), SSHFileUploadTransfer.validBasename(reader.basename)
    else { throw SSHFileUploadError.invalidDestination }
    guard reader.size <= 1 << 30 else { throw SSHFileUploadError.remote("file_too_large") }
    try await requireCurrent(isCurrent)
    try await reader.validate()
    try await requireCurrent(isCurrent)
    let operation = terminalID == nil ? "beginHost" : "begin"
    let request = Begin(
      terminalID: terminalID, directory: stageID == nil ? directory : nil, stageID: stageID,
      destinationIdentity: destinationIdentity, name: reader.basename,
      size: reader.size, collision: policy,
      executable: supportsFolders && reader.isExecutable ? true : nil)
    let chunkSize = min(SSHFileCopyReader.maximumChunkSize, reader.chunkSize)
    do {
      // Retain the operation ID if cancellation arrives while begin is replying.
      let begin: Receipt = try await Task.detached { try await call(operation, request) }.value
      guard UUID(uuidString: begin.id) != nil else { throw SSHFileUploadError.protocolFailure }
      do {
        try check(begin, id: begin.id, size: reader.size, state: "staging", received: 0)
        if let identity = begin.destinationIdentity {
          try await onBegin(identity)
        } else if terminalID == nil {
          throw SSHFileUploadError.protocolFailure
        }
        var offset: Int64 = 0
        var digest = SHA256()
        while offset < reader.size {
          try await requireCurrent(isCurrent)
          let chunk = try await reader.read(offset: offset, maxBytes: chunkSize)
          try await requireCurrent(isCurrent)
          digest.update(data: chunk)
          try await append(
            Chunk(id: begin.id, offset: offset, data: chunk), size: reader.size,
            isCurrent: isCurrent)
          offset += Int64(chunk.count)
          await progress(offset)
        }
        await finalizing()
        try await reader.validate()
        try await requireCurrent(isCurrent)
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let reply = try await commit(Commit(id: begin.id, digest: hash), size: reader.size)
        let result = try result(reply, original: reader.basename, policy: policy)
        if stageID != nil,
          !result.path.utf8.elementsEqual((directory + "/" + result.basename).utf8)
        { throw SSHFileUploadError.protocolFailure }
        await release(begin.id)
        return result
      } catch {
        await release(begin.id)
        throw error
      }
    } catch {
      throw Self.normalize(error)
    }
  }

  /// Files copied at once share the link to another Mac, which can be slow.
  static let chunkTimeout: TimeInterval = 30

  private func append(
    _ chunk: Chunk, size: Int64, isCurrent: @MainActor @Sendable () -> Bool
  ) async throws {
    let end = chunk.offset + Int64(chunk.data.count)
    var reply: Receipt
    do {
      reply = try await call("append", chunk, timeout: Self.chunkTimeout)
    } catch {
      guard Self.mayHaveLostReply(error) else { throw error }
      try await requireCurrent(isCurrent)
      reply = try await call("status", ID(id: chunk.id))
      if reply.received == chunk.offset {
        try check(reply, id: chunk.id, size: size, state: "staging", received: chunk.offset)
        try await requireCurrent(isCurrent)
        reply = try await call("append", chunk, timeout: Self.chunkTimeout)
      }
    }
    try check(reply, id: chunk.id, size: size, state: "staging", received: end)
  }

  private func commit(_ request: Commit, size: Int64) async throws -> Receipt {
    let reply: Receipt
    do {
      reply = try await call("commit", request)
    } catch {
      guard Self.mayHaveLostReply(error) || Task.isCancelled ||
        (error as? ServerServiceError) == .staleIdentity
      else { throw error }
      do {
        reply = try await Task.detached {
          try await call("status", ID(id: request.id), returning: Receipt.self)
        }.value
      } catch { throw SSHFileUploadError.unconfirmed }
    }
    guard reply.id == request.id, reply.size == size, reply.received == size else {
      throw SSHFileUploadError.unconfirmed
    }
    if let code = reply.error { throw Self.remoteError(code) }
    return reply
  }

  private func result(
    _ reply: Receipt, original: String, policy: SSHFileUploadCollisionPolicy
  ) throws -> SSHFileUploadResult {
    guard let path = reply.path, Self.validPath(path) else {
      throw SSHFileUploadError.unconfirmed
    }
    let name = (path as NSString).lastPathComponent
    guard SSHFileUploadTransfer.validBasename(name),
      SSHFileUploadTransfer.validResultName(name, original: original, policy: policy)
    else { throw SSHFileUploadError.unconfirmed }
    let outcome: SSHFileUploadResult.Outcome
    switch reply.state {
    case "published": outcome = .uploaded
    case "skipped" where policy == .skip: outcome = .skipped
    default: throw SSHFileUploadError.unconfirmed
    }
    return .init(outcome: outcome, basename: name, path: path, bytes: reply.received)
  }

  private func requireCurrent(_ isCurrent: @MainActor @Sendable () -> Bool) async throws {
    try Task.checkCancellation()
    guard await isCurrent() else { throw SSHFileUploadError.staleSession }
  }

  private func check(_ reply: Receipt, id: String, size: Int64, state: String, received: Int64) throws {
    guard reply.id == id, reply.size == size, reply.state == state, reply.received == received else {
      throw SSHFileUploadError.protocolFailure
    }
  }

  private func release(_ id: String) async {
    _ = await Task.detached {
      try? await call("release", ID(id: id), returning: Receipt.self)
    }.value
  }

  private func call<Request: Encodable & Sendable, Result: Decodable & Sendable>(
    _ operation: String, _ payload: Request, timeout: TimeInterval = 5,
    returning: Result.Type = Result.self
  ) async throws -> Result {
    try await client.execute(
      method: "files.upload.\(operation)", payload: payload, identity: identity,
      timeout: timeout, returning: Result.self
    ).value
  }

  private static func validPath(_ path: String) -> Bool {
    path.hasPrefix("/") && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }

  private static func mayHaveLostReply(_ error: Error) -> Bool {
    switch error as? ServerServiceError {
    case .timeout, .disconnected, .transport, .invalidResponse, .requestMismatch: true
    default: error is DecodingError
    }
  }

  private static func normalize(_ error: Error) -> SSHFileUploadError {
    if let error = error as? SSHFileUploadError { return error }
    if error is CancellationError || Task.isCancelled { return .cancelled }
    switch error as? ServerServiceError {
    case .staleIdentity: return .staleSession
    case .remote(let code, _): return remoteError(code)
    case .timeout: return .idleTimeout
    default: return .destinationUnavailable
    }
  }

  private static func remoteError(_ code: String) -> SSHFileUploadError {
    switch code {
    case "terminal_unavailable": .staleSession
    case "invalid_destination", "destination_is_directory": .invalidDestination
    case "stale_destination": .staleDestination
    case "write_failed", "publish_failed": .writeFailed
    case "digest_mismatch": .checksumMismatch
    default: .remote(code)
    }
  }

  private struct TerminalID: Encodable, Sendable { let terminalID: String }
  private struct Begin: Encodable, Sendable {
    let terminalID: String?
    let directory: String?
    let stageID: String?
    let destinationIdentity: DestinationIdentity?
    let name: String
    let size: Int64
    let collision: SSHFileUploadCollisionPolicy
    let executable: Bool?
  }
  private struct Folder: Encodable, Sendable { let path: String }
  private struct ID: Encodable, Sendable { let id: String }
  private struct Chunk: Encodable, Sendable {
    let id: String
    let offset: Int64
    let data: Data
  }
  private struct Commit: Encodable, Sendable { let id, digest: String }
  private struct Receipt: Decodable, Sendable {
    let id, state: String
    let size, received: Int64
    let path, error: String?
    let destinationIdentity: DestinationIdentity?
  }
}

extension HostFileUpload {
  struct StagedPaste: Sendable {
    let id: String
    let paths: [String]
  }

  func stagePaste(
    _ readers: [SSHFileCopyReader], kind: String, isCurrent: @MainActor @Sendable () -> Bool,
    progress: @escaping @Sendable (_ sent: Int64, _ total: Int64) async -> Void = { _, _ in }
  ) async throws -> StagedPaste {
    guard let terminalID else { throw ServerServiceError.unsupported }
    try await requireCurrent(isCurrent)
    let request = PasteBegin(terminalID: terminalID, kind: kind, count: readers.count)
    let stage = try await Task.detached {
      try await pasteCall("begin", request)
    }.value
    guard UUID(uuidString: stage.id) != nil else { throw SSHFileUploadError.protocolFailure }
    do {
      guard stage.state == "staging", let directory = stage.directory, Self.validPath(directory),
        (directory as NSString).lastPathComponent == stage.id
      else { throw SSHFileUploadError.protocolFailure }
      var paths: [String] = []
      let total = readers.reduce(Int64(0)) { $0 + $1.size }
      var completed: Int64 = 0
      for reader in readers {
        let base = completed
        let uploaded = try await upload(
          reader, directory: directory, stageID: stage.id, policy: .keepBoth, isCurrent: isCurrent,
          progress: { await progress(base + $0, total) }, finalizing: {})
        paths.append(uploaded.path)
        completed += reader.size
      }
      try await requireCurrent(isCurrent)
      let sealed = try await pasteCall("finish", PasteFinish(id: stage.id, disposition: "keep"))
      guard sealed.id == stage.id, sealed.state == "sealed" else {
        throw SSHFileUploadError.protocolFailure
      }
      return StagedPaste(id: stage.id, paths: paths)
    } catch {
      let cleaned = await abortPaste(stage.id)
      if !cleaned { throw SSHFilePasteFailure(cause: error, cleanupFailed: true) }
      throw error
    }
  }

  func abortPaste(_ id: String) async -> Bool {
    await Task.detached {
      let reply = try? await pasteCall("finish", PasteFinish(id: id, disposition: "abort"))
      return reply?.id == id && reply?.state == "aborted"
    }.value
  }

  private func pasteCall<Request: Encodable & Sendable>(_ op: String, _ request: Request)
    async throws -> PasteReceipt
  {
    try await client.execute(
      method: "files.paste.\(op)", payload: request, identity: identity,
      returning: PasteReceipt.self
    ).value
  }

  private struct PasteBegin: Encodable, Sendable {
    let terminalID, kind: String
    let count: Int
  }
  private struct PasteFinish: Encodable, Sendable { let id, disposition: String }
  private struct PasteReceipt: Decodable, Sendable {
    let id, state: String
    let directory: String?
  }
}
