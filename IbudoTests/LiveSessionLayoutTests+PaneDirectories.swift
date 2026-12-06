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
    XCTAssertNotEqual(viewer.store.selectedWorkspaceID, "feature")
    for adapter in [ownerAdapter, viewerAdapter] {
      adapter.emitMetadata("pane-feature", .workingDirectory("file://host/viewer-only"))
      adapter.emitMetadata("pane-feature", .title("Viewer-only title"))
    }

    let cwd = "/owner/project#work?draft"
    await transport.publishLayout(.layout(
      "initial", snapshot, resetCounter: 0,
      terminalMetadata: ["pane-feature": ["cwd": cwd, "title": "Editor"]]))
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
    await transport.publishLayout(.layout("renamed", .init(rows: renamed), resetCounter: 0))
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
    let snapshot = ServerSessionSnapshot(rows: try liveLayoutRows())
    let transport = SessionPersistenceTransport(
      replies: [], sharedLayout: .layout("initial", snapshot, resetCounter: 0))
    let owner = try await Fixture(forwarded: false, localScheduler: scheduler, sharedTransport: transport)
    scheduler.runScheduled()

    await transport.publishLayout(.layout(
      "initial", snapshot, resetCounter: 0, terminalMetadata: ["pane-feature": ["title": "Editor"]]))
    try await eventually {
      owner.store.workspace(containingPaneContentID: "pane-feature")?.tabStore.tabs
        .flatMap(\.paneContents).first { $0.id == "pane-feature" }?
        .terminalContext?.titleMetadata.programTitle == "Editor"
    }
    scheduler.runScheduled()

    let key = transport.identity.serverID.utf8.map { String(format: "%02x", $0) }.joined()
    let saved = try JSONDecoder().decode(
      SessionViewState.self,
      from: Data(contentsOf: owner.root.appendingPathComponent("session-view-state/\(key).json")))
    XCTAssertEqual(saved.tabs["tab-feature"]?.lastProgramTitle, "Editor")
    try await owner.stop()
  }

  func testPassiveInstallSchedulesOnlyAViewStateSave() async throws {
    let scheduler = TestSessionPersistenceScheduler()
    let fixture = try await Fixture(forwarded: false, localScheduler: scheduler)
    try await fixture.waitForWaits([1])
    let scheduledBefore = scheduler.scheduleInvocationCount
    try await fixture.publish("Peer rename", revision: "peer")
    try await fixture.waitForWaits([1, 2])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer rename")
    XCTAssertFalse(fixture.coordinator.hasPendingDebouncedWrite)
    XCTAssertEqual(scheduler.scheduleInvocationCount, scheduledBefore + 1)
    scheduler.runScheduled()
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writes.isEmpty)
  }
}
