import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
extension TerminalRuntimeBootstrapTests {
  func testStartupProgressBindingRefreshesExistingSurfaceWithoutTerminalMetadata() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingBootstrapTerminalRuntimeAdapter() },
      workspaceProjectionInvalidationObserver: { projection?.refresh() },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let profile = try Self.sshProfile(id: UUID(), revision: 1, address: "example.com")
    guard case .created(let paneID) = runtime.workspaceTabStore.createSSHTerminalPane(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile))
    else { return XCTFail("Expected profile pane") }
    let resource = managedSSHTestResource(for: paneID, profileID: profile.id)
    var pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID })
    pane.sshTerminalContext?.serverResource = resource
    _ = runtime.workspaceTabStore.replacePaneContent(
      paneID, with: pane, in: runtime.workspaceTabStore.selectedTabID)
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry)
    let surface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    let nativePane = try XCTUnwrap(surface.controller.allPaneIds.first)
    let nativeTab = try XCTUnwrap(surface.controller.allTabIds.first {
      surface.renderRequest(for: $0, in: nativePane)?.paneContent.id == paneID
    })
    for _ in 0..<3 {
      let progress = SSHStartupProgress(
        paneContentID: paneID, managed: try managedSSHTestSnapshot("accepted", resource: resource))
      runtime.terminalRuntimeRegistry.sshStartupProgressHandler?(paneID, progress)
      XCTAssertEqual(
        runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }?
          .sshTerminalContext?.startupProgress, progress)
      XCTAssertEqual(
        surface.renderRequest(for: nativeTab, in: nativePane)?.paneContent
          .sshTerminalContext?.startupProgress, progress)
      XCTAssertTrue(projection?.selectedBonsplitSurface() === surface)
    }
  }

  private static func sshProfile(
    id: UUID,
    revision: UInt64,
    address: String
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: "Production",
      address: address,
      username: "deploy",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}
