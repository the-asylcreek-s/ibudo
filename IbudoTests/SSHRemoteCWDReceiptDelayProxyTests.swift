import Foundation
import XCTest

final class SSHRemoteCWDReceiptDelayProxyTests: XCTestCase {
  func testCleanupFaultsRemainRetryableAtEveryBoundary() throws {
    for boundary in SSHRemoteCWDReceiptProxyCleanupBoundary.allCases {
      let fixture = try Fixture()
      defer { fixture.cleanup() }
      let fault = OneShotCleanupFault(boundary)
      let proxy = try fixture.proxy(cleanupFault: fault.check)

      XCTAssertThrowsError(try proxy.stop(), "\(boundary)")
      try proxy.stop()
      try proxy.stop()

      XCTAssertEqual(try Data(contentsOf: fixture.publicationURL), fixture.originalPublication)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.socketURL.path))
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.socketDirectoryURL.path))
    }
  }

  func testCleanupDoesNotRepublishAfterReplacementOrDestroy() throws {
    do {
      let fixture = try Fixture()
      defer { fixture.cleanup() }
      let proxy = try fixture.proxy()
      let replacement = Data("v1\n/replacement/socket\nreplacement-token\n".utf8)
      try replacement.write(to: fixture.publicationURL, options: .atomic)

      try proxy.stop()

      XCTAssertEqual(try Data(contentsOf: fixture.publicationURL), replacement)
    }

    do {
      let fixture = try Fixture()
      defer { fixture.cleanup() }
      let proxy = try fixture.proxy()
      try FileManager.default.removeItem(at: fixture.publicationURL)

      try proxy.stop()

      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.publicationURL.path))
    }
  }
}

private final class OneShotCleanupFault: @unchecked Sendable {
  private let target: SSHRemoteCWDReceiptProxyCleanupBoundary
  private let lock = NSLock()
  private var failed = false

  init(_ target: SSHRemoteCWDReceiptProxyCleanupBoundary) {
    self.target = target
  }

  func check(_ boundary: SSHRemoteCWDReceiptProxyCleanupBoundary) throws {
    let shouldFail = lock.withLock { () -> Bool in
      guard boundary == target, !failed else { return false }
      failed = true
      return true
    }
    if shouldFail { throw CleanupError.injected }
  }

  private enum CleanupError: Error {
    case injected
  }
}

private final class Fixture {
  let rootURL: URL
  let namespaceURL: URL
  let socketDirectoryURL: URL
  let socketURL: URL
  let publicationURL: URL
  let originalPublication: Data

  init() throws {
    rootURL = URL(filePath: "/private/tmp").appendingPathComponent(
      "i03-\(UUID().uuidString.prefix(8))", isDirectory: true)
    namespaceURL = rootURL.appendingPathComponent("namespace", isDirectory: true)
    socketDirectoryURL = rootURL.appendingPathComponent("socket", isDirectory: true)
    socketURL = socketDirectoryURL.appendingPathComponent("proxy.sock")
    publicationURL = namespaceURL.appendingPathComponent(String(repeating: "a", count: 32))
    originalPublication = Data("v1\n/upstream/socket\noriginal-token\n".utf8)
    try FileManager.default.createDirectory(at: namespaceURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: socketDirectoryURL, withIntermediateDirectories: true)
    try originalPublication.write(to: publicationURL)
  }

  func proxy(
    cleanupFault: @escaping @Sendable (SSHRemoteCWDReceiptProxyCleanupBoundary) throws -> Void = {
      _ in
    }
  ) throws -> SSHRemoteCWDReceiptDelayProxy {
    try SSHRemoteCWDReceiptDelayProxy(
      namespaceURL: namespaceURL,
      socketURL: socketURL,
      socketDirectoryURL: socketDirectoryURL,
      receiptDelayMilliseconds: 100,
      cleanupFault: cleanupFault
    )
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: rootURL)
  }
}
