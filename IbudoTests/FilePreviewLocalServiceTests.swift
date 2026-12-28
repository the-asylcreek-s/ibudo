import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import XCTest
import os

@testable import IbudoAppShell

final class FilePreviewLocalServiceTests: XCTestCase {
  private var temporaryDirectories: [URL] = []

  override func tearDownWithError() throws {
    for directory in temporaryDirectories {
      try? FileManager.default.removeItem(at: directory)
    }
    temporaryDirectories.removeAll()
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

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-file-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    temporaryDirectories.append(url)
    return url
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

  private func pdfBytes(count: Int, salt: UInt8) -> Data {
    var bytes = Data("%PDF-1.7\n".utf8)
    bytes.append(Data((0..<count).map { UInt8(($0 + Int(salt)) % 251) }))
    return bytes
  }

  func testReloadsThroughOneScratchKeepTheURLAndReplaceTheBytes() async throws {
    let scratch = FilePreviewScratch()
    var firstRequest = try request(path: "/server-only/doc.pdf")
    firstRequest.scratchTicket = scratch.issueTicket()
    var secondRequest = firstRequest
    secondRequest.requestID = "second"
    let first = pdfBytes(count: 1_000, salt: 1)
    let second = pdfBytes(count: 2_000, salt: 2)

    let firstResult = await ServerFilePreviewService(
      service: ServerFilesService(client: ServerServiceClient(transport: Transport(bytes: first)))
    ).load(firstRequest)
    secondRequest.scratchTicket = scratch.issueTicket()
    let secondResult = await ServerFilePreviewService(
      service: ServerFilesService(client: ServerServiceClient(transport: Transport(bytes: second)))
    ).load(secondRequest)

    guard case .nativeDocument(let one) = firstResult.content,
      case .nativeDocument(let two) = secondResult.content
    else { return XCTFail("Expected native documents") }
    XCTAssertEqual(one.url, two.url)
    XCTAssertTrue(one.resourceLease === two.resourceLease)
    XCTAssertEqual(try Data(contentsOf: two.url), second)
    let directory = two.url.deletingLastPathComponent()
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: directory.path), ["preview.pdf"])
    XCTAssertEqual(one.url.pathExtension, "pdf")
  }

  func testLoadWithoutModelScratchRemovesItsDirectoryWithTheResult() async throws {
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client: ServerServiceClient(transport: Transport(bytes: pdfBytes(count: 100, salt: 0)))))
    var result: FilePreviewRuntimeLoadResult? = await service.load(
      try request(path: "/server-only/doc.pdf"))
    let directory: URL
    if case .nativeDocument(let document)? = result?.content {
      directory = document.url.deletingLastPathComponent()
    } else {
      return XCTFail("Expected native document")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    result = nil
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  private actor OffsetLog {
    private(set) var offsets: [Int] = []
    func record(_ offset: Int) { offsets.append(offset) }
  }

  /// Holds the first pipelined read until later ones have started, so completions arrive out of order.
  private struct SlowFirstChunkTransport: ServerServiceTransport {
    let bytes: Data
    let log: OffsetLog
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let payload = service["payload"] as! [String: Any]
      let value: [String: Any]
      switch service["method"] as! String {
      case "server.info":
        value = ["hostname": "host", "home": "/owner", "os": "darwin", "methods": []]
      case "files.stat":
        value = ["kind": "file", "size": bytes.count]
      case "files.read":
        let offset = payload["offset"] as! Int
        await log.record(offset)
        if offset == 1 << 20 {
          for _ in 0..<2_000 where await log.offsets.count < 4 {
            try await Task.sleep(for: .milliseconds(2))
          }
        }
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

  func testSlowEarlyChunkStillLandsInOffsetOrder() async throws {
    let bytes = pdfBytes(count: 3_500_000, salt: 3)
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client: ServerServiceClient(
          transport: SlowFirstChunkTransport(bytes: bytes, log: OffsetLog()))))
    let result = await service.load(try request(path: "/server-only/doc.pdf"))
    guard case .nativeDocument(let document) = result.content else {
      return XCTFail("Expected native document, got \(result.resolution)")
    }
    XCTAssertEqual(try Data(contentsOf: document.url), bytes)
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
    let recorder: ReadRecorder
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let payload = service["payload"] as! [String: Any]
      let value: [String: Any]
      switch service["method"] as! String {
      case "server.info":
        value = ["hostname": "host", "home": "/owner", "os": "darwin", "methods": []]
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

  private func readSizes(byteCount: Int) async throws -> [Int] {
    let recorder = ReadRecorder()
    var bytes = Data("%PDF-1.7\n".utf8)
    bytes.append(Data(repeating: 0, count: byteCount))
    let service = ServerFilePreviewService(
      service: ServerFilesService(
        client: ServerServiceClient(
          transport: RecordingTransport(bytes: bytes, recorder: recorder))
      ))
    let result = await service.load(try request(path: "/server-only/doc.pdf"))
    guard case .nativeDocument = result.content else {
      XCTFail("Expected leased Quick Look document, got \(result.resolution)")
      return []
    }
    return await recorder.sizes
  }

  func testPreviewReadsInTheLargestChunksTheServerTakes() async throws {
    let sizes = try await readSizes(byteCount: 2_500_000)
    XCTAssertEqual(sizes, [1 << 20, 1 << 20, 1 << 20])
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
  func testAReadTheServerNeverAnswersKeepsTheFileOnScreenAndSaysSo() async throws {
    func service(answers: Bool) -> ServerFilePreviewService {
      ServerFilePreviewService(
        service: ServerFilesService(
          client: ServerServiceClient(
            transport: Transport(bytes: Data("text".utf8), statFails: !answers))))
    }
    let reads = [service(answers: true), service(answers: false), service(answers: true)]
    let next = OSAllocatedUnfairLock(initialState: 0)
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace", tabID: "tab", paneID: "pane",
      context: FilePreviewPaneContext(
        location: try LocalFileLocation(path: "/server-only/a.txt", rootPath: "/server-only")),
      loader: { request in
        let read = next.withLock { index in
          defer { index += 1 }
          return index
        }
        return await reads[read].load(request)
      }, traceRecorder: nil)
    await model.load()
    let content = model.content
    XCTAssertTrue(model.hasLoadedContent)
    XCTAssertFalse(model.refreshFailed)

    await model.load()
    XCTAssertTrue(model.hasLoadedContent)
    XCTAssertEqual(model.content, content)
    XCTAssertTrue(model.refreshFailed)

    await model.load()
    XCTAssertFalse(model.refreshFailed)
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
