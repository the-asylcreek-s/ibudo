import AppKit
import Foundation
import IbudoCore
import UniformTypeIdentifiers

struct LocalFilePreviewLimits: Equatable, Sendable {
  var binarySniffByteLimit: Int
  var textReadByteLimit: Int
  var textLineLimit: Int
  var imageByteLimit: Int
  /// Bounds the copy a server preview makes for Quick Look. Local previews open the file in place.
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

struct FilePreviewRuntimeLoadRequest: Equatable, Sendable {
  var requestID: String
  var identity: FilePreviewRequestIdentity
}

struct FilePreviewRuntimeLoadResult: Equatable, Sendable {
  var request: FilePreviewRuntimeLoadRequest
  var resolution: FilePreviewResolution
  var metadata: FilePreviewPersistedMetadata
  var content: LocalFilePreviewContent
  var interrupted = false
}

struct LocalFilePreviewService: @unchecked Sendable {
  var limits: LocalFilePreviewLimits
  private let fileManager: FileManager
  private let pathValidator: LocalFilePreviewPathValidator

  init(
    limits: LocalFilePreviewLimits = LocalFilePreviewLimits(),
    fileManager: FileManager = .default,
    pathValidator: LocalFilePreviewPathValidator = LocalFilePreviewPathValidator()
  ) {
    self.limits = limits
    self.fileManager = fileManager
    self.pathValidator = pathValidator
  }

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    await Task.detached {
      loadSynchronously(request)
    }.value
  }

  private func loadSynchronously(_ request: FilePreviewRuntimeLoadRequest)
    -> FilePreviewRuntimeLoadResult
  {
    guard let location = request.identity.location.local else {
      return result(request, resolution: .unsupported, displayName: "Remote file", byteCount: nil)
    }
    let url = URL(fileURLWithPath: location.path)
    let displayName = url.lastPathComponent

    guard pathValidator.resolvedPathIsContained(location) else {
      return result(request, resolution: .unreadable, displayName: displayName, byteCount: nil)
    }

    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: location.path, isDirectory: &isDirectory) else {
      return result(request, resolution: .missing, displayName: displayName, byteCount: nil)
    }
    guard !isDirectory.boolValue else {
      return result(request, resolution: .directory, displayName: displayName, byteCount: nil)
    }
    guard fileManager.isReadableFile(atPath: location.path) else {
      return result(request, resolution: .unreadable, displayName: displayName, byteCount: nil)
    }

    guard let byteCount = fileSize(at: url) else {
      return result(request, resolution: .unreadable, displayName: displayName, byteCount: nil)
    }

    // One open and one read serve both the sniff and, for text, the preview body.
    let handle = try? FileHandle(forReadingFrom: url)
    defer { try? handle?.close() }
    let head = Self.read(from: handle, upToCount: limits.binarySniffByteLimit)
    let sniff = sniffSample(from: head, byteCount: byteCount)
    let policy = FilePreviewPolicy(readLimit: .bytes(Int.max))
    let resolution = policy.resolve(
      metadata: .file(
        byteCount: byteCount,
        isReadable: true,
        pathExtension: url.pathExtension.isEmpty ? nil : url.pathExtension
      ),
      sniff: sniff
    )

    switch resolution {
    case .text:
      return loadText(
        request, url: url, byteCount: byteCount, displayName: displayName, handle: handle,
        head: head)
    case .image(let kind):
      return loadImage(
        request, url: url, byteCount: byteCount, displayName: displayName, kind: kind)
    case .quickLookCandidate:
      return FilePreviewRuntimeLoadResult(
        request: request,
        resolution: .quickLookCandidate,
        metadata: metadata(
          displayName: displayName, resolution: .quickLookCandidate, byteCount: byteCount, url: url),
        content: .nativeDocument(LocalFilePreviewNativeDocument(url: url))
      )
    case .binary, .directory, .missing, .unreadable, .unsupported, .oversized, .remoteUnavailable,
      .remoteError:
      return result(
        request, resolution: resolution, displayName: displayName, byteCount: byteCount, url: url)
    }
  }

  private func loadText(
    _ request: FilePreviewRuntimeLoadRequest,
    url: URL,
    byteCount: Int,
    displayName: String,
    handle: FileHandle?,
    head: Data
  ) -> FilePreviewRuntimeLoadResult {
    var loadedData = head.prefix(limits.textReadByteLimit)
    if head.count < limits.textReadByteLimit, head.count == limits.binarySniffByteLimit {
      loadedData.append(
        Self.read(from: handle, upToCount: limits.textReadByteLimit - head.count))
    }
    guard let decoded = validUTF8Text(from: loadedData, wasCapped: byteCount > loadedData.count)
    else {
      return result(
        request, resolution: .binary, displayName: displayName, byteCount: byteCount, url: url)
    }

    let content = LocalFilePreviewTextContent(
      text: decoded.text,
      totalByteCount: byteCount,
      loadedByteCount: decoded.byteCount,
      lineLimit: limits.textLineLimit
    )
    let availability: FilePreviewTextAvailability =
      content.isByteTruncated || content.isLineTruncated
      ? .truncated(availableBytes: decoded.byteCount, totalBytes: byteCount)
      : .complete
    let resolution = FilePreviewResolution.text(availability)

    return FilePreviewRuntimeLoadResult(
      request: request,
      resolution: resolution,
      metadata: metadata(
        displayName: displayName, resolution: resolution, byteCount: byteCount, url: url),
      content: .text(content)
    )
  }

  private func loadImage(
    _ request: FilePreviewRuntimeLoadRequest,
    url: URL,
    byteCount: Int,
    displayName: String,
    kind: FilePreviewImageKind
  ) -> FilePreviewRuntimeLoadResult {
    guard byteCount <= limits.imageByteLimit else {
      return result(
        request,
        resolution: .oversized(byteCount: byteCount, limit: limits.imageByteLimit),
        displayName: displayName,
        byteCount: byteCount,
        url: url
      )
    }

    let image = NSImage(contentsOf: url)
    let content = LocalFilePreviewImageContent(
      url: url,
      kind: kind,
      image: image,
      pixelWidth: image.map { Int($0.size.width.rounded()) },
      pixelHeight: image.map { Int($0.size.height.rounded()) }
    )
    let resolution = FilePreviewResolution.image(kind)

    return FilePreviewRuntimeLoadResult(
      request: request,
      resolution: resolution,
      metadata: metadata(
        displayName: displayName, resolution: resolution, byteCount: byteCount, url: url),
      content: .image(content)
    )
  }

  private func result(
    _ request: FilePreviewRuntimeLoadRequest,
    resolution: FilePreviewResolution,
    displayName: String,
    byteCount: Int?,
    url: URL? = nil
  ) -> FilePreviewRuntimeLoadResult {
    FilePreviewRuntimeLoadResult(
      request: request,
      resolution: resolution,
      metadata: metadata(
        displayName: displayName, resolution: resolution, byteCount: byteCount, url: url),
      content: .empty
    )
  }

  private func metadata(
    displayName: String,
    resolution: FilePreviewResolution,
    byteCount: Int?,
    url: URL?
  ) -> FilePreviewPersistedMetadata {
    FilePreviewPersistedMetadata(
      displayName: displayName,
      detectedType: resolution.detectedType,
      byteCount: byteCount,
      contentTypeIdentifier: url.flatMap { UTType(filenameExtension: $0.pathExtension)?.identifier }
    )
  }

  private func fileSize(at url: URL) -> Int? {
    let attributes = try? fileManager.attributesOfItem(atPath: url.path)
    return Self.byteCount(fromFileSizeAttribute: attributes?[.size])
  }

  static func byteCount(fromFileSizeAttribute value: Any?) -> Int? {
    guard let number = value as? NSNumber else {
      return nil
    }
    let size = number.int64Value
    guard size >= 0, size <= Int64(Int.max) else {
      return nil
    }
    return Int(size)
  }

  private func sniffSample(from data: Data, byteCount: Int) -> FilePreviewSniffSample {
    if data.isEmpty {
      return .empty
    }
    if let decoded = validUTF8Text(from: data, wasCapped: byteCount > data.count) {
      return .text(decoded.text, byteCount: data.count)
    }
    return .bytes(Array(data))
  }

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

  private static func read(from handle: FileHandle?, upToCount byteLimit: Int) -> Data {
    (try? handle?.read(upToCount: byteLimit)) ?? Data()
  }
}
