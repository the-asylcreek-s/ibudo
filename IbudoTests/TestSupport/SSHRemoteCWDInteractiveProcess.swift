import Foundation
import GhosttyTerminal
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class SSHRemoteCWDInteractiveProcess {
  private let factory = SSHOpenSSHCapturingSessionFactory(cleanupWaitAttempts: 500)
  private let outputBridge = BoundedSSHTerminalOutputBridge(deliver: { _ in true })
  private(set) var exitReport: TerminalProcessExitReport?
  let arguments: [String]

  init(request: SSHTerminalLaunchRequest, executablePath: String) throws {
    let invocation = SSHInvocation(
      executable: request.argv.executable,
      arguments: request.argv.arguments.map {
        $0.replacingOccurrences(of: "'/usr/bin/ssh'", with: "'\(executablePath)'")
      })
    arguments = invocation.arguments
    let controlled = SSHTerminalLaunchRequest(
      workspaceTabID: request.workspaceTabID, paneContentID: request.paneContentID,
      paneIndex: request.paneIndex, launchIdentity: request.launchIdentity,
      argv: invocation, environment: request.environment,
      childEnvironment: request.childEnvironment, generation: request.generation)
    _ = try factory.startSession(
      for: controlled,
      terminalSession: InMemoryTerminalSession(write: { _ in }, resize: { _ in }),
      outputBridge: outputBridge,
      onExec: {}, onExit: { [weak self] in self?.exitReport = $0 })
  }

  var isRunning: Bool { !factory.didExit }

  func send(_ source: String) throws {
    guard isRunning, factory.terminalSession != nil else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("interactive session ended")
    }
    factory.writeInput(Data(source.utf8))
  }

  func waitForMarker(_ marker: String) async throws -> String {
    try await waitForOutput { $0.contains(marker) }
  }

  func waitForPattern(_ pattern: String) async throws -> String {
    let expression = try NSRegularExpression(pattern: pattern)
    return try await waitForOutput {
      expression.firstMatch(in: $0, range: NSRange($0.startIndex..<$0.endIndex, in: $0)) != nil
    }
  }

  private func waitForOutput(_ predicate: (String) -> Bool) async throws -> String {
    for _ in 0..<3_500 {
      let text = factory.capturedOutput
      if predicate(text) { return text }
      guard isRunning else {
        throw SSHOpenSSHFixture.FixtureError.unavailable("interactive session ended: \(text)")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "interactive output unavailable: \(factory.capturedOutput)")
  }

  func finish() async throws -> String {
    if isRunning {
      try send("exit\n")
      for _ in 0..<500 where isRunning { try await Task.sleep(for: .milliseconds(10)) }
    }
    let exitedNormally = !isRunning && exitReport?.status == .exited(code: 0)
    try await factory.stopAndWait()
    guard exitedNormally else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "interactive session did not exit successfully: \(factory.capturedOutput)")
    }
    return factory.capturedOutput
  }

  func waitForCleanup() async throws { try await factory.stopAndWait() }

  func close() {
    factory.requestStop()
  }
}
