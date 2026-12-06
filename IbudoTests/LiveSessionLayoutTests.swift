import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class LiveSessionLayoutTests: XCTestCase {
  func testDirectionalPaneMoveRetriesOnPeerRename() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    fixture.dispatch(ActionRequest(id: "pane.move_right", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
    ]))
    try await eventually { fixture.store.workspaces.last?.name == "Peer rename" }
    try await fixture.stop()
    let submissions = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(submissions.compactMap(\.revision), ["initial", "peer"])
    let slots = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab).layoutState.slotRecords
    XCTAssertTrue(slots.contains { Set($0.contentIDs) == ["pane-a", "pane-b"] })
  }

  func testRefusedTabCreationCleansOnlyItsNeverSavedShell() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    var clientTerminations: [PaneContentID] = []
    adapter.onTerminate = { clientTerminations.append($0) }
    let fixture = try await Fixture(forwarded: true, adapter: adapter)
    _ = fixture.store.selectWorkspace("feature")
    var refused: String?
    fixture.coordinator.onLayoutRetryRefused = { refused = $0 }
    var detachedTerminations: [String] = []
    fixture.writer.terminateUncommittedTerminal = { detachedTerminations.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    let peer = try SessionRestoreFixture.validTwoTabRows()
    await fixture.transport.enqueueReply(.layout(
      "peer", ServerSessionSnapshot(rows: peer), resetCounter: 0))
    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let newPane = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab?.paneContents.first)
    try await eventually { refused != nil }
    XCTAssertEqual(detachedTerminations, [newPane.id.rawValue])
    XCTAssertTrue(clientTerminations.isEmpty)
    XCTAssertFalse(fixture.store.workspaces.contains { $0.id == "feature" })
    try await fixture.stop()
  }

  func testCommittedRemovalWithLostSubmitReplyRecoversWithoutTerminatingTwice() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    var clientTerminations: [PaneContentID] = []
    adapter.onTerminate = { clientTerminations.append($0) }
    let fixture = try await Fixture(forwarded: true, adapter: adapter)
    await fixture.transport.enqueueReply(.mutation("committed"))
    await fixture.transport.loseNextReplaceReply()
    fixture.dispatch(ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-a")]))
    try await fixture.stop()
    let submissions = await fixture.transport.submissions
    XCTAssertEqual(submissions.map(\.method), ["read", "replace"])
    XCTAssertEqual(submissions.last?.removedTerminalIDs, ["pane-a", "pane-b"])
    let removals = await fixture.transport.committedTerminalRemovals
    let recovered = await fixture.transport.recoveredReplaces
    XCTAssertEqual(removals, ["pane-a", "pane-b"])
    XCTAssertEqual(recovered, 1)
    XCTAssertTrue(clientTerminations.isEmpty)
  }

  func testPassiveReadReplaysTabQueuedBeforeFirstSubmit() async throws {
    let fixture = try await Fixture(forwarded: false)
    let peer = try renamedLayout(fixture.rows, "Peer edit")
    await fixture.transport.enqueueReply(.layout("peer", peer, resetCounter: 0))
    let service = ServerSessionService(
      client: .init(transport: fixture.transport), identity: fixture.transport.identity)
    let read = try await service.read().value
    await fixture.transport.enqueueReply(.mutation("saved"))
    var terminated: [String] = []
    fixture.writer.terminateUncommittedTerminal = { terminated.append($0) }
    let projection = try XCTUnwrap(fixture.projection)
    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let created = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(created.paneContents.first)
    _ = try await fixture.coordinator.reconcileObservedLayout(
      read, previousRevision: "initial", isCurrent: { true }
    ) { rows in
      _ = try AppShellRestorer.installAuthoritativeLayout(
        rows, in: fixture.store, projection: projection,
        terminalRegistry: fixture.viewer.terminalRuntimeRegistry, defaultTerminalCWD: "/repo",
        isGraphActive: true, savedTerminalDirectories: fixture.coordinator.savedTerminalDirectories)
    }
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["peer"])
    XCTAssertTrue(writes.last?.snapshot?.paneTabs.contains { $0.id == pane.id.rawValue } == true)
    XCTAssertTrue(fixture.store.selectedTabStore.tabs.contains { $0.id == created.id })
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer edit")
    XCTAssertTrue(terminated.isEmpty)
  }

  func testStartupPaneCanBeDisplacedBeforeTheFirstReplace() async throws {
    let rows = try liveLayoutRows()
    let empty = SessionRowSnapshot(
      windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: rows.updatedAt)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(forwarded: false, adapter: adapter, initialRows: empty)
    let startup = try XCTUnwrap(adapter.prepareRequests.first?.paneContentID)
    try await fixture.waitForWaits([1])
    var terminated: [String] = []
    fixture.writer.terminateUncommittedTerminal = { terminated.append($0) }
    await fixture.transport.publishLayout(.layout("peer", .init(rows: rows), resetCounter: 0))
    try await fixture.waitForWaits([1, 2])
    XCTAssertNil(fixture.store.workspace(containingPaneContentID: startup))
    XCTAssertTrue(adapter.destroyedPaneContentIDs.contains(startup))
    let requests = await fixture.transport.submissions
    XCTAssertEqual(requests.map(\.method), ["read", "read"])
    XCTAssertEqual(terminated, [startup.rawValue])
    try await fixture.stop()
  }

  func testRetriedCloseRefusesAddedPaneAndStillSavesQueuedRename() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    var terminated: [PaneContentID] = []
    adapter.onTerminate = { terminated.append($0) }
    let fixture = try await Fixture(forwarded: true, adapter: adapter)
    var refusal: String?
    fixture.coordinator.onLayoutRetryRefused = { refusal = $0 }
    let registry = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
      .terminalRuntimeRegistry
    let peer = try fixture.peerStore()
    guard case .created(let pane) = peer.selectedTabStore.createLocalTerminalPane(in: "tab-a")
    else { return XCTFail("Could not add peer pane") }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()
    fixture.dispatch(ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-a")]))
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { refusal != nil }
    XCTAssertNotNil(refusal)
    XCTAssertNotNil(fixture.store.workspace(containingPaneContentID: pane))
    for restoredPane: PaneContentID in ["pane-a", "pane-b"] {
      XCTAssertTrue(registry.isRunning(restoredPane), "Restored pane \(restoredPane) must reattach")
    }
    XCTAssertTrue(terminated.isEmpty)
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
    XCTAssertEqual(writes.first?.removedTerminalIDs, ["pane-a", "pane-b"])
    XCTAssertEqual(writes.last?.removedTerminalIDs, [])
    XCTAssertEqual(fixture.queuedTitle, "Queued rename")
    try await fixture.stop()
  }

  func testSecondTabCloseConflictReattachesRestoredTerminals() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    var terminated: [PaneContentID] = []
    adapter.onTerminate = { terminated.append($0) }
    let fixture = try await Fixture(forwarded: true, adapter: adapter)
    var refusal: String?
    fixture.coordinator.onLayoutRetryRefused = { refusal = $0 }
    let registry = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
      .terminalRuntimeRegistry
    for revision in ["peer-1", "peer-2"] {
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout(
        revision, try renamedLayout(fixture.rows, revision), resetCounter: 0))
    }
    fixture.dispatch(ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-a")]))
    try await eventually { refusal != nil }
    XCTAssertEqual(refusal, "The layout changed again. Try the edit again.")
    XCTAssertNotNil(fixture.store.workspace(containingTabID: "tab-a"))
    for restoredPane: PaneContentID in ["pane-a", "pane-b"] {
      XCTAssertTrue(registry.isRunning(restoredPane), "Restored pane \(restoredPane) must reattach")
    }
    try await fixture.stop()
    XCTAssertTrue(terminated.isEmpty)
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer-1"])
  }

  func testConfirmedWorkspaceDeletionRetriesOverUnrelatedRename() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-feature"] = .requiresConfirmation(.init(
      id: "close-feature", title: "Close terminal?", message: "A process is running.", destructive: true))
    var rows = try liveLayoutRows()
    let unrelated = try SessionRestoreFixture.rows(
      workspaceRows: [SessionRestoreFixture.workspaceRow(
        id: "unrelated", position: 3, name: "Unrelated", selectedTabID: "tab-unrelated")],
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-unrelated")],
      tabWorkspaceIDs: ["unrelated"],
      panes: [SessionRestoreFixture.panePayload(id: "pane-unrelated", tabID: "tab-unrelated")],
      layouts: [SessionRestoreFixture.layoutPayload(
        tabID: "tab-unrelated", paneIDs: ["pane-unrelated"], slotIDs: ["slot-unrelated"])])
    rows.workspaces += unrelated.workspaces
    rows.workspaceTabs += unrelated.workspaceTabs
    rows.paneTabs += unrelated.paneTabs
    rows.layoutSnapshots += unrelated.layoutSnapshots
    let fixture = try await Fixture(forwarded: true, adapter: adapter, initialRows: rows)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    var refusal: String?
    fixture.coordinator.onLayoutRetryRefused = { refusal = $0 }
    let request = ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("feature")])
    guard case .requiresConfirmation(let prompt) = graph.dispatch(request) else {
      return XCTFail("The running terminal must require confirmation")
    }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(rows, "Peer renamed workspace"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("deleted"))
    XCTAssertEqual(
      graph.dispatch(request, confirmation: .confirmed(prompt.id)),
      .succeeded(.init(actionID: request.id)))
    try await eventually { refusal != nil || fixture.writer.revision == "deleted" }
    try await fixture.stop()
    XCTAssertEqual(fixture.store.workspaces.map(\.id), ["base", "unrelated"])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer renamed workspace")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
    XCTAssertEqual(writes.last?.removedTerminalIDs, ["pane-feature"])
  }

  func testCloseWhileReplaceInFlightTerminatesOnlyThroughTheOwningCommitPath() async throws {
    for creationWasSubmitted in [false, true] {
      let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
      var clientTerminations: [PaneContentID] = []
      adapter.onTerminate = { clientTerminations.append($0) }
      let fixture = try await Fixture(forwarded: true, adapter: adapter)
      var detachedTerminations: [String] = []
      fixture.writer.terminateUncommittedTerminal = { detachedTerminations.append($0) }
      await fixture.transport.pauseNextPage(for: "replace")
      await fixture.transport.enqueueReply(.mutation("first"))
      if creationWasSubmitted {
        fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
      } else {
        fixture.dispatchRename("Unrelated edit")
      }
      try await eventually { await fixture.transport.pausedPageMethod == "replace" }
      if !creationWasSubmitted { fixture.dispatch(ActionRequest(id: "workspace_tab.create")) }
      let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
      let pane = try XCTUnwrap(tab.paneContents.first)
      fixture.dispatch(ActionRequest(id: "workspace_tab.close", payload: [
        "workspace_tab_id": .string(tab.id.rawValue),
      ]))
      XCTAssertTrue(clientTerminations.isEmpty)
      XCTAssertTrue(detachedTerminations.isEmpty)
      await fixture.transport.enqueueReply(.mutation("closed"))
      await fixture.transport.resumePage()
      try await fixture.stop()
      let removals = await fixture.transport.committedTerminalRemovals
      XCTAssertEqual(removals, creationWasSubmitted ? [pane.id.rawValue] : [])
      XCTAssertEqual(detachedTerminations, creationWasSubmitted ? [] : [pane.id.rawValue])
      XCTAssertTrue(clientTerminations.isEmpty)
    }
  }

  func testTwoTabAddsFromSameRevisionKeepBothTabsAndReuseLocalIDs() async throws {
    let fixture = try await Fixture(forwarded: true)
    let peer = try fixture.peerStore()
    guard case .created(let peerTabID) = peer.selectedTabStore.createTab() else {
      return XCTFail("Could not add peer tab")
    }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let own = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    try await eventually {
      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      return writes.count == 2 || !fixture.store.selectedTabStore.tabs.contains { $0.id == own.id }
    }
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    let last = try XCTUnwrap(writes.last?.snapshot).storageRows
    XCTAssertTrue(last.workspaceTabs.contains { $0.id == own.id.rawValue })
    XCTAssertTrue(last.workspaceTabs.contains { $0.id == peerTabID.rawValue })
    XCTAssertTrue(last.paneTabs.contains { $0.id == own.paneContents.first?.id.rawValue })
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
    try await fixture.stop()
  }

  func testReplayedTabCreationKeepsLaterTabSelectionAndFocus() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()
    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let created = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-b")]))
    XCTAssertEqual(graph.actionContext().keyboardOwnerPane?.id, "pane-c")
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" }
    XCTAssertTrue(fixture.store.selectedTabStore.tabs.contains { $0.id == created.id })
    XCTAssertEqual(fixture.store.selectedTabStore.selectedTabID, "tab-b")
    XCTAssertEqual(graph.actionContext().keyboardOwnerPane?.id, "pane-c")
    try await fixture.stop()
  }

  func testRenameRetriesOnceOverPeerReorder() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      var peer = fixture.rows
      peer.workspaceTabs = peer.workspaceTabs.map { row in
        .init(id: row.id, windowID: row.windowID, workspaceID: row.workspaceID,
              position: row.workspaceID == "base" ? 3 - row.position : row.position,
              payload: row.payload, updatedAt: row.updatedAt)
      }
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("peer", .init(rows: peer), resetCounter: 0))
      await fixture.transport.enqueueReply(.mutation("saved"))
      fixture.dispatchRename("My rename")
      try await eventually {
        let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
        return writes.count == 2 || fixture.writer.failed || !fixture.writer.acceptsStructuralActions
      }
      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
      let base = fixture.store.workspaces.first { $0.id == "base" }
      XCTAssertEqual(base?.tabStore.tabs.map(\.id), ["tab-b", "tab-a"])
      XCTAssertEqual(fixture.queuedTitle, "My rename")
      try await fixture.stop()
    }
  }

  func testSecondActionConflictLeavesLatestRowsAndDoesNotRetryAgain() async throws {
    let fixture = try await Fixture(forwarded: false)
    for revision in ["peer-1", "peer-2"] {
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout(
        revision, try renamedLayout(fixture.rows, revision), resetCounter: 0))
    }
    fixture.dispatchRename("My rename")
    try await eventually { fixture.store.workspaces.last?.name == "peer-2" || fixture.writer.failed }
    XCTAssertEqual(fixture.store.workspaces.last?.name, "peer-2")
    XCTAssertFalse(fixture.writer.failed)
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer-1"])
  }

  func testDroppedNativeCreationTerminatesOnlyItsUncommittedShell() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      var terminated: [String] = []
      fixture.writer.terminateUncommittedTerminal = { id in terminated.append(id) }
      let tabs = fixture.store.selectedTabStore
      guard case .created(let tabID) = tabs.createTab() else { return XCTFail("Could not add tab") }
      let pane = try XCTUnwrap(tabs.selectedTab?.paneContents.first)
      let bootstrap = fixture.remote?.graph(for: fixture.transport.identity.serverID)?.terminalBootstrap
        ?? fixture.viewer.terminalRuntimeBootstrap
      bootstrap.prepare(pane, in: tabID)
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout(
        "foreign", try renamedLayout(fixture.rows, "Peer edit"), resetCounter: 0))
      let saved = await fixture.coordinator.writeNowAndWait(reason: "native-split")
      XCTAssertFalse(saved)
      XCTAssertEqual(terminated, [pane.id.rawValue])
      XCTAssertFalse(fixture.store.selectedTabStore.tabs.contains { $0.id == tabID })
      try await fixture.stop()
    }
  }

  func testConflictingAutomaticCaptureIsDroppedAndNextEditSaves() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout(
        "foreign", try renamedLayout(fixture.rows, "Peer's committed edit"), resetCounter: 0))
      _ = fixture.store.renameWorkspace("feature", name: "Dropped capture")
      fixture.coordinator.scheduleDebouncedWrite(reason: "terminal.title", delay: 60)
      fixture.coordinator.flush()
      try await eventually {
        let submissions = await fixture.transport.submissions
        return submissions.count >= 3 || !fixture.writer.acceptsStructuralActions || fixture.writer.failed
      }
      try await eventually {
        fixture.store.workspaces.last?.name == "Peer's committed edit"
          || !fixture.writer.acceptsStructuralActions || fixture.writer.failed
      }
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer's committed edit")
      XCTAssertFalse(fixture.writer.failed)
      _ = fixture.store.renameWorkspace("feature", name: "Next edit")
      await fixture.transport.enqueueReply(.mutation("saved"))
      let saved = await fixture.coordinator.writeNowAndWait(reason: "test-next-edit")
      XCTAssertTrue(saved)
      try await fixture.stop()
      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.compactMap(\.revision), ["initial", "foreign"])
    }
  }

  func testConcurrentHostWaitsCancelIndependentlyAndWakeTogether() async throws {
    let transport = SessionPersistenceTransport(replies: [])
    let client = ServerServiceClient(transport: transport)
    let cursor = ServerChangeCursor(identity: transport.identity, revision: 1)
    let cancelled = expectation(description: "Cancelled wait ended")
    let woke = expectation(description: "Both remaining waits saw the commit")
    woke.expectedFulfillmentCount = 2
    let cancelledWait = Task {
      do {
        _ = try await client.waitForChanges(after: cursor)
        XCTFail("Cancelled wait returned a cursor")
      } catch is CancellationError {
      } catch {
        XCTFail("Unexpected cancellation error: \(error)")
      }
      cancelled.fulfill()
    }
    for _ in 0..<2 {
      Task {
        do {
          let next = try await client.waitForChanges(after: cursor)
          XCTAssertEqual(next.revision, 2)
        } catch {
          XCTFail("A separate wait failed: \(error)")
        }
        woke.fulfill()
      }
    }
    try await eventually { await transport.waits.count == 3 }
    cancelledWait.cancel()
    await fulfillment(of: [cancelled], timeout: 5)
    await transport.publishLayout(.mutation("commit"))
    await fulfillment(of: [woke], timeout: 5)
  }

  func testResetSupersedesConflictingWriteAndResumesObservation() async throws {
    let fixture = try await Fixture(forwarded: false)
    try await fixture.waitForWaits([1])
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.enqueueReply(.conflict)
    fixture.dispatchRename("Conflicting edit")
    try await eventually { await fixture.transport.submissions.last?.method == "replace" }

    var resetDiscardedPendingCapture = false
    XCTAssertTrue(fixture.writer.enqueue(fixture.rows) { result in
      if case .failure(let error) = result, error is CancellationError {
        resetDiscardedPendingCapture = true
      }
    })
    let empty = SessionRowSnapshot(
      windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: fixture.rows.updatedAt)
    await fixture.transport.enqueueReply(.layout("peer", .init(rows: fixture.rows), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("reset"))
    let reset = Task { try await fixture.coordinator.resetServerSessionRestore() }
    try await eventually { resetDiscardedPendingCapture }
    await fixture.transport.enqueueReply(.layout("reset", .init(rows: empty), resetCounter: 1))
    await fixture.transport.resumeFirstSubmit()
    try await reset.value

    XCTAssertFalse(fixture.writer.failed)
    guard !fixture.writer.failed else { return }
    try await fixture.waitForWaits([1, 1])
    await fixture.transport.enqueueReply(.mutation("saved"))
    fixture.dispatchRename("Edit after reset")
    try await eventually { fixture.writer.revision == "saved" }
    await fixture.transport.publishLayout(.layout(
      "later", try renamedLayout(fixture.rows, "Peer after reset"), resetCounter: 1))
    try await eventually { fixture.store.workspaces.last?.name == "Peer after reset" }
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "reset"])
  }

  func testExplicitResetRemainsWritableWhenCommitWakesObserverBeforeReceipt() async throws {
    let fixture = try await Fixture(forwarded: false)
    try await fixture.waitForWaits([1])
    await fixture.transport.enqueueReply(
      .layout("initial", ServerSessionSnapshot(rows: fixture.rows), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("reset"))
    await fixture.transport.pauseNextPage(for: "reset")
    let reset = Task { try await fixture.coordinator.resetServerSessionRestore() }
    try await eventually { await fixture.transport.pausedPageMethod == "reset" }

    let empty = SessionRowSnapshot(
      windows: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [],
      updatedAt: fixture.rows.updatedAt)
    await fixture.transport.publishLayout(
      .layout("reset", ServerSessionSnapshot(rows: empty), resetCounter: 1))
    try await eventually {
      if fixture.writer.failed { return true }
      return await fixture.transport.didCancelWait
    }
    await fixture.transport.resumePage()
    try await reset.value

    XCTAssertFalse(fixture.writer.failed)
    try await fixture.waitForWaits([1, 2])
    let request = ActionRequest(id: "pane.rename", payload: [
      "workspace_tab_id": .string("tab-b"), "pane_id": .string("pane-c"),
      "title": .string("Edit after reset"),
    ])
    await fixture.transport.enqueueReply(.mutation("edited"))
    let result = fixture.viewer.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
      request
    ) {
      fixture.viewer.actionDispatcher.dispatch(request, context: fixture.viewer.currentActionContext())
    }
    fixture.viewer.postDispatchObserver?(request, result)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    try await eventually { await fixture.transport.submissions.last?.method == "replace" }
    await fixture.transport.publishLayout(.layout(
      "later", try renamedLayout(fixture.rows, "Peer after reset"), resetCounter: 1))
    try await eventually { fixture.store.workspaces.last?.name == "Peer after reset" }
    try await fixture.stop()
    let writes = await fixture.transport.submissions.filter { $0.method != "read" }
    XCTAssertEqual(writes.map(\.method), ["reset", "replace"])
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "reset"])
  }

  func testQuitWaitsForCaptureQueuedWhileObserverSettles() async throws {
    let fixture = try await Fixture(forwarded: true)
    let first = try renamedLayout(fixture.rows, "First edit")
    let service = ServerSessionService(
      client: .init(transport: fixture.transport), identity: fixture.transport.identity)
    await fixture.transport.enqueueReply(.layout("first", first, resetCounter: 0))
    let read = try await service.read().value
    await fixture.transport.pauseNextPage(for: "replace")
    await fixture.transport.enqueueReply(.mutation("first"))
    await fixture.transport.enqueueReply(.mutation("last"))

    let quitFinished = expectation(description: "Quit finished and retired the forwarded graph")
    XCTAssertTrue(fixture.writer.enqueue(first.storageRows) { result in
      if case .failure(let error) = result { XCTFail("First write failed: \(error)") }
      // Queue quit from the receipt callback, before the observer can resume from worker.value.
      Task(priority: .high) {
        do { try await fixture.stop() }
        catch { XCTFail("Quit failed: \(error)") }
        quitFinished.fulfill()
      }
    })
    try await eventually { await fixture.transport.pausedPageMethod == "replace" }

    let settleStarted = expectation(description: "Observation entered reconciliation")
    let settling = Task {
      settleStarted.fulfill()
      return try await fixture.writer.reconcileObservedLayout(
        read, previousRevision: "initial", isCurrent: { true },
        install: { _ in XCTFail("Own write should never be installed") })
    }
    await fulfillment(of: [settleStarted], timeout: 5)
    _ = fixture.store.renameWorkspace("feature", name: "Last edit")
    fixture.coordinator.flushForAppTermination()
    await fixture.transport.resumePage()
    await fulfillment(of: [quitFinished], timeout: 5)
    _ = await settling.result

    let replaces = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(replaces.map(\.revision), ["initial", "first"])
    let lastRows = try XCTUnwrap(replaces.last?.snapshot).storageRows
    XCTAssertTrue(lastRows.workspaces.last?.payload.contains("Last edit") == true)
  }

  func testOwnSaveWakesObserverWithoutInstallingOverNewerViewerEdit() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      await fixture.transport.pauseNextReadPage()
      await fixture.transport.wakeAfterNextWrite()
      await fixture.transport.enqueueReply(.mutation("mine"))
      _ = fixture.store.renameWorkspace("feature", name: "My saved edit")
      let saved = await fixture.coordinator.writeNowAndWait(reason: "test_edit")
      XCTAssertTrue(saved)
      try await eventually { await fixture.transport.readPagePaused }
      _ = fixture.store.renameWorkspace("feature", name: "My next edit")
      await fixture.transport.resumeReadPage()
      try await fixture.waitForWaits([1, 2])
      XCTAssertEqual(fixture.store.workspaces.last?.name, "My next edit")
      try await fixture.stop()
      let submissions = await fixture.transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "replace", "read"])
      XCTAssertEqual(submissions.compactMap(\.revision), ["initial"])
    }
  }

  func testTimeoutAndTwoForeignCommitsKeepSelectionAndDropOldCapture() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      let workspaceID = fixture.store.selectedWorkspaceID
      let tabs = fixture.store.selectedTabStore
      _ = tabs.selectTab("tab-a")
      _ = tabs.selectPaneContent("pane-b", in: "tab-a")
      try await fixture.waitForWaits([1])
      await fixture.transport.finishWait()
      try await fixture.waitForWaits([1, 1])
      let domains = await fixture.transport.waitDomains
      XCTAssertEqual(domains, [["session"], ["session"]])
      let before = await fixture.transport.submissions
      XCTAssertEqual(before.map(\.method), ["read"])

      _ = fixture.store.renameWorkspace("feature", name: "Stale pending capture")
      fixture.coordinator.scheduleDebouncedWrite(reason: "old_geometry", delay: 60)
      await fixture.transport.pauseNextReadPage()
      try await fixture.publish("First host edit", revision: "first")
      try await eventually { await fixture.transport.readPagePaused }
      try await fixture.publish("Second host edit", revision: "second")
      await fixture.transport.resumeReadPage()
      // The first read page envelope already reports cursor 3. Its receipt still belongs to 2.
      try await fixture.waitForWaits([1, 1, 2, 3])
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Second host edit")
      XCTAssertEqual(fixture.store.selectedWorkspaceID, workspaceID)
      XCTAssertTrue(fixture.store.selectedTabStore === tabs)
      XCTAssertEqual(tabs.selectedTabID, "tab-a")
      XCTAssertEqual(tabs.selectedTab?.focusState.selectedPaneContentID, "pane-b")

      fixture.coordinator.flush(reason: "test_stale_capture")
      try await fixture.stop()
      let submissions = await fixture.transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "read", "read"])
      XCTAssertEqual(submissions.compactMap(\.includeLineage), [true, true, true])
      if forwarded {
        XCTAssertTrue(try SessionStore(database: fixture.viewer.database).currentSessionRows().windows.isEmpty)
      }
    }
  }

  func testRetiredGraphIgnoresReadAlreadyInFlight() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      await fixture.transport.pauseNextReadPage()
      try await fixture.publish("Late reply", revision: "late")
      try await eventually { await fixture.transport.readPagePaused }
      try fixture.retireRemoteGraph()
      try await fixture.stop()
      await fixture.transport.resumeReadPage()
      try await eventually { await !fixture.transport.readPagePaused }
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
      let waits = await fixture.transport.waits
      XCTAssertEqual(waits, [1])
    }
  }

  func testEndpointReplacementRejectsReadFromPreviousConnection() async throws {
    let fixture = try await Fixture(forwarded: true)
    try await fixture.waitForWaits([1])
    await fixture.transport.pauseNextReadPage()
    try await fixture.publish("Old endpoint reply", revision: "old-connection")
    try await eventually { await fixture.transport.readPagePaused }
    try await fixture.publish("New endpoint layout", revision: "new-connection")
    try fixture.replaceRemoteEndpoint()
    try await fixture.waitForWaits([1, 3])
    await fixture.transport.resumeReadPage()
    try await eventually { await !fixture.transport.readPagePaused }
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
    XCTAssertEqual(fixture.remote?.graph(for: fixture.transport.identity.serverID)?
      .workspaceStore.workspaces.last?.name, "New endpoint layout")
    try await fixture.stop()
  }

  func testChangedLocalEpochRejectsPagedReadAndStopsWriter() async throws {
    let fixture = try await Fixture(forwarded: false)
    try await fixture.waitForWaits([1])
    await fixture.transport.pauseNextReadPage()
    try await fixture.publish("Previous epoch reply", revision: "old-epoch")
    try await eventually { await fixture.transport.readPagePaused }
    await fixture.transport.replaceEpoch()
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.failed }
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
    try await fixture.stop()
  }

  func testLineageChangeStopsLocalWriterAndReloadsForwardedGraph() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      let afterReset = try renamedLayout(fixture.rows, "After reset")
      let reset = SessionPersistenceTransport.Reply.layout("reset", afterReset, resetCounter: 1)
      if forwarded {
        await fixture.transport.enqueueReply(reset)
      }
      await fixture.transport.publishLayout(reset)
      if forwarded {
        try await eventually {
          fixture.remote?.graph(for: fixture.transport.identity.serverID)?
            .workspaceStore.workspaces.last?.name == "After reset"
        }
      } else {
        try await eventually { fixture.writer.failed }
      }
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
      try await fixture.stop()
    }
  }

  func testConnectionDropUsesPinnedCursorLocallyAndFreshReadOnForward() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      let afterDrop = try renamedLayout(fixture.rows, "While disconnected")
      await fixture.transport.dropConnection(
        with: .layout("reconnected", afterDrop, resetCounter: 0))
      try await fixture.waitForWaits(forwarded ? [1, 2] : [1, 1, 2])
      if let remote = fixture.remote {
        XCTAssertEqual(remote.graph(for: fixture.transport.identity.serverID)?
          .workspaceStore.workspaces.last?.name, "While disconnected")
        XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
      } else {
        XCTAssertEqual(fixture.store.workspaces.last?.name, "While disconnected")
      }
      try await fixture.stop()
    }
  }

  func testLegacyServerLoadsWithoutObservingOrRequestingLineage() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded, liveLayout: false)
      try await fixture.publish("Host edit", revision: "foreign")
      await fixture.transport.enqueueReply(.mutation("unused"))
      let saved = await fixture.coordinator.writeNowAndWait(reason: "test_legacy")
      XCTAssertTrue(saved)
      try await fixture.stop()
      let waits = await fixture.transport.waits
      let submissions = await fixture.transport.submissions
      XCTAssertTrue(waits.isEmpty)
      XCTAssertEqual(submissions.map(\.method), ["read"])
      XCTAssertNil(submissions.first?.includeLineage)
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Feature")
    }
  }

  func testOlderReadCannotUndoWriteAcknowledgedDuringPaging() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      await fixture.transport.pauseNextReadPage()
      let equivalent = try SessionViewStateRows.stripped(fixture.rows)
      await fixture.transport.publishLayout(.layout(
        "initial", ServerSessionSnapshot(rows: equivalent), resetCounter: 0))
      try await eventually { await fixture.transport.readPagePaused }
      await fixture.transport.wakeAfterNextWrite()
      await fixture.transport.enqueueReply(.mutation("mine"))
      _ = fixture.store.renameWorkspace("feature", name: "New commit")
      let saved = await fixture.coordinator.writeNowAndWait(reason: "new_commit")
      XCTAssertTrue(saved)
      await fixture.transport.resumeReadPage()
      try await fixture.waitForWaits([1, 1, 3])
      XCTAssertEqual(fixture.store.workspaces.last?.name, "New commit")
      try await fixture.stop()
      let submissions = await fixture.transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "read", "replace", "read"])
    }
  }

  func testWriteFailureStopsObservationWithoutInstallingLateReply() async throws {
    let fixture = try await Fixture(forwarded: false)
    try await fixture.waitForWaits([1])
    await fixture.transport.pauseNextReadPage()
    try await fixture.publish("Foreign edit", revision: "foreign")
    try await eventually { await fixture.transport.readPagePaused }
    await fixture.transport.enqueueReply(.unavailable("storage_unavailable"))
    _ = fixture.store.renameWorkspace("feature", name: "Conflicting edit")
    let saved = await fixture.coordinator.writeNowAndWait(reason: "test_conflict")
    XCTAssertFalse(saved)
    XCTAssertTrue(fixture.writer.failed)
    await fixture.transport.resumeReadPage()
    try await eventually { await !fixture.transport.readPagePaused }
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Conflicting edit")
    try await fixture.stop()
  }

  func testEquivalentRowsAdvanceBaseWithoutDroppingPendingEdit() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      try await fixture.waitForWaits([1])
      _ = fixture.store.renameWorkspace("feature", name: "Pending edit")
      fixture.coordinator.scheduleDebouncedWrite(reason: "pending_edit", delay: 60)
      let rows = try SessionViewStateRows.stripped(fixture.rows)
      await fixture.transport.publishLayout(.layout(
        "equivalent", ServerSessionSnapshot(rows: rows), resetCounter: 0))
      try await fixture.waitForWaits([1, 2])
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Pending edit")
      await fixture.transport.enqueueReply(.mutation("saved"))
      fixture.coordinator.flush(reason: "test_advanced_base")
      try await fixture.stop()
      let submissions = await fixture.transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "read", "replace"])
      XCTAssertEqual(submissions.compactMap(\.revision), ["equivalent"])
    }
  }

  @MainActor
  struct Fixture {
    let rows: SessionRowSnapshot
    let transport: SessionPersistenceTransport
    let viewer: IbudoRuntime
    let remote: RemoteServersRuntime?
    let store: WorkspaceStore
    let writer: ServerSessionPersistence
    let coordinator: SessionPersistenceCoordinator
    let projection: WorkspaceTabActionContextProjection?
    let root: URL
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    let savedServerID = UUID()

    init(
      forwarded: Bool, liveLayout: Bool = true, adapter: RecordingClosePolicyTerminalRuntimeAdapter? = nil,
      initialRows: SessionRowSnapshot? = nil,
      serverExitPolicy: TerminalLastPaneExitPolicy? = nil,
      localConfiguration: ConfigurationBootstrapResult? = nil,
      localScheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
      forwardedAdapter: (@MainActor (ServerConnection) -> TerminalRuntimeAdapter)? = nil,
      sharedTransport: SessionPersistenceTransport? = nil,
      loadLayout: RemoteServersRuntime.LayoutLoader? = nil
    ) async throws {
      let rows = try initialRows ?? liveLayoutRows()
      self.rows = rows
      let transport = sharedTransport ?? SessionPersistenceTransport(
        replies: [.layout("initial", ServerSessionSnapshot(rows: rows),
                          resetCounter: liveLayout ? 0 : nil)])
      self.transport = transport
      if let serverExitPolicy { await transport.setTerminalExitPolicy(serverExitPolicy) }
      root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      let client = ServerServiceClient(transport: transport)
      let service = ServerSessionService(
        client: client, identity: transport.identity, supportsLiveLayout: liveLayout)
      let localServer = LocalServerService(socketPath: "/nonexistent/ibudo-live-local.sock")
      let database = try StorageTestFixture.migratedDatabase()
      let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
      let loaded = forwarded ? nil : try await service.read()
      let plan = try loaded.map {
        try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
          from: viewState.load($0.value.snapshot.storageRows), restoreOnStartup: .lastSession)
      }
      let localWriter = loaded.map {
        ServerSessionPersistence(
          service: service, revision: $0.value.sessionRevision,
          owner: .local(clientDatabase: nil), viewState: viewState)
      }
      let viewer = try RuntimeLaunchBootstrap.runtime(
        localServer: localServer, filesServices: .localFixture, configuration: localConfiguration, database: database,
        restorePlan: plan, serverSessionPersistence: localWriter,
        windowMetadataProvider: {
          SessionPersistenceWindowSnapshotContext(windowID: SessionRestoreFixture.windowID)
        },
        sessionPersistenceScheduler: localScheduler,
        terminalRuntimeAdapterFactory: { _, _, _ in
          if let adapter { return adapter }
          return RecordingSessionRestoreTerminalAdapter()
        })
      self.viewer = viewer
      if let loaded, let localWriter {
        let projection = WorkspaceTabActionContextProjection(
          workspaceTabStore: viewer.workspaceStore.selectedTabStore,
          bonsplitSurfaceRegistry: viewer.bonsplitWorkspaceTabSurfaceRegistry,
          onSessionLayoutChanged: {
            viewer.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
          })
        self.projection = projection
        remote = nil
        store = viewer.workspaceStore
        writer = localWriter
        coordinator = try XCTUnwrap(viewer.sessionPersistenceCoordinator)
        viewer.observeLocalSessionLayout(loaded, projection: projection, defaultTerminalCWD: "/repo")
      } else {
        let runtime = RemoteServersRuntime(
          client: localServer.client,
          loadLayout: loadLayout ?? { _, epoch in
            let info = try JSONDecoder().decode(ServerInfo.self, from: Data("""
              {"hostname":"host","home":"/repo","os":"darwin","hostDefaults":true,
               "sessionLayoutCleanup":\(liveLayout),
               "methods":\(Self.encodedMethods(hasTerminalPolicy: serverExitPolicy != nil)),
               "whenLastPaneExits":"\((serverExitPolicy ?? .default).rawValue)"}
              """.utf8))
            let handshake = ServerHandshake(
              info: info, cursor: ServerChangeCursor(identity: transport.identity, revision: 99))
            let loaded = try await ServerSessionService.loadForwarded(
              client: client, handshake: handshake, expectedEpoch: epoch)
            return (handshake, loaded.service, loaded.layout)
        })
        viewer.remoteServers = runtime
        remote = runtime
        projection = nil
        runtime.configureWorkspaceLoading(
          viewStateRoot: root, configuration: nil, trace: viewer.runtimeTraceRecorder,
          adapter: forwardedAdapter ?? { _ in
            if let adapter { return adapter }
            return RecordingSessionRestoreTerminalAdapter()
          })
        runtime.apply(
          try Self.listing(owner: transport.identity, id: savedServerID), identity: viewerIdentity)
        try await eventually { runtime.graph(for: transport.identity.serverID) != nil }
        let graph = try XCTUnwrap(runtime.graph(for: transport.identity.serverID))
        graph.isDisplayed = true
        store = graph.workspaceStore
        writer = graph.sessionWriter
        coordinator = graph.sessionPersistenceCoordinator
      }
    }

    func publish(_ name: String, revision: String) async throws {
      await transport.publishLayout(.layout(revision, try renamedLayout(rows, name), resetCounter: 0))
    }

    /// A local edit that still goes through the session replace and its retry: a pane title.
    func dispatchRename(_ name: String) {
      dispatch(ActionRequest(id: "pane.rename", payload: [
        "workspace_tab_id": .string("tab-b"), "pane_id": .string("pane-c"),
        "title": .string(name),
      ]))
    }

    var queuedTitle: String? {
      store.workspaces.flatMap(\.tabStore.tabs).flatMap(\.paneContents)
        .first { $0.id == "pane-c" }?.titleOverride
    }

    func dispatch(_ request: ActionRequest) {
      if let graph = remote?.graph(for: transport.identity.serverID) {
        XCTAssertEqual(graph.dispatch(request), .succeeded(.init(actionID: request.id)))
      } else {
        let result = viewer.actionDispatcher.dispatch(request, context: viewer.currentActionContext())
        viewer.postDispatchObserver?(request, result)
        XCTAssertEqual(result, .succeeded(.init(actionID: request.id)))
      }
    }

    func peerStore() throws -> WorkspaceStore {
      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
        .plan(from: rows, restoreOnStartup: .lastSession)
      return WorkspaceStore(
        restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
        selectedWorkspaceID: "base")
    }

    func peerSnapshot(_ store: WorkspaceStore) throws -> ServerSessionSnapshot {
      ServerSessionSnapshot(rows: try SessionSnapshotProjection().snapshot(
        from: store, selectedWindowID: SessionRestoreFixture.windowID, now: rows.updatedAt))
    }

    func waitForWaits(_ cursors: [UInt64]) async throws {
      try await eventually { await transport.waits == cursors }
    }

    func stop() async throws {
      try await writer.finishSaving()
      try retireRemoteGraph()
      try? FileManager.default.removeItem(at: root)
    }

    func retireRemoteGraph() throws {
      if let remote {
        remote.apply(try Self.listing(owner: nil, id: savedServerID), identity: viewerIdentity)
      }
    }

    func replaceRemoteEndpoint() throws {
      try XCTUnwrap(remote).apply(
        try Self.listing(owner: transport.identity, id: savedServerID, socket: "/fixture/new.sock"),
        identity: viewerIdentity)
    }

    private static func encodedMethods(hasTerminalPolicy: Bool) throws -> String {
      var methods = ServerSessionService.methods.sorted()
      if hasTerminalPolicy { methods.append("terminal.policy.set") }
      return String(decoding: try JSONEncoder().encode(methods), as: UTF8.self)
    }

    private static func listing(
      owner: ServerIdentity?, id: UUID, socket: String = "/fixture/live.sock"
    ) throws -> RemoteServersSnapshot {
      let servers: [[String: Any]] = owner.map { owner in
        [[
          "id": id.uuidString, "profileID": UUID().uuidString,
          "installationID": owner.serverID, "displayName": "Host", "status": "connected",
          "endpoint": ["socketPath": socket, "epoch": owner.epoch],
        ]]
      } ?? []
      return try JSONDecoder().decode(
        RemoteServersSnapshot.self, from: JSONSerialization.data(withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3], "servers": servers,
        ]))
    }
  }
}

@MainActor
func eventually(
  _ file: StaticString = #filePath, _ line: UInt = #line, _ condition: () async -> Bool
) async throws {
  for _ in 0..<200 {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  _ = try XCTUnwrap(nil as Bool?, "Timed out waiting for fixture", file: file, line: line)
}
