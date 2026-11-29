import Foundation
import IbudoCore
import IbudoServices

/// Reads a file through the service client for the captured server installation and epoch.
public struct HostFileCopySource: Sendable {
  private let files: ServerFilesService
  private let identity: ServerIdentity
  private let root: String
  private let path: String
  private let isCurrent: @MainActor @Sendable () -> Bool

  public static func capture(
    client: ServerServiceClient, identity: ServerIdentity, path: String,
    isCurrent: @escaping @MainActor @Sendable () -> Bool
  ) async throws -> SSHFileCopyReader {
    let filePath = path as NSString
    let basename = filePath.lastPathComponent
    guard path.hasPrefix("/"), SSHFileUploadTransfer.validBasename(basename) else {
      throw SSHFileUploadError.sourceNotRegular
    }
    let source = Self(
      files: ServerFilesService(client: client), identity: identity,
      root: filePath.deletingLastPathComponent, path: path, isCurrent: isCurrent)
    let first = try await source.read(offset: 0, limit: 1)
    let revision = first.revision
    // The server rejects malformed revision tokens on subsequent reads.
    guard revision.utf8.count == 64,
      revision.utf8.allSatisfy({ byte in
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
      })
    else { throw SSHFileUploadError.protocolFailure }
    let size = first.size
    let chunkSize: Int
    do {
      chunkSize = try await source.files.transferChunkSize(identity: identity)
      try await source.requireCurrent()
    } catch {
      throw normalizedError(error, pinned: true)
    }
    return SSHFileCopyReader(
      basename: basename, size: Int64(size), chunkSize: chunkSize,
      validate: {
        _ = try await source.read(offset: 0, limit: 1, revision: revision, size: size)
      },
      readChunk: { offset, limit in
        try await source.read(offset: Int(offset), limit: limit, revision: revision, size: size)
          .data
      })
  }

  private func read(offset: Int, limit: Int, revision: String? = nil, size: Int? = nil)
    async throws -> ServerFilesService.Chunk
  {
    do {
      try await requireCurrent()
      let chunk = try await files.read(
        root: root, path: path, offset: offset, revision: revision, identity: identity, limit: limit
      )
      try await requireCurrent()
      guard size == nil || chunk.size == size, chunk.data.count == min(limit, chunk.size - offset)
      else { throw SSHFileUploadError.protocolFailure }
      return chunk
    } catch {
      throw Self.normalizedError(error, pinned: revision != nil)
    }
  }

  private func requireCurrent() async throws {
    try Task.checkCancellation()
    guard await isCurrent() else { throw SSHFileUploadError.staleSession }
  }

  private static func normalizedError(_ error: Error, pinned: Bool) -> SSHFileUploadError {
    if error is CancellationError || Task.isCancelled { return .cancelled }
    if let error = error as? SSHFileUploadError { return error }
    if error is DecodingError { return .protocolFailure }
    switch error as? ServerServiceError {
    case .staleIdentity: return .staleSession
    case .invalidResponse, .requestMismatch, .tooLarge: return .protocolFailure
    case .timeout: return .idleTimeout
    case .remote(let code, _), .remoteWithPhase(let code, _, _):
      switch code {
      case "stale_identity": return .staleSession
      case "file_changed": return .sourceChanged
      case "not_found", "not_directory": return pinned ? .sourceChanged : .sourceUnavailable
      case "is_directory", "invalid_path": return pinned ? .sourceChanged : .sourceNotRegular
      default: return .sourceUnavailable
      }
    default: return .sourceUnavailable
    }
  }
}
