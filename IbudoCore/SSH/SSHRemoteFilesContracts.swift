import Foundation

public enum SSHRemoteFilesLimits {
  public static let maximumPathBytes = 4_096
  public static let maximumReadBytes = 65_536
  public static let maximumEntries = 1_024
  public static let maximumPayloadBytes = 512 * 1_024
}

public enum SSHRemoteFilesMethod: String, Codable, Sendable, CaseIterable {
  case list = "fs.list"
  case stat = "fs.stat"
  case read = "fs.read"
}

public enum SSHRemoteFilesReadError: String, Error, Codable, Sendable, CaseIterable {
  case notFound = "not_found"
  case permissionDenied = "permission_denied"
  case notDirectory = "not_directory"
  case isDirectory = "is_directory"
  case tooLarge = "too_large"
  case invalidPath = "invalid_path"
  case unsupportedEncoding = "unsupported_encoding"
  case internalError = "internal_error"
}

public enum SSHRemoteFilesError: Error, Sendable, Equatable {
  case unavailable
  case staleContext
  case helperFailure
  case protocolFailure
  case deadline
  case cancelled
  case readFailure(SSHRemoteFilesReadError)
}

public struct SSHRemoteFilesRequest: Encodable, Sendable, Equatable {
  public let method: SSHRemoteFilesMethod
  public let root: String
  public let path: String
  public let offset: Int64?
  public let maxBytes: Int?

  enum CodingKeys: String, CodingKey {
    case method, root, path, offset
    case maxBytes = "max_bytes"
  }

  public init(
    method: SSHRemoteFilesMethod, root: String, path: String,
    offset: Int64? = nil, maxBytes: Int? = nil
  ) throws {
    guard Self.isValidPath(root), Self.isValidPath(path),
      root == "/" || Self.pathsEqual(path, root) || path.utf8.starts(with: (root + "/").utf8)
    else { throw SSHRemoteFilesError.readFailure(.invalidPath) }
    if method == .read {
      guard let offset, offset >= 0, let maxBytes,
        (1...SSHRemoteFilesLimits.maximumReadBytes).contains(maxBytes),
        offset <= Int64.max - Int64(maxBytes)
      else { throw SSHRemoteFilesError.readFailure(.invalidPath) }
    } else if offset != nil || maxBytes != nil {
      throw SSHRemoteFilesError.readFailure(.invalidPath)
    }
    self.method = method
    self.root = root
    self.path = path
    self.offset = offset
    self.maxBytes = maxBytes
  }

  public static func isValidPath(_ path: String) -> Bool {
    guard path.hasPrefix("/"), path.utf8.count <= SSHRemoteFilesLimits.maximumPathBytes,
      !path.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) })
    else { return false }
    if path == "/" { return true }
    return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  public static func pathsEqual(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
  }
}

public enum SSHRemoteFileKind: String, Codable, Sendable {
  case file, directory, symlink, other
}

public struct SSHRemoteFileMetadata: Codable, Sendable, Equatable {
  public let kind: SSHRemoteFileKind
  public let size: Int64

  public init(kind: SSHRemoteFileKind, size: Int64) {
    self.kind = kind
    self.size = size
  }
}

public struct SSHRemoteFileEntry: Codable, Sendable, Equatable {
  public let name: String
  public let kind: SSHRemoteFileKind
  public let size: Int64

  public init(name: String, kind: SSHRemoteFileKind, size: Int64) {
    self.name = name
    self.kind = kind
    self.size = size
  }
}

public struct SSHRemoteFileRead: Codable, Sendable, Equatable {
  public let kind: SSHRemoteFileKind
  public let size: Int64
  public let offset: Int64
  public let text: String?
  public let isBinary: Bool
  public let hasMore: Bool

  public init(
    kind: SSHRemoteFileKind, size: Int64, offset: Int64, text: String?,
    isBinary: Bool, hasMore: Bool
  ) {
    self.kind = kind
    self.size = size
    self.offset = offset
    self.text = text
    self.isBinary = isBinary
    self.hasMore = hasMore
  }
}

public enum SSHRemoteFilesResponse: Sendable, Equatable {
  case list([SSHRemoteFileEntry])
  case stat(SSHRemoteFileMetadata)
  case read(SSHRemoteFileRead)
}
