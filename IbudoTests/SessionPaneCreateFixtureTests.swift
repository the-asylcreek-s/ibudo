import Foundation
import IbudoCore
import IbudoStorage
import XCTest

/// Decodes the pane rows the server's `pane.create` writes with the app's restore decoder. The
/// rows come from TerminalServer/testdata/panes, exported by
/// TestSessionPaneCreateExportFixtures with `IBUDO_PANE_FIXTURE_DIR`.
@MainActor
final class SessionPaneCreateFixtureTests: XCTestCase {
  private struct FixtureRow: Decodable {
    let id: String
    let workspaceTabID: String
    let position: Int
    let kind: String
    let payload: String
  }

  func testCreatedTerminalRestoresWithItsRequestedDirectory() throws {
    let pane = try decodedPane("terminal-split")

    XCTAssertEqual(pane.kind, .terminal)
    XCTAssertEqual(pane.id, "7B5C1E2A-0000-4000-8000-000000000001")
    XCTAssertEqual(pane.position, 1)
    XCTAssertEqual(pane.payload.generatedTitle, "Terminal 4")
    XCTAssertNil(pane.payload.titleOverride)
    XCTAssertEqual(pane.payload.createdAt, Date(timeIntervalSince1970: 0))
    guard case .terminal(let context?) = pane.context else {
      return XCTFail("expected a terminal context")
    }
    XCTAssertEqual(context.requestedCWD, "/work/p1")
    XCTAssertEqual(context.startupIntent, .localShell)
    XCTAssertEqual(context.shellIntegrationStatus, .requested)
    XCTAssertTrue(context.environmentOverrides.isEmpty)
  }

  func testCreatedLocalPreviewRestoresWithItsFile() throws {
    let pane = try decodedPane("preview-local")

    XCTAssertEqual(pane.kind, .filePreview)
    XCTAssertEqual(pane.id, "7B5C1E2A-0000-4000-8000-000000000002")
    XCTAssertEqual(pane.payload.generatedTitle, "Preview 5")
    guard case .filePreview(let context?) = pane.context else {
      return XCTFail("expected a file preview context")
    }
    XCTAssertEqual(
      context.location,
      .local(try LocalFileLocation(path: "/work/src/main.go", rootPath: "/work")))
    XCTAssertEqual(context.mode, .automatic)
    XCTAssertEqual(context.scroll, FilePreviewScrollPosition())
  }

  func testCreatedRemotePreviewRestoresWithItsSourcePane() throws {
    let pane = try decodedPane("preview-remote")

    XCTAssertEqual(pane.kind, .filePreview)
    XCTAssertEqual(pane.payload.generatedTitle, "Preview 3")
    guard case .filePreview(let context?) = pane.context,
      let remote = context.location.remote
    else {
      return XCTFail("expected a remote file preview context")
    }
    XCTAssertEqual(remote.sourcePaneContentID, "ssh1")
    XCTAssertEqual(remote.rootPath, "/srv/app")
    XCTAssertEqual(remote.path, "/srv/app/main.go")
    XCTAssertEqual(remote.sourceName, "Owner")
    XCTAssertEqual(remote.launchIdentity.address, "owner.example")
    XCTAssertEqual(context.mode, .automatic)
  }

  func testConnectedSSHPaneRestoresWithItsProfileAndConnectionResource() throws {
    let pane = try decodedPane("ssh-profile")

    XCTAssertEqual(pane.kind, .sshTerminal)
    XCTAssertEqual(pane.id, "7B5C1E2A-0000-4000-8000-000000000004")
    XCTAssertEqual(pane.payload.generatedTitle, "ssh owned connection")
    guard case .sshTerminal(let context?) = pane.context else {
      return XCTFail("expected an SSH terminal context")
    }
    guard case .profile(let profileID, let revision, let snapshot) = context.launchIdentity else {
      return XCTFail("expected a profile launch identity")
    }
    XCTAssertEqual(profileID.uuidString, "9AE01BE0-9527-4A9C-A1B1-EA9895319DE3")
    XCTAssertEqual(revision.rawValue, 1)
    XCTAssertEqual(snapshot.address, "example.invalid")
    XCTAssertEqual(context.resolvedDisplayLabel, "owned connection")
    XCTAssertEqual(context.serverResource?.owner, ServerIdentity(serverID: "owner", epoch: "epoch"))
    XCTAssertEqual(
      context.serverResource?.connectionID, "C0000000-0000-4000-8000-000000000002")
    XCTAssertEqual(context.serverResource?.profileID, profileID.uuidString)
  }

  func testSSHConnectionStatesRestoreAsProcessStateAndReconnect() throws {
    let expected: [(name: String, state: ServerSSHConnectionSnapshot.State, process: SSHProcessState, canReconnect: Bool)] = [
      ("ssh-profile-connected", .connected, .running, false),
      ("ssh-profile-failed", .failed, .launchFailed, true),
      ("ssh-profile-lost", .lost, .exited, true),
      ("ssh-profile-reconnected", .accepted, .launching, false),
    ]
    var generations: Set<String> = []
    for fixture in expected {
      guard case .sshTerminal(let context?) = try decodedPane(fixture.name).context else {
        return XCTFail("\(fixture.name): expected an SSH terminal context")
      }
      XCTAssertEqual(context.connection?.state, fixture.state, fixture.name)
      XCTAssertEqual(context.processState, fixture.process, fixture.name)
      XCTAssertEqual(context.canReconnect, fixture.canReconnect, fixture.name)
      generations.insert(try XCTUnwrap(context.serverResource?.generation))
    }
    XCTAssertEqual(generations.count, expected.count, "each attempt has its own generation")
  }

  func testFailedSSHRowCarriesTheClosedErrorAndExitCode() throws {
    guard case .sshTerminal(let context?) = try decodedPane("ssh-profile-failed").context else {
      return XCTFail("expected an SSH terminal context")
    }
    XCTAssertEqual(context.connection, SSHConnectionRowState(state: .failed, exitCode: 255, error: "process_exited"))
  }

  func testCreatedUncommittedDiffRestoresWithItsContext() throws {
    let pane = try decodedPane("diff-uncommitted")

    XCTAssertEqual(pane.kind, .diff)
    XCTAssertEqual(pane.payload.generatedTitle, "Diff 4")
    guard case .diff(let context?) = pane.context else { return XCTFail("expected a diff context") }
    XCTAssertEqual(context.repositoryID, GitRepositoryID(root: "/work"))
    XCTAssertEqual(context.sourceWorkspaceTabID, "t1")
    XCTAssertEqual(context.sourcePaneContentID, "p1")
    XCTAssertEqual(context.capturedSource, .uncommitted)
  }

  func testCreatedStashDiffRestoresWithItsCapturedSource() throws {
    let pane = try decodedPane("diff-stash")

    guard case .diff(let context?) = pane.context else { return XCTFail("expected a diff context") }
    XCTAssertEqual(
      context.capturedSource,
      .stash(ref: "stash@{0}", objectID: try GitObjectID(String(repeating: "ab", count: 20))))
  }

  func testCreatedBrowserRestoresWithItsPageAndProfile() throws {
    let pane = try decodedPane("browser")

    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.id, "7B5C1E2A-0000-4000-8000-000000000005")
    XCTAssertEqual(pane.payload.generatedTitle, "Browser 6")
    guard case .browser(.restored(let context)) = pane.context else {
      return XCTFail("expected a browser context")
    }
    XCTAssertEqual(context.currentURL?.absoluteString, "https://example.com/a?x=1")
    XCTAssertEqual(context.profileID, .default)
  }

  private func decodedPane(_ name: String) throws -> DecodedSessionPane {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("TerminalServer/testdata/panes/\(name).json")
    let row = try JSONDecoder().decode(FixtureRow.self, from: Data(contentsOf: url))
    let tabID = WorkspaceTabID(row.workspaceTabID)
    var rows = try SessionRestoreFixture.rows(
      selectedTabID: tabID,
      tabs: [SessionRestoreFixture.tabPayload(id: tabID)],
      panes: []
    )
    rows.paneTabs = [
      SessionPaneTabRow(
        id: row.id,
        workspaceTabID: row.workspaceTabID,
        position: row.position,
        kind: row.kind,
        payload: row.payload,
        updatedAt: SessionRestoreFixture.now
      )
    ]

    let decoded = SessionRestoreRowDecoder().decodeRows(rows)

    XCTAssertTrue(decoded.warnings.isEmpty, "\(decoded.warnings)")
    XCTAssertEqual(decoded.panes.count, 1)
    return try XCTUnwrap(decoded.panes.first)
  }
}
