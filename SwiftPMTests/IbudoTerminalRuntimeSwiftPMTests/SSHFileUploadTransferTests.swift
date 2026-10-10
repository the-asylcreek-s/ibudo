import CryptoKit
import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

final class SSHFileUploadTransferTests: XCTestCase {
  func testBinaryEmptyAndChunkBoundedBackpressure() async throws {
    for size in [0, 131_333] {
      let data = Data((0..<size).map { UInt8($0 % 256) })
      let url = try fixture(data)
      defer { try? FileManager.default.removeItem(at: url) }
      let handle = UploadTestHandle()
      let result = try await SSHFileUploadTransfer.upload(
        .capture(url), destination: "/remote", handle: handle)
      XCTAssertEqual(result.outcome, .uploaded)
      XCTAssertEqual(handle.body, data)
      XCTAssertTrue(handle.chunkSizes.allSatisfy { $0 <= 65_536 })
      XCTAssertEqual(handle.maximumConcurrentWrites, 1)
      XCTAssertEqual(
        handle.commitHash, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
      XCTAssertTrue(handle.cancelled)
    }
  }

  func testContinuingProgressHasNoFixedTotalDeadline() async throws {
    let url = try fixture(Data(repeating: 3, count: 400_000))
    defer { try? FileManager.default.removeItem(at: url) }
    let result = try await SSHFileUploadTransfer.upload(
      .capture(url), destination: "/remote",
      handle: UploadTestHandle(mode: .slowBody), idleTimeout: .milliseconds(60))
    XCTAssertEqual(result.bytes, 400_000)
  }

  func testSourceReplacementAndNonregularRejected() throws {
    let url = try fixture(Data([1, 2]))
    defer { try? FileManager.default.removeItem(at: url) }
    let captured = try SSHLocalUploadFile.capture(url)
    try Data([3, 4]).write(to: url, options: .atomic)
    XCTAssertThrowsError(try captured.openValidated())
    XCTAssertThrowsError(try SSHLocalUploadFile.capture(url.deletingLastPathComponent()))
    let link = url.appendingPathExtension("link")
    defer { try? FileManager.default.removeItem(at: link) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    XCTAssertThrowsError(try SSHLocalUploadFile.capture(link))
  }

  func testMissingSourceIsRejectedBeforeTransfer() async throws {
    let url = try fixture(Data([1]))
    let source = try SSHLocalUploadFile.capture(url)
    try FileManager.default.removeItem(at: url)
    let handle = UploadTestHandle()
    do {
      _ = try await SSHFileUploadTransfer.upload(source, destination: "/remote", handle: handle)
      XCTFail("missing source accepted")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .sourceUnavailable) }
    XCTAssertTrue(handle.body.isEmpty)
    XCTAssertNil(handle.commitHash)
  }

  func testMutationDuringWritePreventsCommit() async throws {
    let url = try fixture(Data(repeating: 1, count: 70_000))
    defer { try? FileManager.default.removeItem(at: url) }
    let handle = UploadTestHandle()
    handle.onBody = { try Data([2]).write(to: url) }
    do {
      _ = try await SSHFileUploadTransfer.upload(
        .capture(url), destination: "/remote", handle: handle)
      XCTFail("changed source accepted")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .sourceChanged) }
    XCTAssertNil(handle.commitHash)
  }

  func testLostOrInvalidAcknowledgementIsUnconfirmed() async throws {
    for mode in [UploadTestHandle.Mode.missingResult, .wrongPath, .wrongID, .wrongName] {
      let url = try fixture(Data([0, 255]))
      defer { try? FileManager.default.removeItem(at: url) }
      let handle = UploadTestHandle(mode: mode)
      do {
        _ = try await SSHFileUploadTransfer.upload(
          .capture(url), destination: "/remote", handle: handle)
        XCTFail("invalid acknowledgement accepted")
      } catch { XCTAssertEqual(error as? SSHFileUploadError, .unconfirmed) }
    }
  }

  func testMalformedPostCommitErrorsAreUnconfirmed() async throws {
    let url = try fixture(Data([1]))
    defer { try? FileManager.default.removeItem(at: url) }
    for mode in [UploadTestHandle.Mode.errorMissingBytes, .errorNonzeroBytes, .errorExtraField] {
      do {
        _ = try await SSHFileUploadTransfer.upload(
          .capture(url), destination: "/remote",
          handle: UploadTestHandle(mode: mode))
        XCTFail("malformed error accepted")
      } catch { XCTAssertEqual(error as? SSHFileUploadError, .unconfirmed) }
    }
    do {
      _ = try await SSHFileUploadTransfer.upload(
        .capture(url), destination: "/remote",
        handle: UploadTestHandle(mode: .validError))
      XCTFail("remote failure accepted")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .remote("publish_failed")) }
  }

  func testCanonicallyEquivalentByteDistinctAcknowledgementsAreUnconfirmed() async throws {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "upload-é-\(UUID().uuidString)")
    try Data([1]).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    for mode in [UploadTestHandle.Mode.normalizedName, .normalizedPath] {
      do {
        _ = try await SSHFileUploadTransfer.upload(
          .capture(url), destination: "/remote",
          handle: UploadTestHandle(mode: mode))
        XCTFail("byte-distinct acknowledgement accepted")
      } catch { XCTAssertEqual(error as? SSHFileUploadError, .unconfirmed) }
    }
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName("e\u{301}.txt", original: "é.txt", policy: .keepBoth))
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName(
        "e\u{301} (1).txt", original: "é.txt", policy: .keepBoth))
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName("a (1).e\u{301}", original: "a.é", policy: .keepBoth))
  }

  func testIdleDeadlineCancelsBlockedWrite() async throws {
    let url = try fixture(Data(repeating: 1, count: 100))
    defer { try? FileManager.default.removeItem(at: url) }
    let handle = UploadTestHandle(mode: .stallBody)
    do {
      _ = try await SSHFileUploadTransfer.upload(
        .capture(url), destination: "/remote", handle: handle,
        idleTimeout: .milliseconds(60))
      XCTFail("stalled transfer completed")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .idleTimeout) }
    XCTAssertTrue(handle.cancelled)
  }

  func testCancellationBeforeCommitAndFinalizationDeadline() async throws {
    let url = try fixture(Data([1]))
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try SSHLocalUploadFile.capture(url)
    let blocked = UploadTestHandle(mode: .stallBody)
    let task = Task {
      try await SSHFileUploadTransfer.upload(source, destination: "/remote", handle: blocked)
    }
    try await Task.sleep(for: .milliseconds(40))
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("cancel accepted")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .cancelled) }
    let final = UploadTestHandle(mode: .stallResult)
    do {
      _ = try await SSHFileUploadTransfer.upload(
        source, destination: "/remote", handle: final,
        finalizationTimeout: .milliseconds(60))
      XCTFail("missing result accepted")
    } catch { XCTAssertEqual(error as? SSHFileUploadError, .unconfirmed) }
  }

  func testCollisionNamesAreRestrictedToHelpersNumbering() {
    XCTAssertTrue(
      SSHFileUploadTransfer.validResultName("a (1).txt", original: "a.txt", policy: .keepBoth))
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName("evil.txt", original: "a.txt", policy: .keepBoth))
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName("a (1).txt", original: "a.txt", policy: .replace))
    XCTAssertFalse(
      SSHFileUploadTransfer.validResultName("a (01).txt", original: "a.txt", policy: .keepBoth))
    XCTAssertFalse(SSHFileUploadTransfer.validDirectory("/a/../b"))
    XCTAssertFalse(SSHFileUploadTransfer.validDirectory("/a//b"))
  }

  private func fixture(_ bytes: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "upload-test-\(UUID().uuidString)")
    try bytes.write(to: url)
    return url
  }
}

private final class UploadTestHandle: SSHRemoteHelperStreamingHandle, @unchecked Sendable {
  enum Mode {
    case errorMissingBytes, errorNonzeroBytes, errorExtraField, validError, normalizedName,
      normalizedPath
    case normal, slowBody, missingResult, wrongPath, wrongID, wrongName, stallBody, stallResult
  }
  let role = SSHCapabilityProcessRole.upload
  let processID: Int32 = 1
  let processGroupID: Int32 = 1
  private let lock = NSLock()
  private let mode: Mode
  private var header: [String: Any]?
  private var output = Data()
  private var writes = 0
  private(set) var maximumConcurrentWrites = 0
  private(set) var body = Data()
  private(set) var chunkSizes: [Int] = []
  private(set) var commitHash: String?
  var onBody: (@Sendable () throws -> Void)?
  private var isCancelled = false
  var cancelled: Bool { lock.withLock { isCancelled } }
  init(mode: Mode = .normal) { self.mode = mode }
  func cancel() { lock.withLock { isCancelled = true } }
  func acceptHandshake() async -> Bool { true }
  func closeStdin() async {}
  func waitUntilExit(before: ContinuousClock.Instant) async -> Bool { true }
  func wait() async -> SSHCapabilityProcessResult { fatalError("not used") }

  func write(_ data: Data) async throws {
    writes += 1
    maximumConcurrentWrites = max(maximumConcurrentWrites, writes)
    defer { writes -= 1 }
    guard let header else {
      self.header = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      output =
        try JSONSerialization.data(withJSONObject: [
          "type": "ready", "operationID": self.header!["operationID"]!, "bytes": 0,
        ]) + Data([10])
      return
    }
    if body.count < header["expectedSize"] as! Int {
      if mode == .stallBody {
        while !cancelled { try await Task.sleep(for: .milliseconds(5)) }
        throw CancellationError()
      }
      try await Task.sleep(for: mode == .slowBody ? .milliseconds(20) : .milliseconds(1))
      body.append(data)
      chunkSizes.append(data.count)
      try onBody?()
      return
    }
    let commit = try JSONSerialization.jsonObject(with: data) as! [String: String]
    commitHash = commit["sha256"]
    if mode == .missingResult || mode == .stallResult { return }
    if [.errorMissingBytes, .errorNonzeroBytes, .errorExtraField, .validError].contains(mode) {
      var error: [String: Any] = [
        "type": "error", "operationID": header["operationID"]!, "code": "publish_failed",
      ]
      if mode != .errorMissingBytes { error["bytes"] = mode == .errorNonzeroBytes ? 1 : 0 }
      if mode == .errorExtraField { error["outcome"] = "uploaded" }
      output = try JSONSerialization.data(withJSONObject: error) + Data([10])
      return
    }
    var name = mode == .wrongName ? "different" : header["basename"] as! String
    if mode == .normalizedName { name = byteDistinctCanonicalEquivalent(name) }
    var path = mode == .wrongPath ? "/elsewhere/\(name)" : "/remote/\(name)"
    if mode == .normalizedPath { path = byteDistinctCanonicalEquivalent(path) }
    output =
      try JSONSerialization.data(withJSONObject: [
        "type": "result",
        "operationID": mode == .wrongID ? "other" : header["operationID"]!, "bytes": body.count,
        "outcome": "uploaded", "basename": name,
        "path": path,
      ]) + Data([10])
  }

  private func byteDistinctCanonicalEquivalent(_ value: String) -> String {
    let composed = value.precomposedStringWithCanonicalMapping
    return value.utf8.elementsEqual(composed.utf8)
      ? value.decomposedStringWithCanonicalMapping : composed
  }

  func read(maxBytes: Int) async throws -> Data? {
    if output.isEmpty, mode == .stallResult {
      while !cancelled { try await Task.sleep(for: .milliseconds(5)) }
      throw CancellationError()
    }
    guard !output.isEmpty else { return nil }
    let result = Data(output.prefix(maxBytes))
    output.removeFirst(result.count)
    return result
  }
}
