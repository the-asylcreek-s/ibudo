import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteHelperConcurrentInstallSwiftPMTests {
  @Test func readinessCleanupPreservesAnotherActiveUpload() async throws {
    let fixture = try BundleFixture()
    let uploadCommand = try await command(
      role: .upload, nonce: String(repeating: "b", count: 32), fixture: fixture)
    let cleanupCommand = try await command(
      role: .cleanup, nonce: String(repeating: "a", count: 32), fixture: fixture)
    let home = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-concurrent-install-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }

    let upload = shell(uploadCommand, home: home)
    let input = Pipe()
    upload.standardInput = input
    upload.standardOutput = Pipe()
    upload.standardError = Pipe()
    try upload.run()
    defer {
      try? input.fileHandleForWriting.close()
      if upload.isRunning { upload.terminate() }
      upload.waitUntilExit()
    }
    try input.fileHandleForWriting.write(contentsOf: Data("verified bytes".utf8))

    let platform = home.appending(path: ".ibudo/bin/ibudo-remote/1.0/linux-amd64")
    let candidate = platform.appending(path: "ibudo-upload-" + String(repeating: "b", count: 32))
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    while !FileManager.default.fileExists(atPath: candidate.path)
      && ProcessInfo.processInfo.systemUptime < deadline
    {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(FileManager.default.fileExists(atPath: candidate.path))
    let installed = platform.appending(path: "ibudo-remote")
    try Data("installed helper".utf8).write(to: installed)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: installed.path)
    let otherMarker = platform.appending(
      path: ".ibudo-success-" + String(repeating: "c", count: 32) + ".tmp")
    try Data("in progress".utf8).write(to: otherMarker)

    let cleanup = shell(cleanupCommand, home: home)
    cleanup.standardInput = FileHandle.nullDevice
    cleanup.standardOutput = Pipe()
    cleanup.standardError = Pipe()
    try cleanup.run()
    cleanup.waitUntilExit()
    #expect(cleanup.terminationStatus == 0)
    #expect(FileManager.default.fileExists(atPath: candidate.path))
    #expect(FileManager.default.fileExists(atPath: otherMarker.path))

    try input.fileHandleForWriting.close()
    upload.waitUntilExit()
    #expect(upload.terminationStatus == 0)
    #expect(FileManager.default.fileExists(atPath: candidate.path))
  }

  private func command(
    role: SSHCapabilityProcessRole, nonce: String, fixture: BundleFixture
  ) async throws -> String {
    let executor = RecordingBootstrapExecutor(probe: .incompatible)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: executor, randomHex: { nonce })
    let result = try await coordinator.start()
    await result.markTransportsReady()
    let roles = await executor.roles
    let commands = await executor.commands
    let index = try #require(roles.firstIndex(of: role))
    return commands[index]
  }

  private func shell(_ command: String, home: URL) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.environment = ["HOME": home.path, "PATH": SSHCapabilityEnvironmentPolicy.systemPath]
    return process
  }
}
