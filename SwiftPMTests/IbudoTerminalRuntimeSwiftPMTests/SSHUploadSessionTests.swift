import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHUploadSessionTests: XCTestCase {
  private static let readyHelper = """
    ,"helper":{"generation":"helper","sessionID":"captured","state":"ready",
    "capabilities":["control","filesystem.transport"]}
    """

  func testUploadOptionsRequireRunningManagedSessionRegardlessOfFocus() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let pane: PaneContentID = "upload-session"
    adapter.prepareResult = .running(pane)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    let request = managedSSHRequest(paneContentID: pane)
    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("starting", for: request)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)

    try registry.applyManagedSSH("connected", for: request)
    registry.focusedPaneContentID = "local-pane"
    XCTAssertEqual(registry.uploadSessionOptions().map(\.paneContentID), [pane])

    let generation = try XCTUnwrap(registry.sshProcessSnapshot(for: pane)).generation
    registry.sshProcessLifecycleStore.cancel(paneContentID: pane, generation: generation)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    registry.destroy(pane)
    let replacement = managedSSHRequest(paneContentID: pane, generation: "generation-2")
    _ = registry.prepareManagedSSHTerminal(replacement)
    try registry.applyManagedSSH("starting", for: replacement)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
  }

  func testApprovalAddressPrefersExplicitProfileOverrides() {
    let identity = SSHPaneLaunchIdentity.testProfile(
      address: "ssh://embedded@example.invalid:2200", username: "configured", port: 2222)
    let session = SSHCapturedUploadSession(
      option: .init(paneContentID: "ssh", profileID: UUID(), label: "SSH", helperAvailable: true),
      processGeneration: SSHProcessGeneration(),
      launchIdentity: identity,
      generation: SSHCapabilityConnectionGeneration(), sessionID: "fixture")
    XCTAssertEqual(session.approvalAddress, "configured@example.invalid:2222")
  }

  func testCapturedSessionSurvivesFocusAndRejectsConnectionCloseAndHelperLoss() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let pane: PaneContentID = "upload-session"
    adapter.prepareResult = .running(pane)
    let request = managedSSHRequest(
      paneContentID: pane,
      launchIdentity: .testProfile(address: "example.invalid", username: "builder", port: 2222))
    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request)
    XCTAssertEqual(registry.uploadSessionOptions().first?.helperAvailable, false)
    XCTAssertThrowsError(try registry.captureUploadSession(pane)) { error in
      XCTAssertEqual(error as? SSHFileUploadError, .helperUnavailable)
    }
    try registry.applyManagedSSH("connected", for: request, helper: Self.readyHelper)
    let snapshot = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: pane))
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
    XCTAssertNoThrow(try registry.validateUploadSession(captured))
    try registry.applyManagedSSH("lost", for: request)
    XCTAssertTrue(registry.uploadSessionOptions().isEmpty)
    XCTAssertThrowsError(try registry.validateUploadSession(captured))
  }
}
