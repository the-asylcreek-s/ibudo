import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

extension LiveSessionLayoutTests {
  func testServerMetadataReachesBothAppsWithoutLayoutWriteBack() async throws {
    let rows = try liveLayoutRows()
    let snapshot = ServerSessionSnapshot(rows: rows)
    let transport = SessionPersistenceTransport(
      replies: [], sharedLayout: .layout("initial", snapshot, resetCounter: 0))
    let ownerAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let viewerAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let owner = try await Fixture(forwarded: false, adapter: ownerAdapter, sharedTransport: transport)
    let viewer = try await Fixture(forwarded: true, adapter: viewerAdapter, sharedTransport: transport)
    try await eventually { owner.sources.count == 1 && viewer.sources.count == 1 }
    XCTAssertNotEqual(viewer.store.selectedWorkspaceID, "feature")
    for adapter in [ownerAdapter, viewerAdapter] {
      adapter.emitMetadata("pane-feature", .workingDirectory("file://host/viewer-only"))
      adapter.emitMetadata("pane-feature", .title("Viewer-only title"))
    }

    let cwd = "/owner/project#work?draft"
    let metadata: [String: ServerSessionService.TerminalMetadata] = [
      "pane-feature": try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self,
        from: JSONSerialization.data(withJSONObject: ["cwd": cwd, "title": "Editor"])),
    ]
    for app in [owner, viewer] {
      app.sources.continuations[0].yield(.metadata(metadata))
    }
    func context(_ app: Fixture) -> TerminalPaneContext? {
      app.store.workspace(containingPaneContentID: "pane-feature")?.tabStore.tabs
        .flatMap(\.paneContents).first { $0.id == "pane-feature" }?.terminalContext
    }
    try await eventually {
      [owner, viewer].allSatisfy {
        context($0)?.reportedCWD == cwd && context($0)?.titleMetadata.programTitle == "Editor"
      }
    }
    let writes = await transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.count, 0)

    let renamed = try SessionRestoreFixture.settingPaneTitle("Owner rename", paneID: "pane-feature", in: rows)
    for app in [owner, viewer] {
      app.sendSnapshot(renamed, sequence: 1, revision: "renamed")
    }
    try await eventually {
      [owner, viewer].allSatisfy {
        $0.store.sessionPanes().first { $0.content.id == "pane-feature" }?
          .content.titleOverride == "Owner rename"
      }
    }
    let writesAfterTitle = await transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writesAfterTitle.isEmpty)
    XCTAssertEqual(context(owner)?.reportedCWD, cwd)
    XCTAssertEqual(context(viewer)?.reportedCWD, cwd)
    try await owner.stop()
    try await viewer.stop()
  }

  func testServerTitleIsSavedAsThisMacsRestoreHint() async throws {
    let scheduler = TestSessionPersistenceScheduler()
    let owner = try await Fixture(forwarded: false, localScheduler: scheduler)
    try await eventually { owner.sources.count == 1 }
    scheduler.runScheduled()

    owner.sources.continuations[0].yield(.metadata([
      "pane-feature": try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self, from: Data(#"{"title":"Editor"}"#.utf8))
    ]))
    try await eventually {
      owner.store.workspace(containingPaneContentID: "pane-feature")?.tabStore.tabs
        .flatMap(\.paneContents).first { $0.id == "pane-feature" }?
        .terminalContext?.titleMetadata.programTitle == "Editor"
    }
    scheduler.runScheduled()

    let key = owner.transport.identity.serverID.utf8.map { String(format: "%02x", $0) }.joined()
    let saved = try JSONDecoder().decode(
      SessionViewState.self,
      from: Data(contentsOf: owner.root.appendingPathComponent("session-view-state/\(key).json")))
    XCTAssertEqual(saved.tabs["tab-feature"]?.lastProgramTitle, "Editor")
    try await owner.stop()
  }

  func testPassiveInstallSchedulesOnlyAViewStateSave() async throws {
    let scheduler = TestSessionPersistenceScheduler()
    let fixture = try await Fixture(forwarded: false, localScheduler: scheduler)
    try await eventually { fixture.sources.count == 1 }
    let scheduledBefore = scheduler.scheduleInvocationCount
    let renamed = try renamedLayout(fixture.rows, "Peer rename")
    fixture.sendSnapshot(renamed.storageRows, sequence: 1, revision: "peer")
    try await eventually { fixture.store.workspaces.last?.name == "Peer rename" }
    XCTAssertFalse(fixture.coordinator.hasPendingDebouncedWrite)
    XCTAssertEqual(scheduler.scheduleInvocationCount, scheduledBefore + 1)
    scheduler.runScheduled()
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writes.isEmpty)
  }
}
