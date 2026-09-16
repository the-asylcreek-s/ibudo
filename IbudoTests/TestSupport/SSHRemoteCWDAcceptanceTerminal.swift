import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

extension SSHRemoteCWDAcceptanceFixture {
  func assertTerminalEscapeMetadataCannotRetargetRemoteCWD() async throws {
    try await assertTerminalParserEmitsEscapeMetadata()
    let session = try await startSession(index: 0)
    let previous = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    let output = try await runInteractiveSSH(
      session: session,
      input:
        "printf '\\033]7;file://localhost/fake-cwd\\007\\033]0;fake-title\\007IBUDO_TERMINAL_ESCAPE_USABLE\\n'\n"
    )
    XCTAssertTrue(output.contains("IBUDO_TERMINAL_ESCAPE_USABLE"), output)
    session.registry.adapterMetadataChanged(
      session.paneID, signal: .workingDirectory("file://localhost/fake-cwd"))
    session.registry.adapterMetadataChanged(session.paneID, signal: .title("fake-title"))
    XCTAssertEqual(
      session.registry.sshRemoteCWDSnapshot(for: session.paneID)?.location, previous.location)
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
  }

  private func assertTerminalParserEmitsEscapeMetadata() async throws {
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      )
    )
    let base = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: capability.profileIdentity)
    let command =
      "printf '\\033]7;file://localhost/fake-cwd\\007'; printf '\\033]0;fake-title\\007'; printf 'IBUDO_TERMINAL_ESCAPE_USABLE\\n'; sleep 1; exit 0;"
    let invocation = SSHInvocation(
      executable: base.executable,
      arguments: base.arguments + [command]
    )

    let result = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: invocation,
      waitFor: "IBUDO_TERMINAL_ESCAPE_USABLE",
      sshRemoteCapabilityRuntime: runtime
    )

    XCTAssertTrue(result.output.contains("IBUDO_TERMINAL_ESCAPE_USABLE"), result.output)
    XCTAssertTrue(result.metadataSignals.contains(.title("fake-title")))
    XCTAssertTrue(
      result.metadataSignals.contains { signal in
        if case .workingDirectory(let value) = signal { return value.contains("fake-cwd") }
        return false
      }
    )
    XCTAssertNil(result.finalRemoteCWD)
    XCTAssertEqual(result.exitDisposition, .exitStatus(0))
  }
}
