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
