import AppKit
import Foundation
import IbudoCore

struct LocalFilePreviewLimits: Equatable, Sendable {
  var binarySniffByteLimit: Int
  var textReadByteLimit: Int
  var textLineLimit: Int
  var imageByteLimit: Int
  /// Bounds the copy a server preview makes for Quick Look.
  var quickLookByteLimit: Int

  init(
    binarySniffByteLimit: Int = 8 * 1_024,
    textReadByteLimit: Int = 2 * 1_024 * 1_024,
    textLineLimit: Int = 20_000,
    imageByteLimit: Int = 32 * 1_024 * 1_024,
    quickLookByteLimit: Int = 256 * 1_024 * 1_024
  ) {
    self.binarySniffByteLimit = max(1, binarySniffByteLimit)
    self.textReadByteLimit = max(1, textReadByteLimit)
    self.textLineLimit = max(1, textLineLimit)
    self.imageByteLimit = max(1, imageByteLimit)
    self.quickLookByteLimit = max(1, quickLookByteLimit)
  }
}

struct LocalFilePreviewTextContent: Equatable, Sendable {
  var text: String
  var totalByteCount: Int
  var loadedByteCount: Int
  var totalLineCount: Int
  var lines: [String]
  var isByteTruncated: Bool
  var isLineTruncated: Bool

  init(text: String, totalByteCount: Int) {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    self.text = text
    self.totalByteCount = totalByteCount
    self.loadedByteCount = text.utf8.count
    self.totalLineCount = lines.count
    self.lines = lines.map(String.init)
    self.isByteTruncated = text.utf8.count < totalByteCount
    self.isLineTruncated = false
  }

  init(text: String, totalByteCount: Int, loadedByteCount: Int, lineLimit: Int) {
    let allLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let limitedLines = Array(allLines.prefix(lineLimit))
    self.text = limitedLines.last.map { String(text[..<$0.endIndex]) } ?? ""
    self.totalByteCount = totalByteCount
    self.loadedByteCount = loadedByteCount
    self.totalLineCount = allLines.count
    self.lines = limitedLines.map(String.init)
    self.isByteTruncated = loadedByteCount < totalByteCount
    self.isLineTruncated = allLines.count > lineLimit || loadedByteCount < totalByteCount
  }
}

struct LocalFilePreviewImageContent: Equatable, @unchecked Sendable {
  var url: URL
  var kind: FilePreviewImageKind
  var image: NSImage?
  var pixelWidth: Int?
  var pixelHeight: Int?
  var resourceLease: FilePreviewResourceLease? = nil

  static func == (lhs: LocalFilePreviewImageContent, rhs: LocalFilePreviewImageContent) -> Bool {
    lhs.url == rhs.url
      && lhs.kind == rhs.kind
      && lhs.pixelWidth == rhs.pixelWidth
      && lhs.pixelHeight == rhs.pixelHeight
  }
}

struct LocalFilePreviewNativeDocument: Equatable, Sendable {
  var url: URL
  var resourceLease: FilePreviewResourceLease? = nil
}

struct LocalFilePreviewPathValidator: Sendable {
  func resolvedPathIsContained(_ location: LocalFileLocation) -> Bool {
    guard let rootPath = location.rootPath else {
      return true
    }

    let resolvedPath = URL(fileURLWithPath: location.path).resolvingSymlinksInPath()
      .standardizedFileURL.path
    let resolvedRoot = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL
      .path

    return resolvedRoot == "/" || resolvedPath == resolvedRoot
      || resolvedPath.hasPrefix(resolvedRoot + "/")
  }
}

enum LocalFilePreviewContent: Equatable, Sendable {
  case empty
  case text(LocalFilePreviewTextContent)
  case image(LocalFilePreviewImageContent)
  case nativeDocument(LocalFilePreviewNativeDocument)
}

struct FilePreviewRuntimeLoadRequest: Sendable {
  var requestID: String
  var identity: FilePreviewRequestIdentity
  /// Where a binary load stages its file, in request order. A model issues it from its own scratch so
  /// refreshes keep one URL.
  var scratchTicket: FilePreviewScratch.Ticket
  /// An image the previewed document links to. The view asks for it once, so it stays wanted while
  /// the pane shows that document, whichever load is current.
  var isLinkedImage = false

  init(
    requestID: String, identity: FilePreviewRequestIdentity,
    scratchTicket: FilePreviewScratch.Ticket = FilePreviewScratch().issueTicket()
  ) {
    self.requestID = requestID
    self.identity = identity
    self.scratchTicket = scratchTicket
  }
}

extension FilePreviewRuntimeLoadRequest: Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.requestID == rhs.requestID && lhs.identity == rhs.identity
  }
}

struct FilePreviewRuntimeLoadResult: Equatable, Sendable {
  var request: FilePreviewRuntimeLoadRequest
  var resolution: FilePreviewResolution
  var metadata: FilePreviewPersistedMetadata
  var content: LocalFilePreviewContent
  /// The file's whole-content identity; equal values mean the bytes did not change.
  var contentRevision: String?
  var interrupted = false
  /// The server did not answer, so the resolution says nothing about the file itself.
  var unanswered = false
}

/// The UTF-8 parsing the server and SSH previews share; the readers themselves live on the owner.
struct LocalFilePreviewService: Sendable {
  /// Decodes once; a capped read may end inside a multi-byte sequence, which is dropped.
  func validUTF8Text(from data: Data, wasCapped: Bool) -> (text: String, byteCount: Int)? {
    if let text = String(data: data, encoding: .utf8) {
      return (text, data.count)
    }
    guard wasCapped, let validByteCount = validUTF8ByteCountBeforeIncompleteSuffix(data),
      let text = String(data: data.prefix(validByteCount), encoding: .utf8)
    else {
      return nil
    }
    return (text, validByteCount)
  }

  func validUTF8Prefix(from data: Data, wasCapped: Bool) -> Data? {
    guard let decoded = validUTF8Text(from: data, wasCapped: wasCapped) else {
      return nil
    }
    return decoded.byteCount == data.count ? data : Data(data.prefix(decoded.byteCount))
  }

  private func validUTF8ByteCountBeforeIncompleteSuffix(_ data: Data) -> Int? {
    guard !data.isEmpty else {
      return nil
    }
    var leadIndex = data.count - 1
    while leadIndex >= 0, data[data.startIndex + leadIndex] & 0b1100_0000 == 0b1000_0000 {
      if leadIndex == 0 {
        return nil
      }
      leadIndex -= 1
    }

    let lead = data[data.startIndex + leadIndex]
    let expectedLength: Int
    switch lead {
    case 0b1100_0010...0b1101_1111:
      expectedLength = 2
    case 0b1110_0000...0b1110_1111:
      expectedLength = 3
    case 0b1111_0000...0b1111_0100:
      expectedLength = 4
    default:
      return nil
    }

    let actualLength = data.count - leadIndex
    guard actualLength < expectedLength else {
      return nil
    }
    return leadIndex
  }
}
