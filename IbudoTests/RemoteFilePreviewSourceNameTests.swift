import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RemoteFilePreviewSourceNameTests: XCTestCase {
  func testProfileRefreshLeavesPreviewNameFromSessionRow() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try SSHProfile(
      displayName: "lasyl-book", address: "192.0.2.10", createdAt: .distantPast,
      updatedAt: .distantPast)
    try SSHProfileStore(database: database).insert(profile: profile)
    let profiles = SSHProfileRuntimeStore(
      loadProfiles: { try SSHProfileStore(database: database).listProfiles() })
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profiles)
    await profiles.waitForAllPendingLoadsForTesting()
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let location = try RemoteFileLocation(
      sourcePaneContentID: "missing-ssh", launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      rootPath: "/documents", path: "/documents/invoice.pdf", sourceName: "Saved name")
    let pane = PaneContentRecord(
      id: original.id, displayIndex: original.displayIndex, kind: .filePreview,
      filePreviewContext: .init(location: .remote(location)), fallbackTitle: "invoice.pdf")
    _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
    await runtime.reconcileFilePreviewRuntimes()
    let model = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: pane.id))
    let requestID = model.currentRequestID
    runtime.refreshSSHProfilePaneProjection()
    let named = try XCTUnwrap(store.selectedTab?.paneContents.first)
    XCTAssertEqual(named.filePreviewContext?.location.remote?.sourceName, "Saved name")
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabTitle(for: named), "invoice.pdf")
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabBadge(for: named), "Saved name")
    XCTAssertEqual(model.context.location.remote?.sourceName, "Saved name")
    XCTAssertEqual(model.currentRequestID, requestID)
    XCTAssertEqual(model.context.location, .remote(location))
    let adapter = FilePreviewRuntimePaneStateAdapter(runtimeStore: runtime.filePreviewRuntimeStore)
    XCTAssertEqual(
      adapter.failureMessage(for: .remoteUnavailable, location: model.context.location),
      "This file was opened from Saved name. Reconnect its SSH pane, then retry the preview.")
    let updatedAt = store.selectedTab?.updatedAt
    runtime.refreshSSHProfilePaneProjection()
    XCTAssertEqual(store.selectedTab?.updatedAt, updatedAt)
  }

  func testProfileRefreshLeavesSSHLabelFromSessionRow() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profile = try SSHProfile(displayName: "My server", address: "192.0.2.10",
      createdAt: .distantPast, updatedAt: .distantPast)
    try SSHProfileStore(database: database).insert(profile: profile)
    let profiles = SSHProfileRuntimeStore(
      loadProfiles: { try SSHProfileStore(database: database).listProfiles() })
    let runtime = try RuntimeLaunchBootstrap.runtime(configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profiles)
    await profiles.waitForAllPendingLoadsForTesting()
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let pane = PaneContentRecord(id: original.id, displayIndex: original.displayIndex, kind: .sshTerminal,
      sshTerminalContext: .init(launchIdentity: identity, resolvedDisplayLabel: "Saved label"), titleOverride: "My shell", fallbackTitle: "shell")
    _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
    runtime.refreshSSHProfilePaneProjection()
    let named = try XCTUnwrap(store.selectedTab?.paneContents.first)
    XCTAssertEqual(named.sshTerminalContext?.resolvedDisplayLabel, "Saved label")
    XCTAssertEqual(named.sshTerminalContext?.launchIdentity, identity)
    XCTAssertEqual(named.effectiveTitle, "My shell")
    let restored = try JSONDecoder().decode(SSHTerminalPaneContext.self,
      from: JSONEncoder().encode(try XCTUnwrap(named.sshTerminalContext)))
    XCTAssertEqual(restored.resolvedDisplayLabel, "Saved label")
    // The badge prefers the reloaded profile name, so a refresh draws the SSH pane again.
    var redrawn: [PaneContentID] = []
    SSHProfilePaneNames.refresh(in: runtime.workspaceStore) { _, pane in redrawn.append(pane.id) }
    XCTAssertEqual(redrawn, [pane.id])
    let updatedAt = store.selectedTab?.updatedAt
    runtime.refreshSSHProfilePaneProjection()
    XCTAssertEqual(store.selectedTab?.updatedAt, updatedAt)
  }

  func testResolveUsesCurrentProfileNameAndKeepsCapturedNameWhenMissing() throws {
    let profile = try SSHProfile(
      displayName: "old-name", address: "192.0.2.10", createdAt: .distantPast,
      updatedAt: .distantPast)
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      rootPath: "/documents", path: "/documents/invoice.pdf", sourceName: profile.displayName)
    let renamed = try SSHProfile(
      id: profile.id, profileRevision: 2, displayName: "lasyl-book", address: profile.address,
      createdAt: profile.createdAt, updatedAt: Date())
    let named = SSHProfilePaneNames.resolve(location) { id in
      XCTAssertEqual(id, profile.id)
      return .valid(renamed)
    }
    XCTAssertEqual(named.sourceLabel, "lasyl-book")
    XCTAssertEqual(named.launchIdentity, location.launchIdentity)
    XCTAssertEqual(named, location)
    XCTAssertEqual(
      SSHProfilePaneNames.resolve(named) { _ in nil }.sourceLabel, "lasyl-book")
    let restored = try JSONDecoder().decode(
      RemoteFileLocation.self, from: JSONEncoder().encode(named))
    XCTAssertEqual(restored.sourceLabel, "lasyl-book")
  }
}
