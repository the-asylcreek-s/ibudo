import Foundation

public enum FilePreviewFileMetadata: Sendable, Equatable {
  case missing(pathExtension: String?)
  case directory(pathExtension: String?)
  case unreadable(pathExtension: String?)
  case file(byteCount: Int, isReadable: Bool, pathExtension: String?)

  public var byteCount: Int? {
    switch self {
    case .file(let byteCount, _, _):
      byteCount
    case .missing, .directory, .unreadable:
      nil
    }
  }

  public var pathExtension: String? {
    switch self {
    case .missing(let pathExtension), .directory(let pathExtension), .unreadable(let pathExtension):
      pathExtension?.lowercased()
    case .file(_, _, let pathExtension):
      pathExtension?.lowercased()
    }
  }
}

public enum FilePreviewSniffSample: Sendable, Equatable {
  case empty
  case text(String, byteCount: Int? = nil)
  case bytes([UInt8])

  public var byteCount: Int {
    switch self {
    case .empty:
      0
    case .text(let text, let byteCount):
      byteCount ?? text.utf8.count
    case .bytes(let bytes):
      bytes.count
    }
  }

  public var bytes: [UInt8] {
    switch self {
    case .empty:
      []
    case .text(let text, _):
      Array(text.utf8)
    case .bytes(let bytes):
      bytes
    }
  }
}

public struct FilePreviewPolicy: Sendable, Equatable {
  public var readLimit: FilePreviewReadLimit

  public init(readLimit: FilePreviewReadLimit) {
    self.readLimit = readLimit
  }

  public func resolve(
    metadata: FilePreviewFileMetadata,
    sniff: FilePreviewSniffSample
  ) -> FilePreviewResolution {
    switch metadata {
    case .missing:
      return .missing
    case .directory:
      return .directory
    case .unreadable:
      return .unreadable
    case .file(let byteCount, let isReadable, let pathExtension):
      guard isReadable else {
        return .unreadable
      }

      guard byteCount <= readLimit.byteCount else {
        return .oversized(byteCount: byteCount, limit: readLimit.byteCount)
      }

      let normalizedExtension = pathExtension?.lowercased()

      if isImage(extension: normalizedExtension, bytes: sniff.bytes) {
        return .image(imageKind(extension: normalizedExtension, bytes: sniff.bytes))
      }

      if isQuickLookCandidate(extension: normalizedExtension, bytes: sniff.bytes) {
        return .quickLookCandidate
      }

      if isBinary(extension: normalizedExtension, bytes: sniff.bytes) {
        return .binary
      }

      if isText(extension: normalizedExtension, sniff: sniff) {
        if sniff.byteCount < byteCount {
          return .text(.truncated(availableBytes: sniff.byteCount, totalBytes: byteCount))
        }
        return .text(.complete)
      }

      return .unsupported
    }
  }

  private func isText(extension pathExtension: String?, sniff: FilePreviewSniffSample) -> Bool {
    switch sniff {
    case .text:
      return true
    case .empty, .bytes:
      guard let pathExtension else {
        return false
      }
      return Self.textExtensions.contains(pathExtension)
    }
  }

  private func isImage(extension pathExtension: String?, bytes: [UInt8]) -> Bool {
    guard let pathExtension else {
      return bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }
    return Self.imageExtensions.contains(pathExtension)
  }

  private func imageKind(extension pathExtension: String?, bytes: [UInt8]) -> FilePreviewImageKind {
    switch pathExtension {
    case "png":
      .png
    case "jpg", "jpeg":
      .jpeg
    case "gif":
      .gif
    case "heic", "heif":
      .heic
    case "tif", "tiff":
      .tiff
    case "bmp":
      .bmp
    default:
      bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? .png : .unknown
    }
  }

  private func isQuickLookCandidate(extension pathExtension: String?, bytes: [UInt8]) -> Bool {
    if bytes.starts(with: [0x25, 0x50, 0x44, 0x46]) {
      return true
    }

    guard let pathExtension else {
      return false
    }

    return Self.quickLookExtensions.contains(pathExtension)
  }

  private func isBinary(extension pathExtension: String?, bytes: [UInt8]) -> Bool {
    if let pathExtension, Self.binaryExtensions.contains(pathExtension) {
      return true
    }

    guard !bytes.isEmpty else {
      return false
    }

    return bytes.contains(0) || String(bytes: bytes, encoding: .utf8) == nil
  }

  private static let textExtensions: Set<String> = [
    "c", "cc", "cpp", "css", "csv", "h", "hpp", "html", "js", "json", "log", "markdown",
    "md", "py", "rb", "rs", "sh", "swift", "toml", "txt", "xml", "yaml", "yml",
  ]

  private static let imageExtensions: Set<String> = [
    "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "tiff",
  ]

  private static let quickLookExtensions: Set<String> = [
    "doc", "docx", "key", "m4v", "mkv", "mov", "mp4", "numbers", "pages", "pdf", "ppt", "pptx",
    "rtf", "xls", "xlsx",
  ]

  private static let binaryExtensions: Set<String> = [
    "bin", "dmg", "exe", "o", "so", "sqlite",
  ]
}
