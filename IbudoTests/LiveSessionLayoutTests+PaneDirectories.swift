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

    viewer.dispatchRename("Viewer rename")
    try await eventually { owner.store.workspaces.last?.name == "Viewer rename" }
    let committed = await transport.submissions.last { $0.method == "replace" }
    let pane = try XCTUnwrap(committed?.snapshot?.paneTabs.first { $0.id == "pane-feature" })
    let payload = try SessionRestoreRowDecoder.makeDecoder()
      .decode(SessionPanePayloadV1.self, from: Data(pane.payload.utf8))
    XCTAssertNil(payload.terminalContext?.reportedCWD)
    XCTAssertNil(payload.terminalContext?.titleMetadata.programTitle)
    XCTAssertEqual(context(owner)?.reportedCWD, cwd)
    XCTAssertEqual(context(viewer)?.reportedCWD, cwd)
    try await owner.stop()
    try await viewer.stop()
  }

  func testPassiveInstallWithoutLocalEditsSchedulesNoWrite() async throws {
    let scheduler = TestSessionPersistenceScheduler()
    let fixture = try await Fixture(forwarded: false, localScheduler: scheduler)
    try await fixture.waitForWaits([1])
    let scheduledBefore = scheduler.scheduleInvocationCount
    try await fixture.publish("Peer rename", revision: "peer")
    try await fixture.waitForWaits([1, 2])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer rename")
    XCTAssertEqual(scheduler.scheduleInvocationCount, scheduledBefore)
    scheduler.runScheduled()
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(writes.isEmpty)
  }
}
