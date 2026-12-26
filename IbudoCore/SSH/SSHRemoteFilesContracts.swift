import Foundation

public enum SSHRemoteFilesLimits {
  public static let maximumPathBytes = 4_096
  public static let maximumReadBytes = 65_536
  public static let maximumEntries = 2_000
  public static let maximumPayloadBytes = 512 * 1_024
}

public enum SSHRemoteFilesMethod: String, Codable, Sendable, CaseIterable {
  case list = "fs.list"
  case stat = "fs.stat"
  case read = "fs.read"
  /// Follows every symlink of a path the user clicked or opened. Metadata only, and the path may
  /// lie outside `root`, which only names the session the request goes through.
  case resolve = "fs.resolve"
  case mkdir = "fs.mkdir"
}

public enum SSHRemoteFilesReadEncoding: String, Codable, Sendable {
  case base64
}

public enum SSHRemoteFilesReadError: String, Error, Codable, Sendable, CaseIterable {
  case notFound = "not_found"
  case permissionDenied = "permission_denied"
  case notDirectory = "not_directory"
  case isDirectory = "is_directory"
  case tooLarge = "too_large"
  /// A watch the helper refuses for the whole disk.
  case tooBroad = "too_broad"
  case invalidPath = "invalid_path"
  case unsupportedEncoding = "unsupported_encoding"
  case internalError = "internal_error"
  case fileChanged = "file_changed"
  case exists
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
  public let encoding: SSHRemoteFilesReadEncoding?
  public let expectedRevision: String?
  /// Asks a byte read for the owner-execute bit. Owners without `files.mkdir` reject the field, so
  /// it is set only to `true`.
  public let executable: Bool?

  enum CodingKeys: String, CodingKey {
    case method, root, path, offset, encoding, executable
    case expectedRevision = "expected_revision"
    case maxBytes = "max_bytes"
  }

  public init(
    method: SSHRemoteFilesMethod, root: String, path: String,
    offset: Int64? = nil, maxBytes: Int? = nil,
    encoding: SSHRemoteFilesReadEncoding? = nil, expectedRevision: String? = nil,
    executable: Bool? = nil
  ) throws {
    guard Self.isValidPath(root), Self.isValidPath(path),
      method == .resolve || root == "/" || Self.pathsEqual(path, root)
        || path.utf8.starts(with: (root + "/").utf8)
    else { throw SSHRemoteFilesError.readFailure(.invalidPath) }
    if method == .read {
      guard let offset, offset >= 0, let maxBytes,
        (1...SSHRemoteFilesLimits.maximumReadBytes).contains(maxBytes),
        offset <= Int64.max - Int64(maxBytes)
      else { throw SSHRemoteFilesError.readFailure(.invalidPath) }
      if let expectedRevision {
        guard encoding == .base64, Self.isValidRevision(expectedRevision) else {
          throw SSHRemoteFilesError.readFailure(.invalidPath)
        }
      }
      guard encoding != .base64 || offset == 0 || expectedRevision != nil else {
        throw SSHRemoteFilesError.readFailure(.invalidPath)
      }
    } else if offset != nil || maxBytes != nil || encoding != nil || expectedRevision != nil {
      throw SSHRemoteFilesError.readFailure(.invalidPath)
    }
    self.method = method
    self.root = root
    self.path = path
    self.offset = offset
    self.maxBytes = maxBytes
    self.encoding = encoding
    self.expectedRevision = expectedRevision
    self.executable = executable
  }

  public static func isValidRevision(_ revision: String) -> Bool {
    revision.utf8.count == 64 && revision.utf8.allSatisfy {
      (48...57).contains($0) || (97...102).contains($0)
    }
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
  /// Seconds since 1970. Absent from older helpers.
  public let modified: Double?

  public init(name: String, kind: SSHRemoteFileKind, size: Int64, modified: Double? = nil) {
    self.name = name
    self.kind = kind
    self.size = size
    self.modified = modified
  }
}

public struct SSHRemoteFileRead: Codable, Sendable, Equatable {
  public let kind: SSHRemoteFileKind
  public let size: Int64
  public let offset: Int64
  public let text: String?
  public let isBinary: Bool
  public let hasMore: Bool
  public let data: Data?
  public let revision: String?
  /// Only byte reads report it, so it is not a key of the decoded text reply.
  public private(set) var isExecutable = false

  private enum CodingKeys: String, CodingKey {
    case kind, size, offset, text, isBinary, hasMore, data, revision
  }

  public init(
    kind: SSHRemoteFileKind, size: Int64, offset: Int64, text: String?,
    isBinary: Bool, hasMore: Bool, data: Data? = nil, revision: String? = nil,
    isExecutable: Bool = false
  ) {
    self.kind = kind
    self.size = size
    self.offset = offset
    self.text = text
    self.isBinary = isBinary
    self.hasMore = hasMore
    self.data = data
    self.revision = revision
    self.isExecutable = isExecutable
  }
}

public enum SSHRemoteFilesResponse: Sendable, Equatable {
  /// `omitted` names entries whose path no request could carry, such as Finder's `Icon\r`.
  case list([SSHRemoteFileEntry], omitted: [String] = [])
  /// The folder holds more than `entries`; `total` counts the names the helper read.
  case truncatedList([SSHRemoteFileEntry], total: Int)
  case stat(SSHRemoteFileMetadata)
  case read(SSHRemoteFileRead)
  case resolve(path: String, kind: SSHRemoteFileKind)
}
