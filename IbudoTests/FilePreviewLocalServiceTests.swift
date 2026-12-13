import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

final class FilePreviewLocalServiceTests: XCTestCase {
  private var temporaryDirectories: [URL] = []

  override func tearDownWithError() throws {
    for directory in temporaryDirectories {
      try? FileManager.default.removeItem(at: directory)
    }
    temporaryDirectories.removeAll()
  }

  func testLoadsTextWithByteAndLineCaps() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("large.txt")
    let content = (0..<25_000).map { _ in "x" }.joined(separator: "\n")
    try content.write(to: file, atomically: true, encoding: .utf8)
    let service = LocalFilePreviewService(
      limits: LocalFilePreviewLimits(textReadByteLimit: 128, textLineLimit: 20)
    )

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(
      result.resolution, .text(.truncated(availableBytes: 128, totalBytes: content.utf8.count)))
    guard case .text(let loaded) = result.content else {
      return XCTFail("Expected text content")
    }
    XCTAssertEqual(loaded.lines.count, 20)
    XCTAssertTrue(loaded.isByteTruncated)
    XCTAssertTrue(loaded.isLineTruncated)
    XCTAssertLessThan(loaded.totalLineCount, 25_000)
  }

  func testTextPreviewPreservesLogicalLinesAndOriginalLineEndings() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("line-endings.txt")
    for (content, expectedLines, expectedText) in [
      ("a\r\nb\r\nc\r\nd", ["a", "b", "c"], "a\r\nb\r\nc"),
      ("a\r\nb\rc\nd", ["a", "b", "c"], "a\r\nb\rc"),
      ("a\r\n\r\n", ["a", "", ""], "a\r\n\r\n"),
      ("", [""], ""),
    ] {
      try content.write(to: file, atomically: true, encoding: .utf8)
      let service = LocalFilePreviewService(limits: LocalFilePreviewLimits(textLineLimit: 3))

      let result = await service.load(try request(file: file.path, root: root.path))

      guard case .text(let loaded) = result.content else {
        return XCTFail("Expected text content for \(content.debugDescription)")
      }
      XCTAssertEqual(loaded.lines, expectedLines, content.debugDescription)
      XCTAssertEqual(loaded.text, expectedText, content.debugDescription)
      XCTAssertEqual(loaded.totalLineCount, content.hasSuffix("d") ? 4 : expectedLines.count)
      XCTAssertEqual(loaded.isLineTruncated, content.hasSuffix("d"))
    }
  }

  func testTextLineMetadataStaysBoundedToLoadedPrefix() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("huge-suffix.txt")
    let prefix = (0..<20).map { _ in "x" }.joined(separator: "\n")
    let suffix = (0..<10_000).map { _ in "y" }.joined(separator: "\n")
    let content = prefix + "\n" + suffix
    try content.write(to: file, atomically: true, encoding: .utf8)
    let service = LocalFilePreviewService(
      limits: LocalFilePreviewLimits(textReadByteLimit: prefix.utf8.count, textLineLimit: 100)
    )

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(
      result.resolution,
      .text(.truncated(availableBytes: prefix.utf8.count, totalBytes: content.utf8.count)))
    guard case .text(let loaded) = result.content else {
      return XCTFail("Expected text content")
    }
    XCTAssertEqual(loaded.loadedByteCount, prefix.utf8.count)
    XCTAssertEqual(loaded.totalLineCount, 20)
    XCTAssertEqual(loaded.lines.count, 20)
    XCTAssertTrue(loaded.isByteTruncated)
    XCTAssertTrue(loaded.isLineTruncated)
  }

  func testClassifiesBinaryFromEightKiBSniffWithoutTextRead() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("payload.dat")
    try Data([0x41, 0x00, 0x42]).write(to: file)
    let service = LocalFilePreviewService()

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(result.resolution, .binary)
    XCTAssertEqual(result.content, .empty)
  }

  func testTextCapSplitInsideMultiByteScalarStillLoadsTextPrefix() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("utf8.txt")
    let content = "aé\nb"
    try content.write(to: file, atomically: true, encoding: .utf8)
    let service = LocalFilePreviewService(
      limits: LocalFilePreviewLimits(
        binarySniffByteLimit: 2, textReadByteLimit: 2, textLineLimit: 20)
    )

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(
      result.resolution, .text(.truncated(availableBytes: 1, totalBytes: content.utf8.count)))
    guard case .text(let loaded) = result.content else {
      return XCTFail("Expected text content")
    }
    XCTAssertEqual(loaded.text, "a")
    XCTAssertEqual(loaded.loadedByteCount, 1)
    XCTAssertTrue(loaded.isByteTruncated)
  }

  func testHandsQuickLookCandidateOffByURLWithoutEagerContentRead() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("report.pdf")
    try Data([0x25, 0x50, 0x44, 0x46, 0x2D]).write(to: file)
    let service = LocalFilePreviewService()

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(result.resolution, .quickLookCandidate)
    XCTAssertEqual(result.content, .nativeDocument(LocalFilePreviewNativeDocument(url: file)))
  }

  func testRejectsResolvedPathOutsideRoot() async throws {
    let root = try temporaryDirectory()
    let outside = try temporaryDirectory().appendingPathComponent("outside.txt")
    try "secret".write(to: outside, atomically: true, encoding: .utf8)
    let link = root.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let service = LocalFilePreviewService()

    let result = await service.load(try request(file: link.path, root: root.path))

    XCTAssertEqual(result.resolution, .unreadable)
    XCTAssertEqual(result.metadata.detectedType, .unreadable)
    XCTAssertEqual(result.content, .empty)
  }

  @MainActor
  func testExternalActionsRejectResolvedPathOutsideRoot() throws {
    let root = try temporaryDirectory()
    let outside = try temporaryDirectory().appendingPathComponent("outside.txt")
    try "secret".write(to: outside, atomically: true, encoding: .utf8)
    let link = root.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let location = try LocalFileLocation(path: link.path, rootPath: root.path)
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .unreadable,
          metadata: FilePreviewPersistedMetadata(
            displayName: "link.txt", detectedType: .unreadable),
          content: .empty
        )
      },
      traceRecorder: nil
    )
    var revealed = false
    var opened = false
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      copyToPasteboard: { _ in true },
      revealInFinder: { _ in
        revealed = true
        return true
      },
      openExternally: { _ in
        opened = true
        return true
      }
    )

    let revealResult = actions.reveal(
      FilePreviewPaneActionTarget(actionID: "file.preview.reveal", paneID: "pane-1"))
    let openResult = actions.open(
      FilePreviewPaneActionTarget(actionID: "file.preview.open_external", paneID: "pane-1"))

    guard case .failed(let revealFailure) = revealResult else {
      return XCTFail("Expected reveal failure")
    }
    guard case .failed(let openFailure) = openResult else {
      return XCTFail("Expected open failure")
    }
    XCTAssertEqual(revealFailure.diagnostic.diagnosticCode, "file_preview_path_outside_root")
    XCTAssertEqual(openFailure.diagnostic.diagnosticCode, "file_preview_path_outside_root")
    XCTAssertFalse(revealed)
    XCTAssertFalse(opened)
  }

  func testReportsImageMetadataAndURLHandle() async throws {
    let root = try temporaryDirectory()
    let file = root.appendingPathComponent("pixel.png")
    try pngData().write(to: file)
    let service = LocalFilePreviewService()

    let result = await service.load(try request(file: file.path, root: root.path))

    XCTAssertEqual(result.resolution, .image(.png))
    guard case .image(let image) = result.content else {
      return XCTFail("Expected image content")
    }
    XCTAssertEqual(image.url, file)
    XCTAssertNotNil(image.image)
    XCTAssertEqual(image.pixelWidth, 1)
    XCTAssertEqual(image.pixelHeight, 1)
  }

  func testFileSizeConversionRejectsValuesOutsideIntRange() {
    XCTAssertEqual(
      LocalFilePreviewService.byteCount(fromFileSizeAttribute: NSNumber(value: 123)), 123)
    XCTAssertNil(LocalFilePreviewService.byteCount(fromFileSizeAttribute: NSNumber(value: -1)))
    XCTAssertNil(
      LocalFilePreviewService.byteCount(fromFileSizeAttribute: NSNumber(value: UInt64(Int.max) + 1))
    )
    XCTAssertNil(
      LocalFilePreviewService.byteCount(fromFileSizeAttribute: NSNumber(value: UInt64.max)))
  }

  @MainActor
  func testExternalActionsReturnExplicitFailures() throws {
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in nil },
      copyToPasteboard: { _ in true },
      revealInFinder: { _ in true },
      openExternally: { _ in true }
    )

    let result = actions.copyPath(
      FilePreviewPaneActionTarget(actionID: "file.preview.copy_path", paneID: "missing-pane"))

    guard case .failed(let failure) = result else {
      return XCTFail("Expected explicit failure")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "file_preview_model_missing")
  }

  private func request(file path: String, root: String? = nil) throws
    -> FilePreviewRuntimeLoadRequest
  {
    let location = try LocalFileLocation(path: path, rootPath: root)
    return FilePreviewRuntimeLoadRequest(
      requestID: "request-1",
      identity: FilePreviewRequestIdentity(
        workspaceID: "workspace-1",
        tabID: "tab-1",
        paneID: "pane-1",
        location: location,
        generation: .initial
      )
    )
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-file-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    temporaryDirectories.append(url)
    return url
  }

  private func pngData() -> Data {
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII="
    )!
  }
}

final class ServerFilePreviewServiceTests: XCTestCase {
  private struct Transport: ServerServiceTransport {
    let bytes: Data
    var statFails = false
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let payload = service["payload"] as! [String: Any]
      let value: [String: Any]
      switch service["method"] as! String {
      case "server.info":
        value = ["hostname": "host", "home": "/owner", "os": "darwin", "methods": []]
      case "files.stat":
        if statFails { throw ServerServiceError.disconnected }
        value = ["kind": "file", "size": bytes.count]
      case "files.read":
        let offset = payload["offset"] as! Int
        let count = min(payload["max_bytes"] as! Int, bytes.count - offset)
        value = [
          "kind": "file", "size": bytes.count, "offset": offset,
          "data": bytes.subdata(in: offset..<(offset + count)).base64EncodedString(),
          "revision": "revision", "hasMore": offset + count < bytes.count,
        ]
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": service["id"]!, "identity": ["serverID": "owner", "epoch": "epoch"],
          "revision": 0, "result": value,
        ],
      ])
    }
  }

  func testImageUsesLeasedServerBytesWithoutOpeningOriginalPath() async throws {
    let bytes = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII="
    )!
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client:
          ServerServiceClient(transport: Transport(bytes: bytes))))
    var result: FilePreviewRuntimeLoadResult? = await service.load(
      try request(path: "/server-only/preview.png"))
    let cacheURL: URL
    if case .image(let image) = result?.content {
      cacheURL = image.url
      XCTAssertNotEqual(image.url.path, "/server-only/preview.png")
      XCTAssertNotNil(image.resourceLease)
      XCTAssertEqual(try Data(contentsOf: image.url), bytes)
    } else {
      return XCTFail("Expected cached image")
    }
    result = nil
    XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
  }

  func testQuickLookDocumentDoesNotInheritImageByteLimit() async throws {
    var bytes = Data("%PDF-1.7\n".utf8)
    bytes.append(Data(repeating: 0, count: 32 * 1_024 * 1_024))
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client:
          ServerServiceClient(transport: Transport(bytes: bytes))))
    let result = await service.load(try request(path: "/server-only/large.pdf"))
    guard case .nativeDocument(let document) = result.content else {
      return XCTFail("Expected leased Quick Look document, got \(result.resolution)")
    }
    XCTAssertNotNil(document.resourceLease)
    let attributes = try FileManager.default.attributesOfItem(atPath: document.url.path)
    XCTAssertEqual((attributes[.size] as? NSNumber)?.intValue, bytes.count)
  }

  func testQuickLookDocumentOverItsOwnLimitIsNotCopied() async throws {
    let bytes = Data("%PDF-1.7\n".utf8) + Data(repeating: 0, count: 4_096)
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client:
          ServerServiceClient(transport: Transport(bytes: bytes))),
      limits: LocalFilePreviewLimits(quickLookByteLimit: 1_024))
    let result = await service.load(try request(path: "/server-only/large.pdf"))
    XCTAssertEqual(result.resolution, .oversized(byteCount: bytes.count, limit: 1_024))
  }

  private actor ReadRecorder {
    var sizes: [Int] = []
    func record(_ size: Int) { sizes.append(size) }
  }

  private struct RecordingTransport: ServerServiceTransport {
    let bytes: Data
    let largeChunks: Bool
    let recorder: ReadRecorder
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let payload = service["payload"] as! [String: Any]
      let value: [String: Any]
      switch service["method"] as! String {
      case "server.info":
        value = [
          "hostname": "host", "home": "/owner", "os": "darwin", "methods": [],
          "largeFileChunks": largeChunks,
        ]
      case "files.stat":
        value = ["kind": "file", "size": bytes.count]
      case "files.read":
        let offset = payload["offset"] as! Int
        let limit = payload["max_bytes"] as! Int
        await recorder.record(limit)
        let count = min(limit, bytes.count - offset)
        value = [
          "kind": "file", "size": bytes.count, "offset": offset,
          "data": bytes.subdata(in: offset..<(offset + count)).base64EncodedString(),
          "revision": "revision", "hasMore": offset + count < bytes.count,
        ]
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": service["id"]!, "identity": ["serverID": "owner", "epoch": "epoch"],
          "revision": 0, "result": value,
        ],
      ])
    }
  }

  private func readSizes(largeChunks: Bool, byteCount: Int) async throws -> [Int] {
    let recorder = ReadRecorder()
    var bytes = Data("%PDF-1.7\n".utf8)
    bytes.append(Data(repeating: 0, count: byteCount))
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client: ServerServiceClient(
          transport: RecordingTransport(bytes: bytes, largeChunks: largeChunks, recorder: recorder))))
    let result = await service.load(try request(path: "/server-only/doc.pdf"))
    guard case .nativeDocument = result.content else {
      XCTFail("Expected leased Quick Look document, got \(result.resolution)")
      return []
    }
    return await recorder.sizes
  }

  func testPreviewReadsInTheServersLargeChunksWhenItOffersThem() async throws {
    let sizes = try await readSizes(largeChunks: true, byteCount: 2_500_000)
    XCTAssertEqual(sizes, [1 << 20, 1 << 20, 1 << 20])
  }

  func testPreviewKeepsSixtyFourKilobyteChunksForAServerWithoutLargeChunks() async throws {
    let sizes = try await readSizes(largeChunks: false, byteCount: 150_000)
    XCTAssertEqual(sizes, [65_536, 65_536, 65_536])
  }

  func testServerTextRetainsByteAndLineTruncation() async throws {
    let bytes = Data(String(repeating: "line\n", count: 30_000).utf8)
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client:
          ServerServiceClient(transport: Transport(bytes: bytes))),
      limits: LocalFilePreviewLimits(textReadByteLimit: 70_000, textLineLimit: 20))
    let result = await service.load(try request(path: "/server-only/large.txt"))
    guard case .text(let content) = result.content else { return XCTFail("Expected text") }
    XCTAssertEqual(content.lines.count, 20)
    XCTAssertEqual(content.loadedByteCount, 70_000)
    XCTAssertTrue(content.isByteTruncated)
    XCTAssertTrue(content.isLineTruncated)
  }

  @MainActor
  func testRevealReloadsThePreviewWhenTheServerCannotReachTheFile() async throws {
    let location = try LocalFileLocation(path: "/server-only/gone.txt", rootPath: "/server-only")
    let reloaded = expectation(description: "preview reloaded")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace", tabID: "tab", paneID: "pane",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        reloaded.fulfill()
        return FilePreviewRuntimeLoadResult(
          request: request, resolution: .unreadable,
          metadata: FilePreviewPersistedMetadata(
            displayName: "gone.txt", detectedType: .unreadable),
          content: .empty)
      }, traceRecorder: nil)
    var revealed = false
    let actions = FilePreviewExternalActions(
      modelLookup: { _ in model },
      serverFiles: ServerFilesService(
        client: ServerServiceClient(transport: Transport(bytes: Data(), statFails: true))),
      revealInFinder: { _ in
        revealed = true
        return true
      })
    _ = actions.reveal(FilePreviewPaneActionTarget(actionID: "file.preview.reveal", paneID: "pane"))
    await fulfillment(of: [reloaded], timeout: 5)
    XCTAssertFalse(revealed)
  }

  private func request(path: String) throws -> FilePreviewRuntimeLoadRequest {
    FilePreviewRuntimeLoadRequest(
      requestID: "request",
      identity: FilePreviewRequestIdentity(
        workspaceID: "workspace", tabID: "tab", paneID: "pane",
        location: try LocalFileLocation(path: path, rootPath: "/server-only"), generation: .initial)
    )
  }
}
