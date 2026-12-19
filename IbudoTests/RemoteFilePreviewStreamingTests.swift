import AppKit
import Darwin
import Foundation
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

@MainActor
final class RemoteFilePreviewStreamingTests: XCTestCase {
  func testQuickLookEnforcesByteLimitAndLeavesNoOversizedCache() async throws {
    let bytes = Data(("%PDF-1.7\n" + String(repeating: "x", count: 140_000)).utf8)
    for limit in [8, 65_536, bytes.count - 1, bytes.count] {
      let fixture = try Fixture(
        bytes: bytes, name: "report.pdf", limits: .init(quickLookByteLimit: limit))
      defer { fixture.cleanup() }
      let result = await fixture.runtime.load(fixture.request)
      if limit < bytes.count {
        XCTAssertEqual(result.resolution, .oversized(byteCount: bytes.count, limit: limit))
        XCTAssertEqual(result.content, .empty)
        XCTAssertEqual(fixture.reads.count, 1)
        XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
      } else {
        XCTAssertEqual(result.resolution, .quickLookCandidate)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(nativeURL(result))), bytes)
      }
    }
  }

  func testTextBeyondOneChunkUsesLocalByteLimitAndUTF8Prefix() async throws {
    let limit = LocalFilePreviewLimits().textReadByteLimit
    let bytes = Data((String(repeating: "x", count: limit - 1) + "€tail").utf8)
    let fixture = try Fixture(bytes: bytes, name: "file.txt")
    defer { fixture.cleanup() }
    let result = await fixture.runtime.load(fixture.request)
    guard case .text(let text) = result.content else { return XCTFail("Expected text") }
    XCTAssertEqual(text.loadedByteCount, limit - 1)
    XCTAssertEqual(text.text.utf8.count, limit - 1)
    XCTAssertEqual(
      result.resolution, .text(.truncated(availableBytes: limit - 1, totalBytes: bytes.count)))
    XCTAssertGreaterThan(fixture.reads.count, 1)
    XCTAssertNil(fixture.reads.first?.expectedRevision)
    XCTAssertTrue(fixture.reads.dropFirst().allSatisfy { $0.expectedRevision == Fixture.revision })
    XCTAssertTrue(fixture.reads.allSatisfy { $0.encoding == .base64 && $0.maxBytes! <= 65_536 })
    XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
  }

  func testImageDecodesFromLeasedCacheAndPreservesRemoteIdentity() async throws {
    let image = NSImage(size: NSSize(width: 2, height: 3))
    image.lockFocus()
    NSColor.red.setFill()
    NSRect(x: 0, y: 0, width: 2, height: 3).fill()
    image.unlockFocus()
    let fixture = try Fixture(bytes: XCTUnwrap(image.tiffRepresentation), name: "photo.tiff")
    defer { fixture.cleanup() }
    let result = await fixture.runtime.load(fixture.request)
    guard case .image(let content) = result.content else { return XCTFail("Expected image") }
    XCTAssertNotNil(content.image)
    XCTAssertNotNil(content.resourceLease)
    XCTAssertEqual(content.url.pathExtension, "tiff")
    XCTAssertNotEqual(content.url.path, fixture.request.identity.location.path)
    XCTAssertEqual(result.request.identity, fixture.request.identity)
    XCTAssertEqual(result.metadata.displayName, "photo.tiff")
  }

  func testNativeDocumentStreamsPastImageLimitAndCacheLivesWithNativeHost() async throws {
    let fixture = try Fixture(
      bytes: Data(("%PDF-1.7\n" + String(repeating: "x", count: 140_000)).utf8), name: "report.pdf",
      limits: .init(imageByteLimit: 8))
    defer { fixture.cleanup() }
    // A load request's scratch holds its lease; a fresh one lets the host be the last holder.
    var result: FilePreviewRuntimeLoadResult? = await fixture.runtime.load(
      FilePreviewRuntimeLoadRequest(
        requestID: fixture.request.requestID, identity: fixture.request.identity))
    XCTAssertEqual(result?.resolution, .quickLookCandidate)
    let url = try XCTUnwrap(nativeURL(result))
    let container = FilePreviewNativeHostContainer()
    let session = FilePreviewNativeSession(accepts: { _ in true }, hostProvider: { _ in NSView() })
    let model = FilePreviewRuntimeModel(
      workspaceID: "w", tabID: "t", paneID: "p",
      context: .init(location: fixture.request.identity.location),
      loader: { await fixture.runtime.load($0) }, traceRecorder: nil)
    _ = model.beginLoad(requestID: fixture.request.requestID)
    XCTAssertTrue(model.apply(try XCTUnwrap(result)))
    if case .nativeDocument(let document) = result?.content {
      container.update(
        state: .init(
          url: document.url, fallbackTitle: "report.pdf", resourceLease: document.resourceLease),
        session: session)
    }
    result = nil
    model.close()
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertEqual(try Data(contentsOf: url), fixture.bytes)
    XCTAssertGreaterThan(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    XCTAssertGreaterThan(fixture.reads.count, 1)
    container.release()
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
  }

  func testChangedVersionCancelledAndStaleStreamsRemovePartialCache() async throws {
    for failure in [Fixture.Failure.changed, .cancelled, .stale] {
      let fixture = try Fixture(
        bytes: Data(("%PDF-1.7\n" + String(repeating: "x", count: 140_000)).utf8),
        name: "report.pdf", failure: failure)
      defer { fixture.cleanup() }
      let result = await fixture.runtime.load(fixture.request)
      XCTAssertEqual(result.content, .empty)
      XCTAssertEqual(result.resolution, failure == .changed ? .remoteError : .remoteUnavailable)
      XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
      XCTAssertGreaterThanOrEqual(fixture.reads.count, 2)
      XCTAssertLessThanOrEqual(fixture.reads.count, 3)
    }
  }

  func testPipelinedStreamingRunsChunksConcurrentlyAndAssemblesInOrder() async throws {
    let chunkSize = SSHRemoteFilesLimits.maximumReadBytes
    var source = Data()
    for i in 0..<6 {
      source.append(Data(String(repeating: String(UnicodeScalar(65 + i)!), count: chunkSize).utf8))
    }
    let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cacheRoot) }
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
      rootPath: "/project", path: "/project/big.txt")
    let request = FilePreviewRuntimeLoadRequest(
      requestID: "req",
      identity: .init(
        workspaceID: "w", tabID: "t", paneID: "p", location: .remote(location),
        generation: .initial))
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: "ssh", cwdSource: .sshRemote, path: "/project",
      remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: "helper", remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil)
    var inFlight = 0
    var maxInFlight = 0
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { _, rpc in
            inFlight += 1
            maxInFlight = max(maxInFlight, inFlight)
            defer { inFlight -= 1 }
            let offset = Int(rpc.offset!)
            // Complete later chunks slightly earlier to verify offset-ordered assembly.
            let chunkIndex = offset / chunkSize
            let delayMS = chunkIndex == 0 ? 1 : max(1, (6 - chunkIndex) * 5)
            try await Task.sleep(for: .milliseconds(delayMS))
            let end = min(source.count, offset + rpc.maxBytes!)
            return .read(
              .init(
                kind: .file, size: Int64(source.count), offset: Int64(offset), text: nil,
                isBinary: false, hasMore: end < source.count,
                data: source.subdata(in: offset..<end), revision: Fixture.revision))
          }, isCurrent: { true })
      }, restoredShellTarget: { _ in target }, cacheRoot: cacheRoot)
    let result = await runtime.load(request)
    guard case .text(let content) = result.content else { return XCTFail("Expected text") }
    XCTAssertEqual(Data(content.text.utf8), source)
    XCTAssertGreaterThan(maxInFlight, 1, "Expected chunks after chunk 0 to pipeline concurrently")
  }

  func testUnsupportedBinaryDoesNotCreateCache() async throws {
    let fixture = try Fixture(bytes: Data([0, 1, 2, 3]), name: "file.bin")
    defer { fixture.cleanup() }
    let result = await fixture.runtime.load(fixture.request)
    XCTAssertEqual(result.resolution, .binary)
    XCTAssertEqual(result.content, .empty)
    XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
  }

  func testLoadPinsReaderOnceAcrossChunksAndRejectsSelectionABA() async throws {
    let fixture = try Fixture(bytes: Data(), name: "report.pdf")
    defer { fixture.cleanup() }
    var selectionRevision = 1
    var preparations = 0
    var reads = 0
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: "ssh", cwdSource: .sshRemote, path: "/project",
      remoteConnectionGeneration: nil, remoteCapabilitySessionID: "helper", remoteSession: nil,
      remoteTool: nil, registrationGeneration: nil)
    let runtime = RemoteFilePreviewRuntime(
      capture: { _, _ in
        .init(
          reader: { _, _ in
            XCTFail("Load must prepare its own reader")
            throw SSHRemoteFilesError.unavailable
          },
          isCurrent: { true },
          readerForLoad: { _ in
            preparations += 1
            let pinned = selectionRevision
            return { _, rpc in
              guard selectionRevision == pinned else { throw SSHRemoteFilesError.staleContext }
              reads += 1
              selectionRevision += 2
              return .read(
                .init(
                  kind: .file, size: 100_000, offset: rpc.offset!, text: nil, isBinary: false,
                  hasMore: true, data: Data("%PDF-1.7".utf8), revision: Fixture.revision))
            }
          })
      }, restoredShellTarget: { _ in target }, cacheRoot: fixture.cacheRoot)
    let result = await runtime.load(fixture.request)
    XCTAssertEqual(result.resolution, .remoteUnavailable)
    XCTAssertEqual(preparations, 1)
    XCTAssertEqual(reads, 1)
    XCTAssertTrue(try fixture.cacheDirectories().isEmpty)
  }

  private func nativeURL(_ result: FilePreviewRuntimeLoadResult?) -> URL? {
    guard case .nativeDocument(let document) = result?.content else { return nil }
    return document.url
  }

  @MainActor
  private final class Fixture {
    enum Failure { case changed, cancelled, stale }
    static let revision = String(repeating: "a", count: 64)
    let bytes: Data
    let request: FilePreviewRuntimeLoadRequest
    let cacheRoot: URL
    var reads: [SSHRemoteFilesRequest] = []
    var current = true
    var runtime: RemoteFilePreviewRuntime!

    init(
      bytes: Data, name: String, limits: LocalFilePreviewLimits = .init(), failure: Failure? = nil
    ) throws {
      self.bytes = bytes
      cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let location = try RemoteFileLocation(
        sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
        rootPath: "/project", path: "/project/" + name)
      request = .init(
        requestID: "request",
        identity: .init(
          workspaceID: "w", tabID: "t", paneID: "p", location: .remote(location),
          generation: .initial))
      let target = TerminalContextTarget(
        locality: .remote, paneContentID: "ssh", cwdSource: .sshRemote, path: "/project",
        remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
        remoteCapabilitySessionID: "helper", remoteSession: nil, remoteTool: nil,
        registrationGeneration: nil)
      runtime = RemoteFilePreviewRuntime(
        capture: { [weak self] _, _ in
          .init(
            reader: { [weak self] _, rpc in
              guard let self else { throw SSHRemoteFilesError.unavailable }
              reads.append(rpc)
              if reads.count == 2 {
                if failure == .cancelled { throw CancellationError() }
                if failure == .stale { current = false }
              }
              let offset = Int(rpc.offset!)
              let end = min(bytes.count, offset + rpc.maxBytes!)
              return .read(
                .init(
                  kind: .file, size: Int64(bytes.count), offset: Int64(offset), text: nil,
                  isBinary: false, hasMore: end < bytes.count,
                  data: bytes.subdata(in: offset..<end),
                  revision: failure == .changed && reads.count == 2
                    ? String(repeating: "b", count: 64) : Self.revision))
            }, isCurrent: { [weak self] in self?.current == true })
        }, restoredShellTarget: { _ in target }, limits: limits, cacheRoot: cacheRoot)
    }

    func cacheDirectories() throws -> [URL] {
      guard FileManager.default.fileExists(atPath: cacheRoot.path) else { return [] }
      return try FileManager.default.contentsOfDirectory(
        at: cacheRoot, includingPropertiesForKeys: nil)
    }

    func cleanup() { try? FileManager.default.removeItem(at: cacheRoot) }
  }
}
