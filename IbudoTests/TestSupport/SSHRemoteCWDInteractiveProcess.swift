import Darwin
import Foundation
import IbudoCore

final class SSHRemoteCWDInteractiveProcess {
  private let process: Process
  private let input: FileHandle
  private let output: FileHandle
  private let outputURL: URL

  init(
    invocation: SSHInvocation,
    environment: [String: String],
    remoteCommand: String? = nil,
    outputDirectoryURL: URL
  ) throws {
    outputURL = outputDirectoryURL.appendingPathComponent(
      "remote-cwd-interactive-\(UUID().uuidString).log")
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("interactive output creation failed")
    }
    output = try FileHandle(forWritingTo: outputURL)
    let pipe = Pipe()
    input = pipe.fileHandleForWriting
    process = Process()
    process.executableURL = URL(fileURLWithPath: invocation.executable)
    process.arguments = invocation.arguments + (remoteCommand.map { [$0] } ?? [])
    process.environment = environment
    process.standardInput = pipe
    process.standardOutput = output
    process.standardError = output
    try process.run()
  }

  var arguments: [String] { process.arguments ?? [] }

  var isRunning: Bool { process.isRunning }

  deinit {
    if process.isRunning {
      _ = Darwin.kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
    }
    try? input.close()
    try? output.close()
    try? FileManager.default.removeItem(at: outputURL)
  }

  func send(_ source: String) throws {
    try input.write(contentsOf: Data(source.utf8))
  }

  func waitForMarker(_ marker: String) async throws -> String {
    for _ in 0..<500 {
      try output.synchronize()
      let text = try String(contentsOf: outputURL, encoding: .utf8)
      if text.contains(marker) { return text }
      if !process.isRunning {
        throw SSHOpenSSHFixture.FixtureError.commandFailed(
          "controlled interactive SSH", process.terminationStatus, text)
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("interactive marker did not appear")
  }

  func waitForPattern(_ pattern: String) async throws -> String {
    let expression = try NSRegularExpression(pattern: pattern)
    for _ in 0..<500 {
      try output.synchronize()
      let text = try String(contentsOf: outputURL, encoding: .utf8)
      let range = NSRange(text.startIndex..<text.endIndex, in: text)
      if expression.firstMatch(in: text, range: range) != nil { return text }
      if !process.isRunning {
        throw SSHOpenSSHFixture.FixtureError.commandFailed(
          "controlled interactive SSH", process.terminationStatus, text)
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("interactive pattern did not appear")
  }

  func finish() throws -> String {
    if process.isRunning {
      try send("exit\n")
      try input.close()
      try SSHRemoteCapabilityAcceptanceFixture.waitForFixtureProcess(
        process,
        timeout: 15,
        command: "controlled interactive SSH"
      )
    }
    try output.synchronize()
    let text = try String(contentsOf: outputURL, encoding: .utf8)
    guard process.terminationStatus == 0 else {
      throw SSHOpenSSHFixture.FixtureError.commandFailed(
        "controlled interactive SSH", process.terminationStatus, text)
    }
    try output.close()
    try? FileManager.default.removeItem(at: outputURL)
    return text
  }
}
