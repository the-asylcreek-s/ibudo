import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

extension LiveSessionLayoutTests {
  func testForwardedDirectoryReportSavesToOwnerLayout() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(forwarded: true, adapter: adapter)
    addTeardownBlock { @MainActor in try await fixture.stop() }
    let directory = "/remote-only/project#work?draft"
    await fixture.transport.enqueueReply(.mutation("directory-saved"))

    adapter.emitMetadata("pane-feature", .workingDirectory("kitty-shell-cwd://host\(directory)"))
    adapter.emitMetadata("pane-feature", .workingDirectory("file://another-host/untrusted"))

    XCTAssertEqual(try fixture.reportedDirectory(), directory)
    try await eventually { fixture.writer.revision == "directory-saved" }
    let submissions = await fixture.transport.submissions
    let saved = try XCTUnwrap(submissions.first { $0.method == "replace" }?.snapshot)
    XCTAssertEqual(try savedDirectory(in: saved), directory)
  }

  func testUnattachedPaneKeepsPeerDirectoryOnNextRename() async throws {
    let a = try await Fixture(forwarded: false)
    let b = try await Fixture(forwarded: true)
    XCTAssertNotEqual(b.store.selectedWorkspaceID, "feature")
    XCTAssertTrue(try a.directoryTabStore().recordTerminalReportedCWD("/a", for: "pane-feature"))
    let savedByA = try await a.saveDirectoryLayout(revision: "a")
    try await b.observeDirectoryLayout(savedByA, revision: "a", waits: [1, 2])

    _ = b.store.renameWorkspace("feature", name: "B's rename")
    let savedByB = try await b.saveDirectoryLayout(revision: "b")
    XCTAssertEqual(try savedDirectory(in: savedByB), "/a")
    try await a.stop()
    try await b.stop()
  }

  func testUnsavedDirectorySurvivesPassiveInstallAndIsSavedOnNextCapture() async throws {
    let a = try await Fixture(forwarded: false)
    let b = try await Fixture(forwarded: true)
    XCTAssertTrue(try b.directoryTabStore().recordTerminalReportedCWD("/b", for: "pane-feature"))
    _ = a.store.renameWorkspace("feature", name: "A's rename")
    let savedByA = try await a.saveDirectoryLayout(revision: "a")
    try await b.observeDirectoryLayout(savedByA, revision: "a", waits: [1, 2])
    XCTAssertEqual(try b.reportedDirectory(), "/b")

    let savedByB = try await b.saveDirectoryLayout(revision: "b")
    XCTAssertEqual(try savedDirectory(in: savedByB), "/b")
    try await a.observeDirectoryLayout(savedByB, revision: "b", waits: [1, 2])
    XCTAssertEqual(try a.reportedDirectory(), "/b")
    try await a.stop()
    try await b.stop()
  }

  func testDifferentPaneDirectoriesConvergeWithoutFurtherWrites() async throws {
    let a = try await Fixture(forwarded: false)
    let b = try await Fixture(forwarded: true)
    XCTAssertTrue(try a.directoryTabStore().recordTerminalReportedCWD("/a", for: "pane-feature"))
    XCTAssertTrue(try b.directoryTabStore().recordTerminalReportedCWD("/b", for: "pane-feature"))
    let savedByA = try await a.saveDirectoryLayout(revision: "a")
    try await b.observeDirectoryLayout(savedByA, revision: "a", waits: [1, 2])
    _ = b.store.renameWorkspace("feature", name: "B's rename")
    let savedByB = try await b.saveDirectoryLayout(revision: "b")
    try await a.observeDirectoryLayout(savedByB, revision: "b", waits: [1, 2])

    for viewer in [a, b] {
      XCTAssertEqual(try viewer.reportedDirectory(), "/b")
      // Exercise the normal save path after the observers have settled.
      for _ in 0..<2 {
        let saved = await viewer.coordinator.writeNowAndWait(reason: "unchanged_directory")
        XCTAssertTrue(saved)
      }
      let writes = await viewer.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.count, 1)
      try await viewer.stop()
    }
  }

  private func savedDirectory(in snapshot: ServerSessionSnapshot) throws -> String? {
    let pane = try XCTUnwrap(snapshot.paneTabs.first { $0.id == "pane-feature" })
    return try SessionRestoreRowDecoder.makeDecoder()
      .decode(SessionPanePayloadV1.self, from: Data(pane.payload.utf8)).terminalContext?.reportedCWD
  }
}

private extension LiveSessionLayoutTests.Fixture {
  func directoryTabStore() throws -> WorkspaceTabStore {
    try XCTUnwrap(store.workspace(containingPaneContentID: "pane-feature")?.tabStore)
  }

  func reportedDirectory() throws -> String? {
    try directoryTabStore().tabs.flatMap(\.paneContents)
      .first { $0.id == "pane-feature" }?.terminalContext?.reportedCWD
  }

  func saveDirectoryLayout(revision: String) async throws -> ServerSessionSnapshot {
    await transport.enqueueReply(.mutation(revision))
    let saved = await coordinator.writeNowAndWait(reason: "pane_directory")
    XCTAssertTrue(saved)
    XCTAssertEqual(writer.revision, revision)
    let writes = await transport.submissions.filter { $0.method == "replace" }
    return try XCTUnwrap(writes.last?.snapshot)
  }

  func observeDirectoryLayout(
    _ snapshot: ServerSessionSnapshot, revision: String, waits: [UInt64]
  ) async throws {
    try await waitForWaits([1])
    await transport.publishLayout(.layout(revision, snapshot, resetCounter: 0))
    try await waitForWaits(waits)
    XCTAssertEqual(writer.revision, revision)
  }
}
