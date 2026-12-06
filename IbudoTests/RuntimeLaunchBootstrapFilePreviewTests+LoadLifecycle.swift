import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapFilePreviewTests {
  func testOpenPreviewCreatesPaneAndStartsRuntimeLoad() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("notes.txt")
    try "Loaded preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.last)
    XCTAssertEqual(pane.kind, .filePreview)
    try await waitForPaneArrival {
      runtime.filePreviewRuntimeStore.model(for: pane.id)?.state.resolution?.detectedType == .text
    }
  }

  func testRefreshPreviewWritesUpdatedMetadataToDurableSessionPayload() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("refreshable.txt")
    try "Initial text".write(to: fileURL, atomically: true, encoding: .utf8)
    let database = try StorageTestFixture.migratedDatabase()
    let scheduler = TestSessionPersistenceScheduler()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let openResult = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let loadedText = await waitUntilPreviewDetectedType(
      runtime: runtime, paneID: pane.id, detectedType: .text)
    XCTAssertTrue(loadedText)
    // The stand-in server writes no layout; this write stands for the row the real server makes.
    _ = await runtime.sessionPersistenceCoordinator?.writeNowAndWait(reason: "test_preview")
    scheduler.runScheduled()

    XCTAssertEqual(
      try persistedPreviewPayload(database: database, paneID: pane.id)
        .filePreviewContext?.metadata?.detectedType,
      .text
    )

    try Data([0x00, 0x01, 0x02, 0x03]).write(to: fileURL, options: .atomic)
    let writeCountBeforeRefresh = lines.lines.filter {
      $0.contains(#""name":"storage.session.write""#)
    }.count

    let refreshResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "file_preview.refresh",
        payload: ["pane_id": .string(pane.id.rawValue)]
      ),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      refreshResult, .succeeded(ActionDispatchReceipt(actionID: "file_preview.refresh")))
    let refreshLoadedBinary = await waitUntilPreviewDetectedType(
      runtime: runtime,
      paneID: pane.id,
      detectedType: .binary
    )
    XCTAssertTrue(refreshLoadedBinary)
    scheduler.runScheduled()

    let payload = try persistedPreviewPayload(database: database, paneID: pane.id)
    XCTAssertEqual(payload.filePreviewContext?.metadata?.detectedType, .binary)
    XCTAssertEqual(payload.filePreviewContext?.metadata?.byteCount, 4)
    XCTAssertTrue(
      lines.lines.dropFirst(writeCountBeforeRefresh).contains {
        $0.contains(#""name":"storage.session.write""#)
          && $0.contains(#""reason":"file_preview.metadata""#)
      }
    )
  }

  func testRuntimePaneStateInvalidatesWhenLoadCompletes() async throws {
    let loader = ControlledFilePreviewLoader()
    let paneID = PaneContentID("pane-preview")
    let store = FilePreviewRuntimeStore(loader: loader.load, traceRecorder: nil)
    let adapter = FilePreviewRuntimePaneStateAdapter(runtimeStore: store)
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: paneID,
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/workspace/README.md")
          ),
          fallbackTitle: "README.md"
        )
      ],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: paneID, focusHistory: [paneID]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(
      adapter.state(
        for: paneID, expectedLocation: tab.paneContents.first?.filePreviewContext?.location
      ).presentationKind,
      .loading
    )

    let reconcileTask = Task { @MainActor in
      await store.reconcile(
        workspaces: [
          FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
        ]
      )
    }
    let request = await loader.waitForRequest()
    XCTAssertEqual(adapter.state(for: paneID).presentationKind, .loading)
    let invalidated = expectation(description: "preview render state invalidated")
    withObservationTracking {
      _ = adapter.state(for: paneID).presentationKind
    } onChange: {
      invalidated.fulfill()
    }

    await loader.complete(
      FilePreviewRuntimeLoadResult(
        request: request,
        resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: "Loaded", totalByteCount: 6))
      )
    )

    await fulfillment(of: [invalidated], timeout: 1)
    await reconcileTask.value
    XCTAssertEqual(adapter.state(for: paneID).presentationKind, .readyText("Loaded"))
  }

  func testRuntimePaneStateKeepsReadyContentVisibleWhileRefreshIsPendingThenShowsMissing()
    async throws
  {
    let loader = SequencedFilePreviewLoader()
    let paneID = PaneContentID("pane-preview")
    let store = FilePreviewRuntimeStore(loader: loader.load, traceRecorder: nil)
    let adapter = FilePreviewRuntimePaneStateAdapter(runtimeStore: store)
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: paneID,
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/workspace/README.md")
          ),
          fallbackTitle: "README.md"
        )
      ],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: paneID, focusHistory: [paneID]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    let reconcileTask = Task { @MainActor in
      await store.reconcile(
        workspaces: [
          FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
        ]
      )
    }
    let initialRequest = await loader.waitForRequestCount(1)
    await loader.complete(
      initialRequest,
      resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
      content: .text(LocalFilePreviewTextContent(text: "Old", totalByteCount: 3))
    )
    await reconcileTask.value
    XCTAssertEqual(adapter.state(for: paneID).presentationKind, .readyText("Old"))

    let refreshTask = Task { @MainActor in
      await store.refresh(paneID: paneID)
    }
    let refreshRequest = await loader.waitForRequestCount(2)
    XCTAssertEqual(adapter.state(for: paneID).presentationKind, .readyText("Old"))

    await loader.complete(
      refreshRequest,
      resolution: .missing,
      metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .missing),
      content: .empty
    )
    let refreshApplied = await refreshTask.value
    XCTAssertTrue(refreshApplied)
    XCTAssertEqual(adapter.state(for: paneID).presentationKind, .failed("File missing"))
  }

  func testRuntimePaneStateShowsLoadingForQueuedPreviewAndChangedLocation() async throws {
    let loader = SequencedFilePreviewLoader()
    let store = FilePreviewRuntimeStore(loader: loader.load, traceRecorder: nil)
    let adapter = FilePreviewRuntimePaneStateAdapter(runtimeStore: store)
    let locations = try ["/workspace/first.txt", "/workspace/second.txt"].map {
      try LocalFileLocation(path: $0)
    }
    let snapshot = previewLoadingSnapshot(locations: locations)
    let reconcile = Task { await store.reconcile(workspaces: [snapshot]) }
    let first = await loader.waitForRequestCount(1)
    XCTAssertEqual(store.model(for: "preview-2")?.state, .idle)
    XCTAssertEqual(
      adapter.state(for: "preview-2", expectedLocation: .local(locations[1])).presentationKind,
      .loading)
    for index in 1...2 {
      let request = await loader.waitForRequestCount(index)
      await loader.complete(
        request, resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "file.txt", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: "loaded", totalByteCount: 6)))
    }
    await reconcile.value
    XCTAssertEqual(adapter.state(for: "preview-1").presentationKind, .readyText("loaded"))
    XCTAssertEqual(adapter.state(for: "preview-2").presentationKind, .readyText("loaded"))

    let replacement = try LocalFileLocation(path: "/workspace/replacement.txt")
    XCTAssertEqual(
      adapter.state(for: first.identity.paneID, expectedLocation: .local(replacement))
        .presentationKind,
      .loading)
    let changed = previewLoadingSnapshot(locations: [replacement])
    let replaceTask = Task { await store.reconcile(workspaces: [changed]) }
    let replacementRequest = await loader.waitForRequestCount(3)
    XCTAssertEqual(
      adapter.state(for: first.identity.paneID, expectedLocation: .local(replacement))
        .presentationKind,
      .loading)
    await loader.complete(
      replacementRequest, resolution: .text(.complete),
      metadata: FilePreviewPersistedMetadata(displayName: "replacement.txt", detectedType: .text),
      content: .text(LocalFilePreviewTextContent(text: "replacement", totalByteCount: 11)))
    await replaceTask.value
    XCTAssertEqual(
      adapter.state(for: first.identity.paneID, expectedLocation: .local(replacement))
        .presentationKind,
      .readyText("replacement"))
  }

  func testRuntimePaneStatePreservesActualUnavailableResults() async throws {
    let location = try LocalFileLocation(path: "/workspace/file.txt")
    for (resolution, title): (FilePreviewResolution, String) in [
      (.missing, "File missing"), (.unreadable, "File unreadable"),
      (.unsupported, "Preview unsupported"),
    ] {
      let store = FilePreviewRuntimeStore(
        loader: { request in
          FilePreviewRuntimeLoadResult(
            request: request, resolution: resolution,
            metadata: FilePreviewPersistedMetadata(
              displayName: "file.txt", detectedType: resolution.detectedType),
            content: .empty)
        }, traceRecorder: nil)
      await store.reconcile(workspaces: [previewLoadingSnapshot(locations: [location])])
      XCTAssertEqual(
        FilePreviewRuntimePaneStateAdapter(runtimeStore: store)
          .state(for: "preview-1", expectedLocation: .local(location)).presentationKind,
        .failed(title))
    }
  }

  private func previewLoadingSnapshot(
    locations: [LocalFileLocation]
  ) -> FilePreviewRuntimeWorkspaceSnapshot {
    let panes = locations.enumerated().map { index, location in
      PaneContentRecord(
        id: PaneContentID("preview-\(index + 1)"), displayIndex: index + 1, kind: .filePreview,
        filePreviewContext: FilePreviewPaneContext(location: location), fallbackTitle: "file.txt")
    }
    let tab = WorkspaceTabRecord(
      id: "tab-1", displayIndex: 1, fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "preview-1", now: .distantPast),
      paneContents: panes,
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "preview-1", focusHistory: ["preview-1"]),
      createdAt: .distantPast, updatedAt: .distantPast)
    return FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
  }

  func testRuntimePaneStateUsesLoadedImageWithoutURLDecode() async throws {
    let paneID = PaneContentID("pane-image")
    let loadedImage = NSImage(size: NSSize(width: 4, height: 5))
    let imageURL = URL(fileURLWithPath: "/workspace/missing-image.png")
    let store = FilePreviewRuntimeStore(
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .image(.png),
          metadata: FilePreviewPersistedMetadata(
            displayName: "missing-image.png",
            detectedType: .image
          ),
          content: .image(
            LocalFilePreviewImageContent(
              url: imageURL,
              kind: .png,
              image: loadedImage,
              pixelWidth: 4,
              pixelHeight: 5
            ))
        )
      },
      traceRecorder: nil
    )
    let adapter = FilePreviewRuntimePaneStateAdapter(runtimeStore: store)
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: paneID,
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: imageURL.path)
          ),
          fallbackTitle: "missing-image.png"
        )
      ],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: paneID, focusHistory: [paneID]),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    await store.reconcile(
      workspaces: [
        FilePreviewRuntimeWorkspaceSnapshot(workspaceID: "workspace-1", tabs: [tab])
      ]
    )

    guard case .ready(.image(let content)) = adapter.state(for: paneID) else {
      return XCTFail("Expected image state")
    }
    XCTAssertTrue(content.image === loadedImage)
    XCTAssertEqual(content.displayName, "missing-image.png")
  }

  func testClosingPreviewPaneRemovesRuntimeModel() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("closable.txt")
    try "Closable".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      ),
      onPaneContentClosed: { _ in
        Task { @MainActor in
          await runtime.reconcileFilePreviewRuntimes()
        }
      }
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    _ = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileFilePreviewRuntimes()
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.id)
    let model = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: pane.id))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string(tabID.rawValue),
          "pane_id": .string(pane.id.rawValue),
        ]
      ),
      context: runtime.workspaceTabStore.actionContext(tabID: tabID)
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    let removed = await waitUntilRuntimeModelRemoved(runtime: runtime, paneID: pane.id)
    XCTAssertTrue(removed)
    XCTAssertNil(runtime.filePreviewRuntimeStore.model(for: pane.id))
    XCTAssertTrue(model.isClosed)
  }

  func testClosingPreviewPaneClaimsTerminalSurvivorKeyboardOwnershipThroughCoordinator()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("survivor-focus.txt")
    try "Survivor".write(to: fileURL, atomically: true, encoding: .utf8)
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        renderFilePreview: runtime.filePreviewPaneContentRenderer()
      ),
      onPaneContentClosed: { _ in
        Task { @MainActor in
          await runtime.reconcileFilePreviewRuntimes()
        }
      }
    )
    let surface: BonsplitWorkspaceTabSurface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let opened = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      opened, ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.id)
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == PaneKind.filePreview }
    )
    let terminalPane = PaneContentID("pane-1")
    let terminalBonsplitPaneID = try XCTUnwrap(surface.paneID(for: terminalPane))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string(tabID.rawValue),
          "pane_id": .string(previewPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.close"))
    )
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, terminalPane)
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, terminalBonsplitPaneID)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      terminalPane
    )
  }

  func testClosingSolePreviewPaneClosesTabAndRemovesRuntimeModel() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("sole-preview.txt")
    try "Sole preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    XCTAssertEqual(runtime.workspaceTabStore.createTab(), .created("tab-2"))
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first)
    let previewPane = PaneContentRecord(
      id: pane.id,
      displayIndex: pane.displayIndex,
      kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(
        location: try LocalFileLocation(path: fileURL.path)),
      fallbackTitle: "sole-preview.txt"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(pane.id, with: previewPane, in: tab.id),
      .replaced(oldPaneContentID: pane.id, newPaneContentID: pane.id)
    )
    await runtime.reconcileFilePreviewRuntimes()
    let model = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: pane.id))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    let removed = await waitUntilRuntimeModelRemoved(runtime: runtime, paneID: pane.id)
    XCTAssertTrue(removed)
    XCTAssertNil(runtime.filePreviewRuntimeStore.model(for: pane.id))
    XCTAssertTrue(model.isClosed)
  }

  func testClosingWorkspaceTabRemovesPreviewRuntimeModel() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("tab-preview.txt")
    try "Tab preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileFilePreviewRuntimes()
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let previewModel = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: previewPane.id))
    XCTAssertEqual(runtime.workspaceTabStore.createTab(), .created("tab-2"))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    let removed = await waitUntilRuntimeModelRemoved(runtime: runtime, paneID: previewPane.id)
    XCTAssertTrue(removed)
    XCTAssertNil(runtime.filePreviewRuntimeStore.model(for: previewPane.id))
    XCTAssertTrue(previewModel.isClosed)
  }

  func testDeletingWorkspaceRemovesPreviewRuntimeModel() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("workspace-preview.txt")
    try "Workspace preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID

    _ = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileFilePreviewRuntimes()
    let previewPane = try XCTUnwrap(
      runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let previewModel = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: previewPane.id))

    let result = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(
      result, .deleted(workspaceID, selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID))
    let removed = await waitUntilRuntimeModelRemoved(runtime: runtime, paneID: previewPane.id)
    XCTAssertTrue(removed)
    XCTAssertNil(runtime.filePreviewRuntimeStore.model(for: previewPane.id))
    XCTAssertTrue(previewModel.isClosed)
  }

  func testOpenExistingPreviewFocusesWithoutDuplicating() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("existing.txt")
    try "Existing".write(to: fileURL, atomically: true, encoding: .utf8)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )
    let request = ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)])

    _ = try await runtime.dispatchPreviewOpen(request, context: runtime.currentActionContext())
    await runtime.reconcileFilePreviewRuntimes()
    let preview = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus", payload: ["pane_id": .string("pane-1")]),
      context: runtime.currentActionContext()
    )
    let result = try await runtime.dispatchPreviewOpen(
      request, context: runtime.currentActionContext())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, preview.id)
    XCTAssertEqual(runtime.paneCreateServer.received.count, 2)
  }

  func testFileTreeOpenPreviewRequiresActiveFilesPanelAndCreatesNoPane() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(directory.path)]),
      context: runtime.currentActionContext()
    )

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected unavailable result.")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "inactive_file_tree_panel")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      0)
  }

  func testTerminalFocusAfterPreviewOpenDoesNotRetargetPreviewContext() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appendingPathComponent("first.txt")
    try "First".write(to: first, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }
    )

    _ = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(first.path)]),
      context: runtime.currentActionContext()
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus", payload: ["pane_id": .string("pane-1")]),
      context: runtime.currentActionContext()
    )

    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(previewPane.filePreviewContext?.location.path, first.path)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID,
      "pane-1")
  }

  private static func configuration(
    lastPaneExitPolicy: TerminalLastPaneExitPolicy
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return ConfigurationBootstrapResult(
      config: config,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-file-preview-config/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-file-preview-config/keymap.toml")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }

}

extension FilePreviewLoadState {
  fileprivate var resolution: FilePreviewResolution? {
    switch self {
    case .idle, .loading:
      return nil
    case .ready(let resolution, _), .failed(let resolution, _):
      return resolution
    }
  }
}

private enum FilePreviewPanePresentationKind: Equatable {
  case idle
  case loading
  case readyText(String)
  case failed(String)
  case otherReady
}

extension FilePreviewPaneState {
  fileprivate var presentationKind: FilePreviewPanePresentationKind {
    switch self {
    case .idle:
      return .idle
    case .loading:
      return .loading
    case .ready(let content):
      if case .text(let text) = content {
        return .readyText(text.text)
      }
      return .otherReady
    case .failed(let title, _):
      return .failed(title)
    }
  }
}

private func persistedPreviewPayload(
  database: AppDatabase,
  paneID: PaneContentID
) throws -> SessionPanePayloadV1 {
  let row = try XCTUnwrap(
    SessionStore(database: database).currentSessionRows().paneTabs.first {
      $0.id == paneID.rawValue
    }
  )
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  return try decoder.decode(SessionPanePayloadV1.self, from: Data(row.payload.utf8))
}

private actor ControlledFilePreviewLoader {
  private var request: FilePreviewRuntimeLoadRequest?
  private var requestContinuation: CheckedContinuation<FilePreviewRuntimeLoadRequest, Never>?
  private var resultContinuation: CheckedContinuation<FilePreviewRuntimeLoadResult, Never>?

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    await withCheckedContinuation { continuation in
      self.request = request
      self.resultContinuation = continuation
      self.requestContinuation?.resume(returning: request)
      self.requestContinuation = nil
    }
  }

  func waitForRequest() async -> FilePreviewRuntimeLoadRequest {
    if let request {
      return request
    }
    return await withCheckedContinuation { continuation in
      requestContinuation = continuation
    }
  }

  func complete(_ result: FilePreviewRuntimeLoadResult) {
    resultContinuation?.resume(returning: result)
    resultContinuation = nil
  }
}

private actor SequencedFilePreviewLoader {
  private struct PendingRequest {
    var request: FilePreviewRuntimeLoadRequest
    var continuation: CheckedContinuation<FilePreviewRuntimeLoadResult, Never>
  }

  private var requests: [FilePreviewRuntimeLoadRequest] = []
  private var pending: [PendingRequest] = []
  private var requestWaiters: [(Int, CheckedContinuation<FilePreviewRuntimeLoadRequest, Never>)] =
    []

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    await withCheckedContinuation { continuation in
      requests.append(request)
      pending.append(PendingRequest(request: request, continuation: continuation))
      resumeReadyWaiters()
    }
  }

  func waitForRequestCount(_ count: Int) async -> FilePreviewRuntimeLoadRequest {
    if requests.count >= count {
      return requests[count - 1]
    }
    return await withCheckedContinuation { continuation in
      requestWaiters.append((count, continuation))
    }
  }

  func complete(
    _ request: FilePreviewRuntimeLoadRequest,
    resolution: FilePreviewResolution,
    metadata: FilePreviewPersistedMetadata,
    content: LocalFilePreviewContent
  ) {
    guard let index = pending.firstIndex(where: { $0.request.requestID == request.requestID })
    else {
      return
    }
    let pendingRequest = pending.remove(at: index)
    pendingRequest.continuation.resume(
      returning: FilePreviewRuntimeLoadResult(
        request: request,
        resolution: resolution,
        metadata: metadata,
        content: content
      ))
  }

  private func resumeReadyWaiters() {
    let ready = requestWaiters.filter { requests.count >= $0.0 }
    requestWaiters.removeAll { requests.count >= $0.0 }
    for waiter in ready {
      waiter.1.resume(returning: requests[waiter.0 - 1])
    }
  }
}

@MainActor
private func waitUntilRuntimeModelRemoved(
  runtime: IbudoRuntime,
  paneID: PaneContentID
) async -> Bool {
  for _ in 0..<50 {
    if runtime.filePreviewRuntimeStore.model(for: paneID) == nil {
      return true
    }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return runtime.filePreviewRuntimeStore.model(for: paneID) == nil
}

@MainActor
private func waitUntilPreviewDetectedType(
  runtime: IbudoRuntime,
  paneID: PaneContentID,
  detectedType: FilePreviewDetectedType
) async -> Bool {
  for _ in 0..<50 {
    if runtime.filePreviewRuntimeStore.model(for: paneID)?
      .context.metadata?.detectedType == detectedType
    {
      return true
    }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return runtime.filePreviewRuntimeStore.model(for: paneID)?
    .context.metadata?.detectedType == detectedType
}
