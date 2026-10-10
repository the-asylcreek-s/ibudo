import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

/// Opt-in network acceptance using two independent owned connections to mini.
@MainActor
final class SSHFileCopyMiniAcceptanceTests: XCTestCase {
  func testDownloadRelayCollisionsAndCancellationOnMini() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["IBUDO_SSH_COPY_ACCEPTANCE"] == "1",
                      "Opt in to disposable copy fixtures on mini")
    let fixture = try MiniCopyFixture()
    do {
      try fixture.install()
      let sourceSession = try await fixture.connect(pane: "copy-mini-source")
      let destinationSession = try await fixture.connect(pane: "copy-mini-destination")
      let bytes = Data((0..<262_157).map { UInt8($0 % 251) })
      let original = fixture.local.appending(path: "résumé binary.dat")
      try bytes.write(to: original)
      let expectedHash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      let uploaded = try await fixture.registry.copyFile(
        .local(.capture(original)), to: .remote(path: fixture.remote + "/source", session: sourceSession))
      let source = try await fixture.registry.captureRemoteCopyFile(uploaded.path, session: sourceSession)
      let downloads = fixture.local.appending(path: "downloads")
      try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
      let folder = try SSHLocalCopyFolder.capture(downloads)
      for policy in [SSHFileUploadCollisionPolicy.keepBoth, .keepBoth, .skip, .replace] {
        let downloaded = try await fixture.registry.copyFile(
          .remote(source), to: .local(folder), collisionPolicy: policy)
        XCTAssertEqual(downloaded.outcome, policy == .skip ? .skipped : .uploaded)
        XCTAssertEqual(try Data(contentsOf: URL(filePath: downloaded.path)), bytes)
        let relayed = try await fixture.registry.copyFile(
          .remote(source), to: .remote(path: fixture.remote + "/destination", session: destinationSession),
          collisionPolicy: policy)
        XCTAssertEqual(relayed.outcome, policy == .skip ? .skipped : .uploaded)
        let digest = try fixture.ssh("shasum -a 256 " + MiniCopyFixture.quote(relayed.path))
        XCTAssertTrue(digest.hasPrefix(expectedHash + " "))
      }
      // Empty files still require a valid remote revision and final publication.
      let empty = fixture.local.appending(path: "empty.bin")
      try Data().write(to: empty)
      let emptyUpload = try await fixture.registry.copyFile(
        .local(.capture(empty)), to: .remote(path: fixture.remote + "/source", session: sourceSession))
      let emptySource = try await fixture.registry.captureRemoteCopyFile(emptyUpload.path, session: sourceSession)
      let emptyDownload = try await fixture.registry.copyFile(.remote(emptySource), to: .local(folder))
      XCTAssertEqual(try Data(contentsOf: URL(filePath: emptyDownload.path)), Data())

      let cancelledFolder = fixture.local.appending(path: "cancelled")
      try FileManager.default.createDirectory(at: cancelledFolder, withIntermediateDirectories: false)
      let progress = MiniCopyProgress()
      let cancelled = Task {
        try await fixture.registry.copyFile(
          .remote(source), to: .local(.capture(cancelledFolder)), progress: { _ in
            await progress.started()
            try? await Task.sleep(for: .seconds(30))
          })
      }
      let deadline = ContinuousClock.now.advanced(by: .seconds(15))
      while !(await progress.hasStarted), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      cancelled.cancel()
      do { _ = try await cancelled.value; XCTFail("Cancelled download published") }
      catch { XCTAssertEqual(error as? SSHFileUploadError, .cancelled) }
      XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cancelledFolder.path).isEmpty)
      let afterCancellation = try await fixture.registry.captureRemoteCopyFile(
        uploaded.path, session: sourceSession)
      let resumed = try await fixture.registry.copyFile(
        .remote(afterCancellation), to: .local(.capture(cancelledFolder)))
      XCTAssertEqual(try Data(contentsOf: URL(filePath: resumed.path)), bytes)
      XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: downloads.path)
        .contains { $0.hasSuffix(".partial") })
      XCTAssertEqual(try Data(contentsOf: original), bytes)
      XCTAssertTrue(try fixture.ssh("shasum -a 256 " + MiniCopyFixture.quote(uploaded.path))
        .hasPrefix(expectedHash + " "))
      print("Mini copy acceptance: download, relay, all collisions, empty file, cancellation and source integrity passed")
    } catch {
      await fixture.close()
      throw error
    }
    await fixture.close()
  }
}

private actor MiniCopyProgress {
  private(set) var hasStarted = false
  func started() { hasStarted = true }
}
