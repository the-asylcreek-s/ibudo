import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

final class SSHImagePasteTransferTests: XCTestCase {
  func testRealScriptPreservesBinaryBytesModesAndCreatesUniquePaths() async throws {
    let bytes = Data((0...255).map(UInt8.init)) + Data([0, 10, 13, 255])
    var paths: [String] = []
    defer {
      for path in paths {
        try? FileManager.default.removeItem(at: URL(filePath: path).deletingLastPathComponent())
      }
    }
    for _ in 0..<2 {
      let result = await runScript(bytes: bytes, expected: bytes.count)
      XCTAssertEqual(result.exitCode, 0)
      let path = try SSHImagePasteTransfer.acknowledgedPath(
        result.stdout, timestamp: "19990101-000000")
      paths.append(path)
      XCTAssertEqual(try Data(contentsOf: URL(filePath: path)), bytes)
      let file = try FileManager.default.attributesOfItem(atPath: path)
      let directory = try FileManager.default.attributesOfItem(
        atPath: URL(filePath: path).deletingLastPathComponent().path)
      XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
      XCTAssertEqual((directory[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }
    XCTAssertNotEqual(paths[0], paths[1])
  }

  func testShortInputFailsWithoutAcknowledgementAndRemovesPartialDirectory() async throws {
    func directories() throws -> Set<String> {
      Set(
        try FileManager.default.contentsOfDirectory(atPath: "/tmp").filter {
          $0.hasPrefix("ibudo-paste-19990101-000000-")
        })
    }
    let before = try directories()
    let result = await runScript(bytes: Data([0, 255]), expected: 3)
    XCTAssertNotEqual(result.exitCode, 0)
    XCTAssertTrue(result.stdout.isEmpty)
    XCTAssertEqual(try directories(), before)
  }

  func testOwnedTransportAuthorizationEndsWithConnectionAndIsRepeatableWhileLive() throws {
    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    defer { connection.close() }
    let first = connection.imagePasteDestination(
      paneContentID: "pane", environment: [:], command: "true")
    let second = connection.imagePasteDestination(
      paneContentID: "pane", environment: [:], command: "true")
    try first.authorization.consume()
    try second.authorization.consume()
    XCTAssertTrue(first.arguments.contains("ProxyCommand=/usr/bin/false"))
    XCTAssertTrue(first.arguments.contains("BatchMode=yes"))
    XCTAssertEqual(first.environment["SSH_ASKPASS_REQUIRE"], "never")
    let stale = connection.imagePasteDestination(
      paneContentID: "pane", environment: [:], command: "true")
    connection.close()
    XCTAssertThrowsError(try stale.authorization.consume())
  }

  private func runScript(bytes: Data, expected: Int) async -> SSHCapabilityProcessResult {
    await SSHCapabilityProcessAdapter().runForTesting(
      executablePath: "/bin/sh",
      arguments: ["-c", SSHImagePasteTransfer.script, "sh", "19990101-000000", String(expected)],
      environment: ["PATH": "/usr/bin:/bin"],
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "script", generation: SSHCapabilityConnectionGeneration(), role: .upload),
      deadline: .seconds(5), stdoutLimit: 256, stdin: bytes)
  }
}
