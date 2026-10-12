import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

final class SSHFileUploadHelperTests: XCTestCase {
  func testBundledHelperKeepBothSplitsPeriodBeforeCombiningMark() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let helper = root.appending(
      path: "Ibudo/remote-helpers/bin/ibudo-remote/darwin-arm64/ibudo-remote")
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "upload-combining-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "a.\u{301}txt")
    let bytes = Data([0, 10, 255])
    try bytes.write(to: source)
    // The source itself occupies the original destination name, forcing keep-both numbering.
    let handle = try await SSHCapabilityProcessAdapter().startStreamingForTesting(
      executablePath: helper.path, arguments: ["internal-upload"],
      environment: ["PATH": "/usr/bin:/bin"],
      identity: .init(
        paneContentID: "upload-combining", generation: SSHCapabilityConnectionGeneration(),
        role: .upload))
    let result = try await SSHFileUploadTransfer.upload(
      .capture(source), destination: directory.path, handle: handle)
    XCTAssertTrue(result.basename.utf8.elementsEqual("a (1).\u{301}txt".utf8))
    XCTAssertEqual(result.outcome, .uploaded)
    XCTAssertEqual(try Data(contentsOf: URL(filePath: result.path)), bytes)
    XCTAssertEqual(try Data(contentsOf: source), bytes)
    let process = await handle.wait()
    XCTAssertTrue(process.wasReaped)
  }

  func testBundledHelperStreamsBytesAndCollisionPolicies() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let helper = root.appending(
      path: "Ibudo/remote-helpers/bin/ibudo-remote/darwin-arm64/ibudo-remote")
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "upload-helper-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appending(path: "destination")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let source = directory.appending(path: "binary.dat")
    let bytes = Data((0..<131_333).map { UInt8($0 % 256) })
    try bytes.write(to: source)
    for (policy, expectedName, outcome) in [
      (SSHFileUploadCollisionPolicy.keepBoth, "binary.dat", SSHFileUploadResult.Outcome.uploaded),
      (.keepBoth, "binary (1).dat", .uploaded), (.skip, "binary.dat", .skipped),
      (.replace, "binary.dat", .uploaded),
    ] {
      let handle = try await SSHCapabilityProcessAdapter().startStreamingForTesting(
        executablePath: helper.path, arguments: ["internal-upload"],
        environment: ["PATH": "/usr/bin:/bin"],
        identity: .init(
          paneContentID: "upload-real", generation: SSHCapabilityConnectionGeneration(),
          role: .upload))
      let result = try await SSHFileUploadTransfer.upload(
        .capture(source), destination: destination.path,
        collisionPolicy: policy, handle: handle)
      XCTAssertEqual(result.basename, expectedName)
      XCTAssertEqual(result.outcome, outcome)
      XCTAssertEqual(try Data(contentsOf: URL(filePath: result.path)), bytes)
      let process = await handle.wait()
      XCTAssertTrue(process.wasReaped)
    }
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: destination.path).contains {
        $0.hasPrefix(".ibudo")
      })
  }
}
