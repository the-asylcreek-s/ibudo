import CryptoKit
import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHImagePasteMiniAcceptanceTests: XCTestCase {
  func testOwnedSSHUploadCancellationAndPersistenceOnMini() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["IBUDO_SSH_IMAGE_PASTE_ACCEPTANCE"] == "1",
                      "Opt in to real SSH uploads on mini")
    let profile = try SSHProfile(displayName: "mini", address: "mini",
                                 createdAt: .distantPast, updatedAt: .distantPast)
    let base = try SSHArgvBuilder().buildInvocation(for: SSHPaneLaunchIdentity(profile: profile))
    let connection = try SSHOwnedConnection(base: base)
    let master = try startMaster(connection, base: base, environment: environment)
    defer { connection.close(); if master.isRunning { master.terminate() } }
    try await authenticate(connection, environment: environment)
    let bytes = try XCTUnwrap(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aT2sAAAAASUVORK5CYII="))
    let origin = SSHImagePasteOrigin(paneContentID: "mini-acceptance",
      processGeneration: SSHProcessGeneration(), workspaceTabID: nil, windowID: nil)
    let timestamp = SSHImagePasteTransfer.timestamp(Date())
    var paths: [String] = []
    var cleanupConnection = connection
    var secondMaster: Process?
    defer {
      cleanupConnection.close()
      if let secondMaster, secondMaster.isRunning { secondMaster.terminate() }
    }
    do {
      for _ in 0..<2 {
        paths.append(try await SSHImagePasteTransfer.upload(bytes, origin: origin,
          connection: connection, environment: environment, timestamp: timestamp))
      }
      XCTAssertNotEqual(paths[0], paths[1])
      try await verify(paths, bytes: bytes, connection: connection, environment: environment)

      let sleep = connection.imagePasteDestination(paneContentID: origin.paneContentID,
        environment: environment, command: "sleep 30")
      let task = Task { try await SSHCapabilityProcessAdapter().run(sleep) }
      try await Task.sleep(for: .milliseconds(300))
      let cancellationStart = ContinuousClock.now
      task.cancel()
      do {
        let result = try await task.value
        XCTAssertTrue(result.cancelled)
      } catch is CancellationError { }
      XCTAssertLessThan(cancellationStart.duration(to: .now), .seconds(5))
      try await authenticate(connection, environment: environment)
      try await verify(paths, bytes: bytes, connection: connection, environment: environment)

      let unavailable = try SSHOwnedConnection(base: base)
      defer { unavailable.close() }
      let missingMasterStart = ContinuousClock.now
      do {
        _ = try await SSHImagePasteTransfer.upload(bytes, origin: origin,
          connection: unavailable, environment: environment, timestamp: timestamp)
        XCTFail("Upload without an owned master must fail")
      } catch SSHImagePasteError.uploadFailed { }
      XCTAssertLessThan(missingMasterStart.duration(to: .now), .seconds(5))

      connection.close()
      let closeDeadline = ContinuousClock.now.advanced(by: .seconds(5))
      while master.isRunning && ContinuousClock.now < closeDeadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertFalse(master.isRunning)
      cleanupConnection = try SSHOwnedConnection(base: base)
      secondMaster = try startMaster(cleanupConnection, base: base, environment: environment)
      try await authenticate(cleanupConnection, environment: environment)
      try await verify(paths, bytes: bytes, connection: cleanupConnection, environment: environment)
    } catch {
      try? await remove(paths, connection: cleanupConnection, environment: environment)
      throw error
    }
    try await remove(paths, connection: cleanupConnection, environment: environment)
  }

  func testOwnedSSHFileBatchOnMini() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["IBUDO_SSH_FILE_PASTE_ACCEPTANCE"] == "1",
      "Opt in to real file-batch uploads on mini")
    let helper = try XCTUnwrap(environment["IBUDO_SSH_FILE_PASTE_HELPER"],
      "Set the absolute path of mini's installed ibudo-remote helper")
    let profile = try SSHProfile(displayName: "mini", address: "mini",
      createdAt: .distantPast, updatedAt: .distantPast)
    let base = try SSHArgvBuilder().buildInvocation(for: SSHPaneLaunchIdentity(profile: profile))
    let connection = try SSHOwnedConnection(base: base)
    let master = try startMaster(connection, base: base, environment: environment)
    defer { connection.close(); if master.isRunning { master.terminate() } }
    try await authenticate(connection, environment: environment)
    let origin = SSHImagePasteOrigin(paneContentID: "mini-acceptance", processGeneration: .init(),
      workspaceTabID: nil, windowID: nil)
    let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: local) }
    let names = ["résumé space.pdf", "quote'$().zip", "empty.bin"]
    let bytes = [Data(repeating: 42, count: 2_000_000), Data([0, 255, 10]), Data()]
    let files = try zip(names, bytes).map { name, data in
      let url = local.appendingPathComponent(name)
      try data.write(to: url)
      return try SSHLocalUploadFile.capture(url)
    }
    let directory = try await SSHFilePasteTransfer.create(origin: origin, connection: connection,
      environment: environment, timestamp: SSHImagePasteTransfer.timestamp(Date()))
    do {
      let paths = try await SSHFilePasteTransfer.uploadBatch(files + [files[0]], directory: directory,
        upload: { file in
          let prepared = connection.imagePasteDestination(paneContentID: origin.paneContentID,
            environment: environment, command: SSHImagePasteTransfer.quote(helper) + " internal-upload")
          return try await SSHFileUploadTransfer.upload(file, destination: directory,
            handle: SSHCapabilityProcessAdapter().startStreaming(prepared))
        }, validate: {}, cleanup: {
          await SSHFilePasteTransfer.cleanup(directory, origin: origin, connection: connection,
            environment: environment)
        })
      XCTAssertEqual(paths.map { ($0 as NSString).lastPathComponent }, names + ["résumé space (1).pdf"])
      for (path, data) in zip(paths, bytes + [bytes[0]]) {
        let quoted = SSHImagePasteTransfer.quote(path)
        let command = "shasum -a 256 " + quoted + " | cut -d ' ' -f 1; "
          + "if [ $(uname) = Darwin ]; then stat -f '%Lp' "
          + SSHImagePasteTransfer.quote(directory) + " " + quoted + "; else stat -c '%a' "
          + SSHImagePasteTransfer.quote(directory) + " " + quoted + "; fi"
        let result = try await run(command, connection: connection, environment: environment)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), hash + "\n700\n600\n")
      }
    } catch {
      _ = await SSHFilePasteTransfer.cleanup(directory, origin: origin, connection: connection,
        environment: environment)
      throw error
    }
    let cleaned = await SSHFilePasteTransfer.cleanup(directory, origin: origin, connection: connection,
      environment: environment)
    XCTAssertTrue(cleaned)
    let result = try await run("test ! -e " + SSHImagePasteTransfer.quote(directory),
      connection: connection, environment: environment)
    XCTAssertEqual(result.exitCode, 0)
  }

  private func startMaster(_ connection: SSHOwnedConnection, base: SSHInvocation,
                           environment: [String: String]) throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/ssh")
    process.arguments = ["-M", "-N", "-S", connection.socketPath, "-o", "ControlPersist=no",
                         "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"] + base.arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }

  private func authenticate(_ connection: SSHOwnedConnection,
                            environment: [String: String]) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { try await connection.waitUntilAuthenticated(environment: environment) }
      group.addTask {
        try await Task.sleep(for: .seconds(15))
        throw NSError(domain: "MiniAcceptanceAuthenticationTimeout", code: 1)
      }
      defer { group.cancelAll() }
      _ = try await group.next()
    }
  }

  private func verify(_ paths: [String], bytes: Data, connection: SSHOwnedConnection,
                      environment: [String: String]) async throws {
    let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    for path in paths {
      let directory = URL(filePath: path).deletingLastPathComponent().path
      let command = "shasum -a 256 '\(path)' | cut -d ' ' -f 1; "
        + "if [ $(uname) = Darwin ]; then stat -f '%Lp' '\(directory)' '\(path)'; "
        + "else stat -c '%a' '\(directory)' '\(path)'; fi"
      let result = try await run(command, connection: connection, environment: environment)
      XCTAssertEqual(result.exitCode, 0)
      XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "\(sha)\n700\n600\n")
    }
  }

  private func remove(_ paths: [String], connection: SSHOwnedConnection,
                      environment: [String: String]) async throws {
    for path in paths {
      // Only paths accepted by the production acknowledgement validator enter this list.
      let directory = URL(filePath: path).deletingLastPathComponent().path
      let result = try await run("rm -f -- '\(path)' && rmdir -- '\(directory)'",
                                 connection: connection, environment: environment)
      XCTAssertEqual(result.exitCode, 0, "Remove the exact acceptance fixture")
    }
  }

  private func run(_ command: String, connection: SSHOwnedConnection,
                   environment: [String: String]) async throws -> SSHCapabilityProcessResult {
    try await SSHCapabilityProcessAdapter().run(connection.imagePasteDestination(
      paneContentID: "mini-acceptance", environment: environment, command: command))
  }
}
