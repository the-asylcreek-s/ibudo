import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testContextCurrentReportsAddressedSSHRemoteContextWithoutLocalCWD() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.replacePane(
      id: "pane-two-b-1",
      in: "tab-two-b",
      with: PaneContentRecord(
        id: "pane-two-b-1",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
          reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
        ),
        fallbackTitle: "ssh prod"
      )
    )
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_kind"], .string("sshTerminal"))
    XCTAssertEqual(resolved["cwd_source"], .string("ssh_remote"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(false))
    XCTAssertEqual(resolved["has_remote_cwd"], .bool(true))
    XCTAssertEqual(resolved["provider_statuses"]?.arrayValue?.count, 5)
  }

  func testProviderMutationMakesFreshnessAddressStale() throws {
    let fixture = LocalControlEndpointFixture()
    let address = fixture.address(
      workspace: "workspace:base",
      workspaceTab: "tab:tab-one-a",
      pane: "pane:pane-one-a-1",
      originWorkspace: "workspace:base",
      originWorkspaceTab: "tab:tab-one-a",
      originPane: "pane:pane-one-a-1",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration
    )
    fixture.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(status: .available, socketPath: "/tmp/tmux-test"),
      for: "pane-one-a-1"
    )

    let result = fixture.bridge().normalizedAction(
      requestID: "stale-provider-context",
      address: address,
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testTracesRecordBoundedFieldsAndOmitPayloadContent() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "action.run",
          "action_id": "pane.rename",
          "payload": ["title": "secret terminal buffer content"],
        ],
        requestID: "trace-request"
      )
    )

    XCTAssertTrue(response.ok)
    let line = try XCTUnwrap(fixture.traceLines.lines.last)
    XCTAssertFalse(line.contains("secret terminal buffer content"))
  }

}
