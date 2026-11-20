import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileWatchRefreshCoordinatorTests {
  func testWatcherTriggeredPreviewRefreshKeepsReadyContentVisibleThenUpdatesOrShowsMissing()
    async throws
  {
    let loader = ControlledPreviewLoader()
    let location = try LocalFileLocation(path: "/workspace/README.md", rootPath: "/workspace")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        await loader.load(request)
      },
      traceRecorder: nil
    )

    await loader.enqueue(.text("old"))
    await model.load()
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3)))

    let refreshTask = Task { @MainActor in
      await model.refresh()
    }
    await loader.waitForPendingRequest()
    XCTAssertEqual(model.state.requestIdentity?.paneID, "pane-preview")
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3)))

    await loader.completePending(.text("new"))
    _ = await refreshTask.value
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "new", totalByteCount: 3)))

    await loader.enqueue(.missing)
    await model.refresh()
    guard case .failed(let resolution, _) = model.state else {
      return XCTFail("Expected missing file refresh to use existing failed preview state")
    }
    XCTAssertEqual(resolution, .missing)
  }

  func testLatePreviewRefreshResultsAfterCloseOrRetargetAreDiscarded() async throws {
    let firstLocation = try LocalFileLocation(path: "/workspace/old.md", rootPath: "/workspace")
    let secondLocation = try LocalFileLocation(path: "/workspace/new.md", rootPath: "/workspace")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: firstLocation),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "old.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
        )
      },
      traceRecorder: nil
    )
    let closeRequest = model.beginLoad()
    model.close()

    let closeApplied = model.apply(loadResult(request: closeRequest, text: "closed"))

    XCTAssertFalse(closeApplied)
    XCTAssertEqual(model.content, .empty)

    let retargetModel = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: firstLocation),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "old.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
        )
      },
      traceRecorder: nil
    )
    let retargetRequest = retargetModel.beginLoad()
    retargetModel.replaceContext(FilePreviewPaneContext(location: secondLocation))

    let retargetApplied = retargetModel.apply(loadResult(request: retargetRequest, text: "stale"))

    XCTAssertFalse(retargetApplied)
    XCTAssertEqual(retargetModel.context.location, .local(secondLocation))
    XCTAssertEqual(retargetModel.content, .empty)
  }

  func testWatcherLifecycleAndRefreshEmitRuntimeTraces() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.watchFilesPanel(panel)
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)
    await harness.events.removeAll()

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    await harness.events.waitForCount(1)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
    await harness.yieldCoordinatorWork()

    let traceNames = await harness.traceRecords.names()
    XCTAssertTrue(traceNames.contains("file.watch.subscription_started"))
    XCTAssertTrue(traceNames.contains("file.watch.event_received"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_enqueued"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_started"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_completed"))
    XCTAssertTrue(traceNames.contains("file.watch.subscription_stopped"))

    let receivedTrace = await harness.traceRecords.record(named: "file.watch.event_received")
    let eventReceived = try XCTUnwrap(receivedTrace)
    XCTAssertEqual(eventReceived.attributes["workspace.id"], .string("workspace-1"))
    XCTAssertEqual(eventReceived.attributes["workspace_tab.id"], .string("tab-1"))
    XCTAssertEqual(eventReceived.attributes["scope.type"], .string("panel"))
    XCTAssertEqual(eventReceived.attributes["event.kind"], .string("changed"))
    XCTAssertEqual(eventReceived.attributes["changed_path.count"], .number(1))
    XCTAssertNil(eventReceived.attributes["root.path"])
    XCTAssertFalse(String(describing: eventReceived.attributes).contains("a.txt"))
  }

  func testPreviewWatcherRefreshEmitsPreviewSpecificRuntimeTrace() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    await harness.events.removeAll()
    let previewScopes = await harness.watcher.startedScopes()
    let previewScope = try XCTUnwrap(previewScopes.last)

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    let previewTraceRecord = await harness.traceRecords.record(
      named: "file.preview.refresh_completed")
    let previewTrace = try XCTUnwrap(previewTraceRecord)
    XCTAssertEqual(previewTrace.status, .succeeded)
    XCTAssertEqual(previewTrace.attributes["workspace.id"], .string("workspace-1"))
    XCTAssertEqual(previewTrace.attributes["workspace_tab.id"], .string("tab-1"))
    XCTAssertEqual(previewTrace.attributes["scope.type"], .string("pane"))
    XCTAssertEqual(previewTrace.attributes["pane.id"], .string("pane-preview"))
    XCTAssertEqual(previewTrace.attributes["refresh.key"], .string("preview_pane"))
    XCTAssertEqual(previewTrace.attributes["event.kind"], .string("changed"))
    XCTAssertEqual(previewTrace.attributes["changed_path.count"], .number(1))
    XCTAssertFalse(String(describing: previewTrace.attributes).contains("README.md"))
  }

  func testCoalescedRefreshAndStaleDiscardEmitRuntimeTraces() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    await harness.events.holdTreeRefreshes()
    let startedScopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(startedScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b.txt"], scope: scope)
    await harness.events.waitForCount(1)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: nil,
      previewCandidate: { _ in nil }
    )
    await harness.events.releaseTreeRefreshes()
    await harness.yieldCoordinatorWork()

    let coalescedTrace = await harness.traceRecords.record(named: "file.watch.refresh_coalesced")
    let coalesced = try XCTUnwrap(coalescedTrace)
    XCTAssertEqual(coalesced.attributes["coalesced.count"], .number(2))
    let traceNames = await harness.traceRecords.names()
    XCTAssertTrue(traceNames.contains("file.watch.refresh_stale_discarded"))
  }

  func testWatcherFailureActivityDedupesAcrossRestartsUntilTheWatchRecovers() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    harness.treeRefreshResult.value = false
    let startedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(startedScopes.last)

    await harness.watcher.emitFailure(scope: firstScope)
    await harness.watcher.emitFailure(scope: firstScope)
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_tree.watcher.failed"])
    XCTAssertEqual(activities.first?.category, .fileTree)
    XCTAssertEqual(activities.first?.context.scopeType, .panel)
    XCTAssertEqual(activities.first?.context.scopeID, PanelModeID.files.rawValue)
    XCTAssertEqual(activities.first?.diagnosticCode, "file_watch.test_failure")

    await restartFilesWatch(panel, harness)
    var restartedScope = try await lastStartedScope(harness)
    await harness.watcher.emitFailure(scope: restartedScope)
    await harness.yieldCoordinatorWork()

    // A restart alone (every tab visit) must not log the same failure again.
    activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_tree.watcher.failed"])

    await restartFilesWatch(panel, harness)
    restartedScope = try await lastStartedScope(harness)
    harness.treeRefreshResult.value = true
    await harness.events.removeAll()
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a"], scope: restartedScope)
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()
    await harness.watcher.emitFailure(scope: restartedScope)
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.failed",
        "file_tree.watcher.failed",
      ])
  }

  func testWatcherFailureLogsAgainAfterARestartThatLoadsTheTarget() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    await harness.watcher.emitFailure(scope: try await lastStartedScope(harness))
    await harness.yieldCoordinatorWork()

    // The root came back: the revisit's refresh loads it, so the next failure is new.
    await restartFilesWatch(panel, harness)
    await harness.watcher.emitFailure(scope: try await lastStartedScope(harness))
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_tree.watcher.failed", "file_tree.watcher.failed"])

    let missing = try previewCandidate(path: "/workspace/a.md", paneID: "pane-preview")
    let loaded = try previewCandidate(
      path: "/workspace/a.md", paneID: "pane-preview", hasLoadedContent: true)
    for candidate in [missing, missing, loaded] {
      await harness.coordinator.reconcile(
        context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
        fileTreePanelState: nil,
        previewCandidate: { $0 == "pane-preview" ? candidate : nil }
      )
      await harness.watcher.emitFailure(
        scope: try await lastStartedScope(harness), reason: .startFailed,
        diagnosticCode: "file_watch.preview_start_failed", message: "Preview watcher failed.")
      await harness.yieldCoordinatorWork()
    }

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType).filter { $0 == "file_preview.watcher.failed" }.count, 2)
  }

  private func restartFilesWatch(
    _ panel: FileTreePanelState, _ harness: FileWatchCoordinatorHarness
  ) async {
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
  }

  private func lastStartedScope(_ harness: FileWatchCoordinatorHarness) async throws -> LocalFileWatchScope {
    let scopes = await harness.watcher.startedScopes()
    return try XCTUnwrap(scopes.last)
  }

  func testPreviewWatcherFailureActivityIsPaneScopedRedactedAndDedupedPerDiagnosticCode()
    async throws
  {
    let harness = FileWatchCoordinatorHarness()
    let homePath = FileManager.default.homeDirectoryForCurrentUser.path
    let rootPath = "\(homePath)/ibudo-preview-watch"
    let preview = try previewCandidate(
      path: "\(rootPath)/README.md",
      paneID: "pane-preview",
      rootPath: rootPath
    )

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)
    await harness.activityEvents.removeAll()

    await harness.watcher.emitFailure(
      scope: scope,
      reason: .startFailed,
      diagnosticCode: "file_watch.preview_start_failed",
      message: "Preview watcher failed for \(rootPath)/README.md."
    )
    await harness.watcher.emitFailure(
      scope: scope,
      reason: .startFailed,
      diagnosticCode: "file_watch.preview_start_failed",
      message: "Preview watcher failed for \(rootPath)/README.md."
    )
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_preview.watcher.failed"])
    let activity = try XCTUnwrap(activities.first)
    XCTAssertEqual(activity.category, .fileTree)
    XCTAssertEqual(activity.context.scopeType, .pane)
    XCTAssertEqual(activity.context.paneKind, .filePreview)
    XCTAssertEqual(activity.context.paneID, "pane-preview")
    XCTAssertEqual(activity.context.scopeID, "pane-preview")
    XCTAssertEqual(activity.diagnosticCode, "file_watch.preview_start_failed")
    XCTAssertEqual(activity.metadata["scope_type"], .string("pane"))
    XCTAssertEqual(activity.metadata["reason"], .string("startFailed"))
    guard case .string(let metadataRootPath)? = activity.metadata["root_path"] else {
      return XCTFail("Expected redacted root path metadata")
    }
    XCTAssertFalse(metadataRootPath.contains(homePath))

    let failedTraceRecord = await harness.traceRecords.record(
      named: "file.watch.subscription_failed")
    let failedTrace = try XCTUnwrap(failedTraceRecord)
    XCTAssertEqual(failedTrace.status, .failed)
    XCTAssertEqual(failedTrace.attributes["scope.type"], .string("pane"))
    XCTAssertEqual(failedTrace.attributes["pane.id"], .string("pane-preview"))
    XCTAssertEqual(
      failedTrace.attributes["diagnostic.code"],
      .string("file_watch.preview_start_failed")
    )

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    let restartedScopes = await harness.watcher.startedScopes()
    let restartedScope = try XCTUnwrap(restartedScopes.last)
    await harness.watcher.emitFailure(
      scope: restartedScope,
      reason: .streamFailed,
      diagnosticCode: "file_watch.preview_stream_failed",
      message: "Preview watcher stream failed."
    )
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_preview.watcher.failed",
        "file_preview.watcher.failed",
      ])
    XCTAssertEqual(activities.last?.diagnosticCode, "file_watch.preview_stream_failed")
  }

  func testWatcherTriggeredRefreshFailuresRecordScopedActivityEvents() async throws {
    let harness = FileWatchCoordinatorHarness(treeRefreshResult: false, previewRefreshResult: false)
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.activityEvents.removeAll()
    await harness.events.removeAll()
    let treeScopes = await harness.watcher.startedScopes()
    let treeScope = try XCTUnwrap(treeScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.events.removeAll()
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    await harness.events.removeAll()
    let previewScopes = await harness.watcher.startedScopes()
    let previewScope = try XCTUnwrap(previewScopes.last)
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.refresh_failed",
        "file_preview.watcher.refresh_failed",
      ])
    XCTAssertEqual(activities.first?.context.scopeType, .panel)
    XCTAssertEqual(activities.last?.context.scopeType, .pane)
    XCTAssertEqual(activities.last?.context.paneKind, .filePreview)
    XCTAssertEqual(activities.last?.context.scopeID, "pane-preview")

    await harness.events.removeAll()
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.refresh_failed",
        "file_preview.watcher.refresh_failed",
      ])
  }

  func testFailedCurrentTreeRefreshStillConsumesEventForFileSearchIntake() async throws {
    let harness = FileWatchCoordinatorHarness(treeRefreshResult: false)
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    let treeScopes = await harness.watcher.startedScopes()
    let treeScope = try XCTUnwrap(treeScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    XCTAssertEqual(harness.treeConsumptions.kinds(), [.changed])
    XCTAssertEqual(harness.treeConsumptions.rootPaths(), ["/workspace"])
  }
}
