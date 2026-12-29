import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

/// IBD-683: a workspace switch hides an SSH viewer like a terminal pane instead of destroying it.
@MainActor
extension ForwardedPaneOwnershipTests {
  private static let sshWorkspace = WorkspaceID("ssh-workspace")
  private static let sshPane = PaneContentID("pane-ssh")

  private func startSSHWorkspaceStream() async throws -> (ViewerStream, ServerSSHConnectionResource) {
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let owner = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let resource = OwnerPaneService.persistedResource(owner: owner)
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), serverResource: resource)
    let rows = try SessionRestoreFixture.rows(
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(id: .init("base"), isDefault: true),
        SessionRestoreFixture.workspaceRow(
          id: Self.sshWorkspace, position: 2, selectedTabID: "tab-ssh"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "tab-base", focusedPaneID: "pane-base"),
        SessionRestoreFixture.tabPayload(id: "tab-ssh", focusedPaneID: Self.sshPane),
      ],
      tabWorkspaceIDs: [.init("base"), Self.sshWorkspace],
      panes: [
        SessionRestoreFixture.panePayload(id: "pane-base", tabID: "tab-base"),
        SessionRestoreFixture.panePayload(
          id: Self.sshPane, tabID: "tab-ssh", kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: context),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-base", paneIDs: ["pane-base"], slotIDs: ["slot-base"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-ssh", paneIDs: [Self.sshPane], slotIDs: ["slot-ssh"]),
      ])
    return (try await startViewerStream(rows: rows, readyHelper: true), resource)
  }

  private func select(_ workspace: WorkspaceID, on graph: ForwardedWorkspaceGraph) {
    XCTAssertSuccess(
      graph.dispatch(ActionRequest(
        id: "workspace.select", payload: ["workspace_id": .string(workspace.rawValue)])))
  }

  func testSwitchingWorkspacesKeepsTheSSHViewerWithoutAFreshPrepare() async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    let listings = await stream.owner.methods.filter { $0 == "ssh.connections.list" }.count

    select("base", on: graph)
    select(Self.sshWorkspace, on: graph)
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(registry.managedSSHResource(for: Self.sshPane), resource)
    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [])
    let after = await stream.owner.methods.filter { $0 == "ssh.connections.list" }.count
    XCTAssertEqual(after, listings, "the switch restarted the SSH observation")
  }

  func testDeletingTheWorkspaceStillDestroysItsHiddenSSHViewer() async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    select("base", on: graph)

    XCTAssertTrue(stream.peer.removeSessionWorkspace(Self.sshWorkspace))
    try await stream.sendPeerChange()

    XCTAssertNil(registry.managedSSHResource(for: Self.sshPane))
    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [Self.sshPane])
  }

  func testHidingTheGraphStillDestroysSSHViewersOfEveryWorkspace() async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    select("base", on: graph)

    graph.isDisplayed = false

    XCTAssertNil(registry.managedSSHResource(for: Self.sshPane))
    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [Self.sshPane])
  }

  func testHidingTheGraphKeepsTheSSHViewerOfThePopupPane() async throws {
    try await assertHidingKeepsTheViewer {
      $0.popup.paneIDs = $1.map { [$0] } ?? []
    }
  }

  func testHidingTheGraphKeepsTheSSHViewerOfTheFloatingPane() async throws {
    try await assertHidingKeepsTheViewer { $0.floatingPaneID = $1 }
  }

  private func assertHidingKeepsTheViewer(
    ofPaneMarkedBy mark: (TerminalRuntimeRegistry, PaneContentID?) -> Void
  ) async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    select("base", on: graph)
    mark(registry, Self.sshPane)

    graph.isDisplayed = false

    XCTAssertEqual(registry.managedSSHResource(for: Self.sshPane), resource)
    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [])
    mark(registry, nil)
    graph.refreshManagedSSHViewers()
    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [Self.sshPane])
  }

  func testAReconnectTakesUpThePopupPaneOfAnotherWorkspace() async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    select("base", on: graph)
    registry.popup.paneIDs = [Self.sshPane]
    let layout = SessionPersistenceTransport.Reply.layout(
      "again", ServerSessionSnapshot(rows: stream.rows))

    graph.suspend()
    try graph.resume(JSONDecoder().decode(ServerSessionService.ReadResult.self, from: layout.encoded()))
    await stream.owner.publishSSH(state: "failed", milestones: [])

    try await eventually {
      stream.tab("tab-ssh")?.paneContents.first?.sshTerminalContext?.startupProgress?.canReconnect
        == true
    }
  }

  /// A failed surface drops its managed binding but keeps its entry; hiding must still destroy it,
  /// or the next show would reuse the dead viewer instead of preparing a fresh one.
  func testHidingTheGraphDestroysAFailedSSHViewer() async throws {
    let (stream, resource) = try await startSSHWorkspaceStream()
    let graph = stream.graph
    defer { graph.retire() }
    let registry = graph.terminalRuntimeRegistry
    select(Self.sshWorkspace, on: graph)
    await stream.owner.publishSSH(state: "connected", milestones: [])
    try await eventually { registry.managedSSHResource(for: Self.sshPane) == resource }
    registry.surfaceLifecycleChanged(
      Self.sshPane, state: .failed, failureCode: .terminalSurfaceCreationFailed)
    XCTAssertNil(registry.managedSSHResource(for: Self.sshPane))
    select("base", on: graph)

    graph.isDisplayed = false

    XCTAssertEqual(stream.adapter.destroyedPaneContentIDs, [Self.sshPane])
  }
}
