import Darwin
import Foundation
import IbudoCore

public struct SSHRemoteCopyFile: Sendable {
  public let path: String
  public let size: Int64
  public let revision: String
  public let isExecutable: Bool
  public let session: SSHCapturedUploadSession
  public var basename: String { (path as NSString).lastPathComponent }
}

public enum SSHFileCopySource: Sendable {
  case local(SSHLocalUploadFile)
  case remote(SSHRemoteCopyFile)

  public var basename: String {
    switch self {
    case .local(let file): file.basename
    case .remote(let file): file.basename
    }
  }
  public var size: Int64 {
    switch self {
    case .local(let file): file.size
    case .remote(let file): file.size
    }
  }
}

public enum SSHFileCopyDestination: Sendable {
  case local(SSHLocalCopyFolder)
  case remote(path: String, session: SSHCapturedUploadSession)
}

/// Readers retain metadata and request at most one bounded chunk at a time.
public struct SSHFileCopyReader: Sendable {
  public static let maximumChunkSize = 1 << 20
  public let basename: String
  public let size: Int64
  public let isExecutable: Bool
  let chunkSize: Int
  /// The most to copy at once, asked before each chunk because files copied together share a link.
  public var share: @MainActor @Sendable () -> Int = { Self.maximumChunkSize }
  public let validate: @Sendable () async throws -> Void
  public let readChunk: @Sendable (Int64, Int) async throws -> Data

  public init(
    basename: String, size: Int64, chunkSize: Int = 65_536, isExecutable: Bool = false,
    validate: @escaping @Sendable () async throws -> Void,
    readChunk: @escaping @Sendable (Int64, Int) async throws -> Data
  ) {
    self.basename = basename
    self.size = size
    self.isExecutable = isExecutable
    self.chunkSize = min(max(1, chunkSize), Self.maximumChunkSize)
    self.validate = validate
    self.readChunk = readChunk
  }

  public func read(offset: Int64, maxBytes: Int) async throws -> Data {
    guard offset >= 0, offset <= size, maxBytes > 0, maxBytes <= chunkSize
    else { throw SSHFileUploadError.protocolFailure }
    let count = min(maxBytes, Int(clamping: size - offset))
    let bytes = try await readChunk(offset, max(1, count))
    guard bytes.count == count else { throw SSHFileUploadError.sourceChanged }
    return bytes
  }

  static func remote(
    basename: String, size: Int64, isExecutable: Bool,
    read: @escaping @Sendable (Int64, Int) async throws -> SSHRemoteFileRead
  ) -> Self {
    Self(
      basename: basename, size: size, isExecutable: isExecutable,
      validate: {
        let probe = try await read(0, 1)
        guard probe.size == size else { throw SSHFileUploadError.sourceChanged }
      },
      readChunk: { offset, count in
        let chunk = try await read(offset, count)
        guard chunk.size == size, let bytes = chunk.data else {
          throw SSHFileUploadError.sourceChanged
        }
        return bytes
      })
  }

  public static func local(_ file: SSHLocalUploadFile) -> Self {
    Self(
      basename: file.basename, size: file.size, chunkSize: Self.maximumChunkSize,
      isExecutable: file.isExecutable,
      validate: { try file.validateIdentity() },
      readChunk: { offset, count in
        let descriptor = try file.openValidated()
        defer { close(descriptor) }
        var bytes = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
          let result = bytes.withUnsafeMutableBytes {
            pread(
              descriptor, $0.baseAddress!.advanced(by: received), count - received,
              offset + Int64(received))
          }
          if result < 0, errno == EINTR { continue }
          guard result > 0 else { throw SSHFileUploadError.sourceChanged }
          received += result
        }
        try file.validate(descriptor)
        return Data(bytes)
      })
  }
}

// Keep filesystem and transport details out of persisted copy errors.
extension SSHFileCopySource {
  static func normalizedError(_ error: Error) -> SSHFileUploadError {
    if let error = error as? SSHFileUploadError { return error }
    switch SSHRemoteFilesContextValidation.error(error) {
    case .cancelled: return .cancelled
    case .deadline: return .idleTimeout
    case .staleContext: return .staleSession
    case .unavailable, .helperFailure: return .helperUnavailable
    case .protocolFailure: return .protocolFailure
    case .readFailure(let failure):
      switch failure {
      case .fileChanged: return .sourceChanged
      case .isDirectory, .invalidPath: return .sourceNotRegular
      default: return .sourceUnavailable
      }
    }
  }
}
