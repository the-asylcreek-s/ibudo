import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHUploadSessionTests: XCTestCase {
  func testUploadOptionsRequireRunningManagedSessionRegardlessOfFocus() throws {
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let pane: PaneContentID = "upload-session"
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation,
      channel: SSHRemoteCWDChannel(), launchIdentity: .testProfile(address: "example.invalid"),
      capabilityEnvironment: [:], ownedConnection: nil)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)

    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    defer { connection.close() }
    registry.sshRemoteCWDBindings[pane]?.ownedConnection = connection
    registry.focusedPaneContentID = "local-pane"
    XCTAssertEqual(registry.uploadSessionOptions().map(\.paneContentID), [pane])

    registry.sshProcessLifecycleStore.cancel(paneContentID: pane, generation: process.generation)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    let replacement = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: replacement.generation)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
  }

  func testApprovalAddressPrefersExplicitProfileOverrides() {
    let identity = SSHPaneLaunchIdentity.testProfile(
      address: "ssh://embedded@example.invalid:2200", username: "configured", port: 2222)
    let session = SSHCapturedUploadSession(
      option: .init(paneContentID: "ssh", profileID: UUID(), label: "SSH", helperAvailable: true),
      processGeneration: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
        .sshProcessLifecycleStore.beginGeneration(for: "ssh").generation,
      launchIdentity: identity, connection: nil,
      generation: SSHCapabilityConnectionGeneration(), sessionID: "fixture")
    XCTAssertEqual(session.approvalAddress, "configured@example.invalid:2222")
  }

  func testCapturedSessionSurvivesFocusAndRejectsConnectionReplacementAndClose() throws {
    let registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter())
    let pane: PaneContentID = "upload-session"
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(
      .execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    defer { connection.close() }
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation,
      channel: SSHRemoteCWDChannel(),
      launchIdentity: .testProfile(address: "example.invalid", username: "builder", port: 2222),
      capabilityEnvironment: [:], ownedConnection: connection)
    XCTAssertEqual(registry.uploadSessionOptions().first?.helperAvailable, false)
    XCTAssertThrowsError(try registry.captureUploadSession(pane)) { error in
      XCTAssertEqual(error as? SSHFileUploadError, .helperUnavailable)
    }
    let generation = SSHCapabilityConnectionGeneration()
    registry.sshRemoteCapabilityGenerations[pane] = generation
    var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: pane, generation: generation)
    let summary = try SSHRemoteCapabilitySessionSummary(
      protocolCategory: .version1,
      helperVersionCategory: .bundledCompatible, capabilities: [.control, .filesystemTransport])
    let events: [SSHRemoteCapabilityEvent] = [
      .evaluationStarted(paneContentID: pane, generation: generation),
      .probeStarted(paneContentID: pane, generation: generation),
      .bootstrapStarted(paneContentID: pane, generation: generation),
      .helperStartBegan(paneContentID: pane, generation: generation),
      .becameReady(
        paneContentID: pane, generation: generation, sessionID: "captured", summary: summary),
    ]
    for event in events {
      snapshot = try XCTUnwrap(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
    }
    registry.sshRemoteCapabilitySnapshots[pane] = snapshot
    let captured = try registry.captureUploadSession(pane)
    XCTAssertEqual(captured.approvalAddress, "builder@example.invalid:2222")
    registry.focusedPaneContentID = "another-local-pane"
    XCTAssertNoThrow(try registry.validateUploadSession(captured))
    registry.sshRemoteCapabilitySnapshots[pane] = nil
    XCTAssertThrowsError(try registry.captureUploadSession(pane)) { error in
      XCTAssertEqual(error as? SSHFileUploadError, .helperUnavailable)
    }
    XCTAssertThrowsError(try registry.validateUploadSession(captured)) { error in
      XCTAssertEqual(error as? SSHFileUploadError, .helperUnavailable)
    }
    registry.sshRemoteCapabilitySnapshots[pane] = snapshot
    let replacement = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    defer { replacement.close() }
    registry.sshRemoteCWDBindings[pane]?.ownedConnection = replacement
    XCTAssertThrowsError(try registry.validateUploadSession(captured))
    registry.sshRemoteCWDBindings[pane]?.ownedConnection = connection
    connection.close()
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    XCTAssertThrowsError(try registry.validateUploadSession(captured))
    registry.sshProcessLifecycleStore.cancel(paneContentID: pane, generation: process.generation)
    XCTAssertThrowsError(try registry.validateUploadSession(captured))
  }
}
