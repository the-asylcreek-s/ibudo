import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

final class SSHImagePasteSwiftPMTests: XCTestCase {
  func testAcknowledgementRejectsExtraOutputAndWrongTimestamp() throws {
    let path = "/tmp/ibudo-paste-20261009-120000-aB01234567/image.png"
    XCTAssertEqual(
      try SSHImagePasteTransfer.acknowledgedPath(
        Data((path + "\n").utf8), timestamp: "20261009-120000"), path)
    XCTAssertThrowsError(
      try SSHImagePasteTransfer.acknowledgedPath(
        Data((path + "\nextra").utf8), timestamp: "20261009-120000"))
    XCTAssertThrowsError(
      try SSHImagePasteTransfer.acknowledgedPath(
        Data((path + "\n").utf8), timestamp: "20261008-120000"))
  }
}

@MainActor
final class SSHImagePasteCoordinatorTests: XCTestCase {
  func testFIFOIncludesDeliveryAndPanesProgressIndependently() async throws {
    let coordinator = SSHImagePasteCoordinator()
    let gate = ImageUploadGate()
    var delivered: [String] = []
    var events: [SSHImagePasteEvent] = []
    coordinator.observer = { events.append($0) }
    let first = origin("a")
    for (origin, byte) in [(first, UInt8(1)), (first, 2), (origin("b"), 3)] {
      coordinator.enqueue(
        origin: origin, bytes: Data([byte]),
        upload: { data, _, _ in
          await gate.wait(data[0])
          return String(data[0])
        }, isCurrent: { true },
        deliver: {
          delivered.append($0)
          return true
        })
    }
    await settle()
    let started = await gate.started
    XCTAssertEqual(Set(started), [1, 3])
    await gate.release(3)
    await settle()
    XCTAssertEqual(delivered, ["3"])
    await gate.release(1)
    await settle()
    XCTAssertEqual(delivered, ["3", "1"])
    await gate.release(2)
    await settle()
    XCTAssertEqual(delivered, ["3", "1", "2"])
    XCTAssertEqual(Set(events.filter { $0.phase == .succeeded }.map(\.operationID)).count, 3)
  }

  func testFailureAdvancesQueueAndDeliveryFailureRetainsPath() async {
    let coordinator = SSHImagePasteCoordinator()
    var events: [SSHImagePasteEvent] = []
    coordinator.observer = { events.append($0) }
    coordinator.enqueue(
      origin: origin("a"), bytes: Data([1]),
      upload: { _, _, _ in
        throw SSHImagePasteError.uploadFailed
      }, isCurrent: { true },
      deliver: { _ in
        XCTFail()
        return true
      })
    coordinator.enqueue(
      origin: origin("a"), bytes: Data([2]), upload: { _, _, _ in "/retained/image.png" },
      isCurrent: { true }, deliver: { _ in false })
    await settle()
    let failures = events.filter { $0.phase == .failed }
    XCTAssertEqual(failures.count, 2)
    XCTAssertEqual(failures.last?.remotePath, "/retained/image.png")
  }

  func testStagedDeliveryFailureReportsFailedCleanup() async {
    let coordinator = SSHImagePasteCoordinator()
    let paths = ["/staged/image.png"]
    var cleanupPaths: [String] = []
    var failure: SSHImagePasteEvent?
    coordinator.observer = { if $0.phase == .failed { failure = $0 } }
    coordinator.enqueue(.init(
      origin: origin("a"), byteCount: 1, fileCount: 1, clipboardMetadata: nil,
      upload: { _, _ in paths },
      cleanup: { cleanupPaths = $0; return false },
      isCurrent: { true }, deliver: { _ in false }, stagedBatch: true))

    await settle()

    XCTAssertEqual(cleanupPaths, paths)
    XCTAssertEqual(failure?.diagnosticCode, SSHImagePasteError.deliveryFailed.rawValue + "_cleanup_failed")
  }

  func testCancellationDropsQueuedAndRejectsActiveCompletion() async {
    let coordinator = SSHImagePasteCoordinator()
    let gate = ImageUploadGate()
    var events: [SSHImagePasteEvent] = []
    coordinator.observer = { events.append($0) }
    for byte: UInt8 in [1, 2] {
      coordinator.enqueue(
        origin: origin("a"), bytes: Data([byte]),
        upload: { data, _, _ in
          await gate.wait(data[0])
          return "/retained/image.png"
        }, isCurrent: { true },
        deliver: { _ in
          XCTFail("Cancelled paste delivered")
          return true
        })
    }
    await settle()
    coordinator.cancel("a")
    await gate.release(1)
    await settle()
    XCTAssertEqual(events.filter { $0.phase == .cancelled }.count, 2)
    let started = await gate.started
    XCTAssertEqual(started, [1])
  }

  func testGenerationChangeAndObserverCloseBeforeDeliveryAreRejected() async {
    for phase in [SSHImagePastePhase.acknowledged, .delivering] {
      let coordinator = SSHImagePasteCoordinator()
      var current = true
      var events: [SSHImagePasteEvent] = []
      coordinator.observer = { event in
        events.append(event)
        if event.phase == phase { current = false }
      }
      coordinator.enqueue(
        origin: origin("a"), bytes: Data([1]), upload: { _, _, _ in "/retained/image.png" },
        isCurrent: { current },
        deliver: { _ in
          XCTFail("Stale paste delivered")
          return true
        })
      await settle()
      XCTAssertEqual(events.last?.phase, .cancelled)
      XCTAssertEqual(events.last?.remotePath, "/retained/image.png")
    }
  }

  func testClipboardMetadataSurvivesSuccessUploadFailureAndRejection() async {
    let metadata = SSHImagePasteClipboardMetadata(offeredTypes: ["public.tiff"],
      sourceType: "public.tiff", conversion: .convertedToPNG)
    for fails in [false, true] {
      let coordinator = SSHImagePasteCoordinator()
      var events: [SSHImagePasteEvent] = []
      coordinator.observer = { events.append($0) }
      coordinator.enqueue(origin: origin("a"), bytes: Data([1]), clipboardMetadata: metadata,
        upload: { _, _, _ in
          if fails { throw SSHImagePasteError.uploadFailed }
          return "/remote/image.png"
        }, isCurrent: { true }, deliver: { _ in true })
      await settle()
      XCTAssertEqual(events.last?.phase, fails ? .failed : .succeeded)
      XCTAssertTrue(events.allSatisfy { $0.clipboardMetadata == metadata })
    }
    let coordinator = SSHImagePasteCoordinator()
    var events: [SSHImagePasteEvent] = []
    coordinator.observer = { events.append($0) }
    let rejected = SSHImagePasteClipboardMetadata(offeredTypes: ["public.tiff"], conversion: .unsupported)
    coordinator.reject(origin: origin("a"), clipboardMetadata: rejected)
    XCTAssertEqual(events.map(\.phase), [.captured, .failed])
    XCTAssertTrue(events.allSatisfy { $0.clipboardMetadata == rejected && $0.byteCount == 0 })
  }

  func testClipboardMetadataBoundsAndSanitizesFormatNames() {
    let metadata = SSHImagePasteClipboardMetadata(
      offeredTypes: Array(repeating: "public.tiff\n" + String(repeating: "x", count: 200), count: 20),
      sourceType: "public.tiff\n\t", conversion: .unsupported)
    XCTAssertEqual(metadata.offeredTypes.split(separator: ",").count, 8)
    XCTAssertLessThanOrEqual(metadata.offeredTypes.count, 775)
    XCTAssertFalse(metadata.offeredTypes.contains("\n"))
    XCTAssertEqual(metadata.sourceType, "public.tiff__")
  }

  func testUploadProgressFollowsTheUploadedTotalWithDistinctPercentsThenClears() async {
    let coordinator = SSHImagePasteCoordinator()
    var reported: [Int?] = []
    coordinator.progressObserver = { _, percent in reported.append(percent) }
    coordinator.enqueue(.init(
      origin: origin("a"), byteCount: 4, fileCount: 1, clipboardMetadata: nil,
      upload: { _, progress in
        for sent: Int64 in [0, 1, 1, 5, 99, 10] { await progress(sent, 10) }
        return ["/remote/a"]
      }, cleanup: { _ in true }, isCurrent: { true }, deliver: { _ in true }))
    await settle()
    XCTAssertEqual(reported, [0, 10, 50, 100, nil])
  }

  func testUploadProgressClearsOnFailureAndStaysSilentWithoutProgress() async {
    let coordinator = SSHImagePasteCoordinator()
    var reported: [Int?] = []
    coordinator.progressObserver = { _, percent in reported.append(percent) }
    coordinator.enqueue(.init(
      origin: origin("a"), byteCount: 10, fileCount: 1, clipboardMetadata: nil,
      upload: { _, progress in
        await progress(5, 10)
        throw SSHImagePasteError.uploadFailed
      }, cleanup: { _ in true }, isCurrent: { true }, deliver: { _ in true }))
    coordinator.enqueue(.init(
      origin: origin("a"), byteCount: 10, fileCount: 1, clipboardMetadata: nil,
      upload: { _, _ in ["/remote/b"] }, cleanup: { _ in true }, isCurrent: { true },
      deliver: { _ in true }))
    await settle()
    XCTAssertEqual(reported, [50, nil])
  }

  private func origin(_ pane: PaneContentID) -> SSHImagePasteOrigin {
    SSHImagePasteOrigin(
      paneContentID: pane, processGeneration: SSHProcessGeneration(), workspaceTabID: "tab",
      windowID: "window")
  }

  private func settle() async {
    for _ in 0..<100 { await Task.yield() }
  }
}

private actor ImageUploadGate {
  var started: [UInt8] = []
  var pending: [UInt8: CheckedContinuation<Void, Never>] = [:]
  func wait(_ byte: UInt8) async {
    started.append(byte)
    await withCheckedContinuation { pending[byte] = $0 }
  }
  func release(_ byte: UInt8) { pending.removeValue(forKey: byte)?.resume() }
}
