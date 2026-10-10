import CryptoKit
import Darwin
import Foundation
import IbudoCore

public enum SSHFileUploadTransfer {
  public static let chunkSize = 65_536

  public static func upload(
    _ source: SSHLocalUploadFile, destination: String, operationID: UUID = UUID(),
    collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    handle: any SSHRemoteHelperStreamingHandle,
    idleTimeout: Duration = .seconds(30), finalizationTimeout: Duration = .seconds(30),
    validateSession: @escaping @Sendable () async throws -> Void = {},
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    try await upload(
      SSHFileCopyReader.local(source), destination: destination, operationID: operationID,
      collisionPolicy: collisionPolicy, handle: handle, idleTimeout: idleTimeout,
      finalizationTimeout: finalizationTimeout, validateSession: validateSession,
      progress: progress, finalizing: finalizing)
  }

  static func upload(
    _ source: SSHFileCopyReader, destination: String, operationID: UUID = UUID(),
    collisionPolicy: SSHFileUploadCollisionPolicy = .keepBoth,
    handle: any SSHRemoteHelperStreamingHandle,
    idleTimeout: Duration = .seconds(30), finalizationTimeout: Duration = .seconds(30),
    validateSession: @escaping @Sendable () async throws -> Void = {},
    progress: @escaping @Sendable (Int64) async -> Void = { _ in },
    finalizing: @escaping @Sendable () async -> Void = {}
  ) async throws -> SSHFileUploadResult {
    let state = UploadProgressClock()
    defer { handle.cancel() }
    return try await withTaskCancellationHandler {
      do {
        return try await withThrowingTaskGroup(of: SSHFileUploadResult.self) { group in
          group.addTask {
            try await perform(
              source, destination: destination, operationID: operationID.uuidString,
              collisionPolicy: collisionPolicy,
              handle: handle, state: state, validateSession: validateSession, progress: progress,
              finalizing: finalizing)
          }
          group.addTask {
            while true {
              try await Task.sleep(for: .milliseconds(25))
              try await validateSession()
              if state.expired(idle: idleTimeout, finalization: finalizationTimeout) {
                throw SSHFileUploadError.idleTimeout
              }
            }
          }
          defer {
            group.cancelAll()
            handle.cancel()
          }
          return try await group.next()!
        }
      } catch {
        if let remote = error as? SSHFileUploadError, case .remote = remote { throw remote }
        if state.committed { throw SSHFileUploadError.unconfirmed }
        if Task.isCancelled || error is CancellationError { throw SSHFileUploadError.cancelled }
        throw error
      }
    } onCancel: {
      handle.cancel()
    }
  }

  private static func perform(
    _ source: SSHFileCopyReader, destination: String, operationID: String,
    collisionPolicy: SSHFileUploadCollisionPolicy,
    handle: any SSHRemoteHelperStreamingHandle, state: UploadProgressClock,
    validateSession: @Sendable () async throws -> Void,
    progress: @Sendable (Int64) async -> Void, finalizing: @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    guard validDirectory(destination), validBasename(source.basename) else {
      throw SSHFileUploadError.invalidDestination
    }
    try await validateSession()
    try Task.checkCancellation()
    try await source.validate()
    let header = Header(
      operationID: operationID, destination: destination, basename: source.basename,
      expectedSize: source.size, collisionPolicy: collisionPolicy)
    try await handle.write(try frame(header))
    let ready = try await readReply(handle, operationID: operationID)
    guard ready.type == "ready", ready.bytes == 0, await handle.acceptHandshake() else {
      throw SSHFileUploadError.protocolFailure
    }
    state.touch()
    var digest = SHA256()
    var sent: Int64 = 0
    while sent < source.size {
      try Task.checkCancellation()
      try await validateSession()
      let chunk = try await source.read(offset: sent, maxBytes: chunkSize)
      state.touch()
      let count = chunk.count
      digest.update(data: chunk)
      try await handle.write(chunk, progress: { _ in state.touch() })
      sent += Int64(count)
      state.touch()
      await progress(sent)
    }
    try await source.validate()
    try await validateSession()
    try Task.checkCancellation()
    let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
    // Once commit writing starts, cancellation or a lost reply can no longer prove non-publication.
    await finalizing()
    try await source.validate()
    try await validateSession()
    try Task.checkCancellation()
    state.beginCommit()
    try await handle.write(
      try frame(Commit(type: "commit", operationID: operationID, sha256: hash)))
    let reply = try await readReply(handle, operationID: operationID)
    guard reply.type == "result", reply.bytes == source.size,
      let name = reply.basename, validBasename(name), let path = reply.path,
      path.utf8.elementsEqual(((destination == "/" ? "/" : destination + "/") + name).utf8),
      let rawOutcome = reply.outcome,
      let outcome = SSHFileUploadResult.Outcome(rawValue: rawOutcome),
      validResultName(name, original: source.basename, policy: collisionPolicy),
      outcome != .skipped || collisionPolicy == .skip
    else { throw SSHFileUploadError.protocolFailure }
    return .init(outcome: outcome, basename: name, path: path, bytes: source.size)
  }

  static func validDirectory(_ path: String) -> Bool {
    path == "/"
      || (SSHRemoteFilesRequest.isValidPath(path) && !path.hasSuffix("/")
        && !path.contains("//") && !path.split(separator: "/").contains("."))
  }

  static func validResultName(
    _ name: String, original: String, policy: SSHFileUploadCollisionPolicy
  ) -> Bool {
    if name.utf8.elementsEqual(original.utf8) { return true }
    guard policy == .keepBoth else { return false }
    var extensionPart =
      original.utf8.lastIndex(of: 46).map {
        String(decoding: original.utf8[$0...], as: UTF8.self)
      } ?? ""
    if extensionPart.utf8.count > 64 { extensionPart = "" }
    let originalStem = String(
      decoding: original.utf8.dropLast(extensionPart.utf8.count), as: UTF8.self)
    guard name.utf8.suffix(extensionPart.utf8.count).elementsEqual(extensionPart.utf8) else {
      return false
    }
    let withoutExtension = String(
      decoding: name.utf8.dropLast(extensionPart.utf8.count), as: UTF8.self)
    guard withoutExtension.hasSuffix(")"),
      let marker = withoutExtension.range(of: " (", options: .backwards),
      let number = Int(withoutExtension[marker.upperBound...].dropLast()),
      (1...9999).contains(number)
    else { return false }
    let suffix = " (\(number))"
    let limit = 255 - suffix.utf8.count - extensionPart.utf8.count
    var scalars = originalStem.unicodeScalars
    while String(scalars).utf8.count > limit { scalars.removeLast() }
    return name.utf8.elementsEqual((String(scalars) + suffix + extensionPart).utf8)
  }

  static func validBasename(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
      && !name.contains("/")
      && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }

  static func readFrame(_ handle: any SSHRemoteHelperStreamingHandle) async throws -> Data {
    var data = Data()
    while data.count < 8192 {
      guard let chunk = try await handle.read(maxBytes: 8192 - data.count), !chunk.isEmpty else {
        throw SSHFileUploadError.protocolFailure
      }
      data.append(chunk)
      guard data.count <= 8192 else { throw SSHFileUploadError.protocolFailure }
      if let newline = data.firstIndex(of: 10) {
        guard newline == data.index(before: data.endIndex) else {
          throw SSHFileUploadError.protocolFailure
        }
        return data
      }
    }
    throw SSHFileUploadError.protocolFailure
  }

  private static func readReply(_ handle: any SSHRemoteHelperStreamingHandle, operationID: String)
    async throws -> Reply
  {
    let reply: Reply
    let data: Data
    do {
      data = try await readFrame(handle)
      reply = try JSONDecoder().decode(Reply.self, from: data)
    } catch {
      throw SSHFileUploadError.protocolFailure
    }
    guard reply.operationID == operationID else { throw SSHFileUploadError.protocolFailure }
    if reply.type == "error" {
      guard reply.bytes == 0, let code = reply.code, knownErrors.contains(code),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        Set(object.keys) == ["type", "operationID", "bytes", "code"]
      else { throw SSHFileUploadError.protocolFailure }
      throw SSHFileUploadError.remote(code)
    }
    return reply
  }

  private static let knownErrors: Set<String> = [
    "invalid_header", "destination_unavailable", "create_failed",
    "cancelled", "transfer_failed", "invalid_commit", "checksum_mismatch", "write_failed",
    "destination_is_directory", "publish_failed", "collision_limit",
  ]

  private static func frame<T: Encodable>(_ value: T) throws -> Data {
    var bytes = try JSONEncoder().encode(value)
    bytes.append(10)
    guard bytes.count <= 8192 else { throw SSHFileUploadError.invalidDestination }
    return bytes
  }

  private struct Header: Encodable {
    let operationID: String
    let destination: String
    let basename: String
    let expectedSize: Int64
    let collisionPolicy: SSHFileUploadCollisionPolicy
  }
  private struct Commit: Encodable {
    let type: String
    let operationID: String
    let sha256: String
  }
  private struct Reply: Decodable {
    let type: String
    let operationID: String?
    let bytes: Int64?
    let code: String?
    let basename: String?
    let path: String?
    let outcome: String?
  }
}

final class UploadProgressClock: @unchecked Sendable {
  private let lock = NSLock()
  private var lastProgress = ContinuousClock.now
  private var commit = false
  var committed: Bool { lock.withLock { commit } }
  func touch() { lock.withLock { lastProgress = .now } }
  func beginCommit() {
    lock.withLock {
      commit = true
      lastProgress = .now
    }
  }
  func expired(idle: Duration, finalization: Duration) -> Bool {
    lock.withLock { lastProgress.duration(to: .now) >= (commit ? finalization : idle) }
  }
}

extension SSHRemoteHelperStreamingHandle {
  public func write(_ data: Data, progress: @escaping @Sendable (Int) -> Void) async throws {
    try await write(data)
    progress(data.count)
  }
}
