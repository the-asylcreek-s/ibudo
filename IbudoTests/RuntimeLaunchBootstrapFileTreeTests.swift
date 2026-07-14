import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapFileTreeTests: XCTestCase {
  func testFilesPresentationRejectsMismatchedSearchRoot() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let snapshot = try presentationSearchSnapshot(
      rootPath: "/other",
      status: .ready(.init(indexedCount: 1)),
      query: FileSearchQuery(rawText: "read"),
      results: [presentationSearchResult(rootPath: "/other", absolutePath: "/other/README.md")]
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: snapshot,
      searchWorkIdentities: []
    )

    XCTAssertNil(presentation.searchSnapshot)
  }

  func testFilesPresentationRejectsStaleSearchIdentityForSamePath() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let snapshot = FileTreePanelSearchSnapshot(
      identity: FileTreePanelSearchIdentity(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/repo",
        sourcePaneContentID: "old-pane",
        rootGeneration: .initial
      ),
      status: .ready(.init(indexedCount: 0)),
      query: FileSearchQuery(rawText: "read"),
      results: []
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: snapshot,
      searchWorkIdentities: []
    )

    XCTAssertNil(presentation.searchSnapshot)
  }

  func testFilesPresentationRejectsIncompleteSearchIdentityForSamePath() throws {
    XCTAssertNil(
      FileTreePanelSearchIdentity.validated(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/repo",
        sourcePaneContentID: nil,
        rootGeneration: .initial
      )
    )
  }

  func testFilesPresentationAggregatesOnlyActiveRootWork() throws {
    var treeState = try presentationPanelState(rootPath: "/repo")
    treeState.refreshIdentities["/repo/Sources"] = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/repo",
      directoryPath: "/repo/Sources",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )
    let activeIdentity = FileSearchPresentationWorkIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let active = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: [activeIdentity]
    )
    treeState.refreshIdentities = [:]
    let settled = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    XCTAssertTrue(active.isRefreshing)
    XCTAssertFalse(settled.isRefreshing)
  }

  func testFilesPresentationIgnoresObsoleteRootSearchWork() throws {
    let treeState = try presentationPanelState(rootPath: "/new")
    let oldWork = FileSearchPresentationWorkIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/old",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: [oldWork]
    )

    XCTAssertFalse(presentation.isRefreshing)
  }

  func testFilesPresentationUsesCompactFailureOnlyWithRetainedContent() throws {
    let cachedFile = try FileTreeEntry(
      rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    var cachedState = try presentationPanelState(rootPath: "/repo", entries: [cachedFile])
    cachedState.refreshFailures["/repo"] = .failed(.failedListing)
    let cached = makeFileTreePanelPresentation(
      treeState: cachedState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    let identity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/repo",
      directoryPath: "/repo",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-2"
    )
    var uncachedState = try presentationPanelState(rootPath: "/repo", entries: [])
    uncachedState.directoryState = .failed(.failedListing, identity)
    let uncached = makeFileTreePanelPresentation(
      treeState: uncachedState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    XCTAssertNotNil(cached.compactFailure)
    let cachedSearchResult = try presentationSearchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Search.md"
    )
    let recoveredSearch = makeFileTreePanelPresentation(
      treeState: cachedState,
      searchSnapshot: try presentationSearchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "search"),
        results: [cachedSearchResult]
      ),
      searchWorkIdentities: []
    )
    XCTAssertNotNil(recoveredSearch.compactFailure)
    XCTAssertNil(uncached.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: uncached).content,
      .message(title: "Unable to load files", detail: "Listing failed")
    )
  }

  func testAcceptedEmptySearchFailureRetainsNoResultsUntilRecovery() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let query = FileSearchQuery(rawText: "missing")
    let identity = FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let failed = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .failed(.failedQuery, nil),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let failedPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: failed,
      searchWorkIdentities: []
    )
    let state = FileTreePanelViewState(searchQuery: "missing")

    XCTAssertNotNil(failedPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: failedPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )

    let recovered = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .ready(.init(indexedCount: 1)),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let recoveredPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: recovered,
      searchWorkIdentities: []
    )
    XCTAssertNil(recoveredPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: recoveredPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )
  }

  func testAcceptedSearchPresentationSurvivesStoredSnapshotFailure() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let identity = FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let query = FileSearchQuery(rawText: "read")
    let result = try presentationSearchResult(
      rootPath: "/repo",
      absolutePath: "/repo/README.md"
    )
    let acceptedRows = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [result],
      hasAcceptedQueryPresentation: true
    )
    let rowsPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: acceptedRows,
      searchWorkIdentities: []
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertNotNil(rowsPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: rowsPresentation).searchContent(for: state),
      .results(limited: false, totalResultCount: 1)
    )

    let acceptedEmpty = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let emptyPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: acceptedEmpty,
      searchWorkIdentities: []
    )
    XCTAssertNotNil(emptyPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: emptyPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )

    let firstFailure = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: false
    )
    let firstFailurePresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: firstFailure,
      searchWorkIdentities: []
    )
    XCTAssertNil(firstFailurePresentation.compactFailure)
  }

  func testFilesSidebarEntrypointPersistsVisibleFilesPanelForActionContext() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )

    XCTAssertNil(runtime.currentActionContext().activePanelMode)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.toggle_files_sidebar"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar"))
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .files)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .files)
    let loadedFilesRoot = await waitUntil {
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .rootContext?.rootPath == directory.path
    }
    XCTAssertTrue(loadedFilesRoot)
  }

  func testFilesRootFollowsLastFocusedLocalTerminalLikePaneOnly() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let secondPaneID = PaneContentID("pane-2")
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path),
      for: secondPaneID
    )
    let focusFirst = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
      ),
      context: runtime.currentActionContext()
    )
    guard
      focusFirst == ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    else {
      return XCTFail("Expected pane.focus to succeed")
    }

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath,
      firstDirectory.path)
    let initialRootPaths = await loader.rootPaths()
    XCTAssertEqual(initialRootPaths, [firstDirectory.path])

    let focusSecond = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(secondPaneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )
    guard
      focusSecond == ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    else {
      return XCTFail("Expected pane.focus to succeed")
    }
    await runtime.reconcileFileTreeRuntimes()
    let loadedSecondRoot = await waitUntil {
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath
        == secondDirectory.path
    }
    XCTAssertTrue(loadedSecondRoot)

    for kind in [PaneKind.browser, .filePreview, .changes, .capturedPanel] {
      let paneID = try appendNonTerminalPane(kind, to: surface, in: runtime)
      let focusResult = runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(paneID.rawValue)]
        ),
        context: runtime.currentActionContext()
      )
      guard
        focusResult == ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      else {
        return XCTFail("Expected pane.focus to succeed")
      }
      await runtime.reconcileFileTreeRuntimes()
      XCTAssertEqual(
        runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath,
        secondDirectory.path)
    }

    _ = runtime.workspaceTabStore.showSidebarMode(PanelModeID.snippets, for: "tab-1")
    await runtime.reconcileFileTreeRuntimes()

    let finalRootPaths = await loader.rootPaths()
    XCTAssertEqual(finalRootPaths, [firstDirectory.path, secondDirectory.path])
  }

  func testFilesRootMarksNvimActionsOnlyWhenLastTerminalLikeResolvedContextHasNvim()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?
        .sourcePaneHasNvimContext,
      false
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: directory.path), for: paneID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?
        .sourcePaneHasNvimContext,
      true
    )
  }

  func testTerminalReportedCWDMetadataChangeRetargetsFilesRuntime() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .rootContext?.rootPath,
      firstDirectory.path
    )

    adapter.emitMetadata("pane-1", .workingDirectory(secondDirectory.path))

    let retargeted = await waitUntil {
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .rootContext?.rootPath == secondDirectory.path
    }
    XCTAssertTrue(retargeted)
  }

  func testRemoteContextIsUnavailableAndDoesNotCallLocalListing() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 0,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      ),
      fallbackTitle: "ssh prod"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        paneID, with: sshPane, in: tabID)
    else {
      return XCTFail("Expected SSH pane replacement")
    }

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.directoryState,
      FileTreeDirectoryState.unavailable(.remoteUnavailable))
    let rootPaths = await loader.rootPaths()
    XCTAssertTrue(rootPaths.isEmpty)
  }

  func testNoTerminalLikeContextIsUnavailableAndDoesNotCallLocalListing() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let browserPane = PaneContentRecord(
      id: paneID,
      displayIndex: 0,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        paneID, with: browserPane, in: tabID)
    else {
      return XCTFail("Expected browser pane replacement")
    }

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.directoryState,
      FileTreeDirectoryState.unavailable(.noTerminalContext))
    let rootPaths = await loader.rootPaths()
    XCTAssertTrue(rootPaths.isEmpty)
  }

  func testInvalidLocalCWDStatesSurfaceThroughRuntimeBootstrap() async throws {
    let existingDirectory = try runtimeTemporaryDirectory()
    let unreadableParent = try runtimeTemporaryDirectory()
    let nonDirectoryParent = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: existingDirectory)
      try? FileManager.default.removeItem(at: unreadableParent)
      try? FileManager.default.removeItem(at: nonDirectoryParent)
    }
    let missingDirectory = existingDirectory.appendingPathComponent("Missing", isDirectory: true)
    let unreadableDirectory = unreadableParent.appendingPathComponent(
      "Unreadable", isDirectory: true)
    try FileManager.default.createDirectory(
      at: unreadableDirectory, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: unreadableDirectory.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: unreadableDirectory.path)
    }
    let nonDirectory = nonDirectoryParent.appendingPathComponent("README.md")
    try "readme".write(to: nonDirectory, atomically: true, encoding: .utf8)

    try await assertRuntimeUnavailableState(for: missingDirectory.path, is: .missing)
    if FileManager.default.isReadableFile(atPath: unreadableDirectory.path) == false {
      try await assertRuntimeUnavailableState(for: unreadableDirectory.path, is: .unreadable)
    }
    try await assertRuntimeUnavailableState(for: nonDirectory.path, is: .notDirectory)
  }

  func testFileTreeListingFailureRecordsBoundedTrace() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .failed(.failedListing, try! XCTUnwrap(request.identity)),
          diagnostics: LocalFileTreeDiagnostics(
            request: request,
            returnedRowCount: 0,
            totalEntryCount: 0,
            rowLimit: FileTreePolicy.defaultRowLimit,
            isLimited: false,
            resultState: .failed,
            executedOnMainThread: false
          )
        )
      }
    )

    await runtime.reconcileFileTreeRuntimes()

    let loadRecords = traceLines.records(named: "file.tree.load_completed")
    XCTAssertEqual(loadRecords.count, 1)
    guard let loadRecord = loadRecords.first else {
      return
    }
    XCTAssertTrue(loadRecord.contains(#""file_tree.result_state":"failed""#))
    XCTAssertTrue(loadRecord.contains(#""diagnostic.code":"failedListing""#))
    XCTAssertTrue(loadRecord.contains(#""directory.path":"#))
    XCTAssertLessThanOrEqual(loadRecord.count, 2_000)
  }

  func testFileTreeRootStateRecordsBoundedResolvedAndRetargetedTraces() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    await runtime.reconcileFileTreeRuntimes()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: paneID)
    await runtime.reconcileFileTreeRuntimes()

    let resolved = try XCTUnwrap(traceLines.records(named: "file.tree.root_resolved").first)
    let retargeted = try XCTUnwrap(traceLines.records(named: "file.tree.root_retargeted").first)
    XCTAssertTrue(resolved.contains(#""file_tree.root_state":"resolved""#))
    XCTAssertTrue(retargeted.contains(#""file_tree.root_state":"retargeted""#))
    XCTAssertTrue(resolved.contains(#""root.path":"#))
    XCTAssertTrue(retargeted.contains(#""root.path":"#))
    XCTAssertLessThanOrEqual(resolved.count, 2_000)
    XCTAssertLessThanOrEqual(retargeted.count, 2_000)
  }

  func testFileTreeRootStateRecordsNoContextUnavailableAndRemoteTraces() async throws {
    let missingDirectory = try runtimeTemporaryDirectory().appendingPathComponent(
      "Missing", isDirectory: true)
    let noContextTraces = TraceLineSink()
    let unavailableTraces = TraceLineSink()
    let remoteTraces = TraceLineSink()

    let noContextRuntime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: noContextTraces.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: "/fallback"
    )
    let tabID = noContextRuntime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      noContextRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let browserPane = PaneContentRecord(
      id: paneID,
      displayIndex: 0,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    guard
      case .replaced = noContextRuntime.workspaceTabStore.replacePaneContent(
        paneID, with: browserPane, in: tabID)
    else {
      return XCTFail("Expected browser pane replacement")
    }

    await noContextRuntime.reconcileFileTreeRuntimes()

    let unavailableRuntime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: unavailableTraces.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: missingDirectory.path
    )
    await unavailableRuntime.reconcileFileTreeRuntimes()

    let remoteRuntime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: remoteTraces.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: "/fallback"
    )
    let remoteTabID = remoteRuntime.workspaceTabStore.selectedTabID
    let remotePaneID = try XCTUnwrap(
      remoteRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let sshPane = PaneContentRecord(
      id: remotePaneID,
      displayIndex: 0,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      ),
      fallbackTitle: "ssh prod"
    )
    guard
      case .replaced = remoteRuntime.workspaceTabStore.replacePaneContent(
        remotePaneID, with: sshPane, in: remoteTabID)
    else {
      return XCTFail("Expected SSH pane replacement")
    }

    await remoteRuntime.reconcileFileTreeRuntimes()

    let noContext = try XCTUnwrap(noContextTraces.records(named: "file.tree.root_no_context").first)
    let unavailable = try XCTUnwrap(
      unavailableTraces.records(named: "file.tree.root_unavailable").first)
    let remote = try XCTUnwrap(
      remoteTraces.records(named: "file.tree.root_remote_unavailable").first)
    XCTAssertTrue(noContext.contains(#""diagnostic.code":"noTerminalContext""#))
    XCTAssertTrue(unavailable.contains(#""diagnostic.code":"missing""#))
    XCTAssertTrue(remote.contains(#""diagnostic.code":"remoteUnavailable""#))
    XCTAssertLessThanOrEqual(noContext.count, 2_000)
    XCTAssertLessThanOrEqual(unavailable.count, 2_000)
    XCTAssertLessThanOrEqual(remote.count, 2_000)
  }

  func testFileTreeListingFailureRecordsBoundedActivityEvent() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .failed(.failedListing, try! XCTUnwrap(request.identity)),
          diagnostics: LocalFileTreeDiagnostics(
            request: request,
            returnedRowCount: 0,
            totalEntryCount: 0,
            rowLimit: FileTreePolicy.defaultRowLimit,
            isLimited: false,
            resultState: .failed,
            executedOnMainThread: false
          )
        )
      }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)

    await runtime.reconcileFileTreeRuntimes()

    let event = try XCTUnwrap(
      try activityEventStore.recent(limit: 10).first { $0.draft.category == .fileTree }?.draft)
    XCTAssertEqual(event.eventType, "file_tree.listing.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.severity, .error)
    XCTAssertEqual(event.diagnosticCode, "failedListing")
    XCTAssertEqual(event.context.workspaceTabID, runtime.workspaceTabStore.selectedTabID)
    XCTAssertEqual(event.context.scopeType, .panel)
    XCTAssertEqual(event.context.scopeID, PanelModeID.files.rawValue)
    XCTAssertEqual(
      event.metadata["root_path"], .string(LocalFileTreeDiagnostics.displayPath(directory.path)))
    XCTAssertEqual(
      event.metadata["directory_path"],
      .string(LocalFileTreeDiagnostics.displayPath(directory.path)))
    XCTAssertLessThanOrEqual(event.summary.count, 200)
  }

  func testRepeatedVisibleUnavailableFileTreeListingRecordsOneActivityEvent() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .unavailable(.missing),
          diagnostics: LocalFileTreeDiagnostics(
            request: request,
            returnedRowCount: 0,
            totalEntryCount: 0,
            rowLimit: FileTreePolicy.defaultRowLimit,
            isLimited: false,
            resultState: .unavailable,
            executedOnMainThread: false
          )
        )
      }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)

    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileTreeRuntimes()

    let events = try activityEventStore.recent(limit: 10).filter { $0.draft.category == .fileTree }
    XCTAssertEqual(events.map(\.draft.eventType), ["file_tree.listing.unavailable"])
    XCTAssertEqual(events.first?.draft.diagnosticCode, "missing")
  }

  func testFileTreeListingFailureDoesNotRecordActivityEventWhenFilesPanelIsHidden() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .failed(.failedListing, try! XCTUnwrap(request.identity)),
          diagnostics: LocalFileTreeDiagnostics(
            request: request,
            returnedRowCount: 0,
            totalEntryCount: 0,
            rowLimit: FileTreePolicy.defaultRowLimit,
            isLimited: false,
            resultState: .failed,
            executedOnMainThread: false
          )
        )
      }
    )

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertTrue(
      try activityEventStore.recent(limit: 10).filter { $0.draft.category == .fileTree }.isEmpty)
  }

  func testSuccessfulFileTreeListingDoesNotRecordActivityEvent() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertTrue(
      try activityEventStore.recent(limit: 10).filter { $0.draft.category == .fileTree }.isEmpty)
  }

  func testOutsideRootListingResultSurfacesThroughRuntimeBootstrap() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .unavailable(.outsideRoot),
          diagnostics: diagnostics(for: request, state: .unavailable)
        )
      }
    )

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .directoryState,
      .unavailable(.outsideRoot)
    )
  }

  func testPlainSSHCommandInLocalTerminalRemainsLocal() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: "/fallback",
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: directory.path), for: paneID)

    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath, directory.path)
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [directory.path])
  }

  func testStaleListingResultsAreDiscardedAfterRetarget() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    let firstLoad = Task { @MainActor in await runtime.reconcileFileTreeRuntimes() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: paneID)
    let secondLoad = Task { @MainActor in await runtime.reconcileFileTreeRuntimes() }

    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "stale.txt")
    )
    let receivedSecondRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext?.rootPath,
      secondDirectory.path)
    XCTAssertNotEqual(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.directoryState.requestIdentity?
        .rootPath, firstDirectory.path)

    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "fresh.txt")
    )
    _ = await firstLoad.value
    _ = await secondLoad.value
    let loadedFreshRoot = await waitUntil {
      guard
        case .loaded(let listing, let identity) = runtime.fileTreeRuntimeStore.model(for: tabID)?
          .state.directoryState
      else {
        return false
      }
      return identity.rootPath == secondDirectory.path
        && listing.entries.map { $0.name } == ["fresh.txt"]
    }
    XCTAssertTrue(loadedFreshRoot)

    guard
      case .loaded(let listing, let identity) = runtime.fileTreeRuntimeStore.model(for: tabID)?
        .state.directoryState
    else {
      return XCTFail("Expected loaded file tree state")
    }
    XCTAssertEqual(identity.rootPath, secondDirectory.path)
    XCTAssertEqual(listing.entries.map { $0.name }, ["fresh.txt"])
  }

  func testSelectedWorkspaceTabSwitchUsesEachTabsOwnRuntimeState() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    await runtime.reconcileFileTreeRuntimes()

    guard case .created("tab-2") = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected tab-2 creation")
    }
    let tab2PaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: tab2PaneID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath,
      firstDirectory.path)
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: "tab-2")?.state.rootContext?.rootPath,
      secondDirectory.path)
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [firstDirectory.path, secondDirectory.path])
  }

  func testFileTreeSelectionDoesNotBleedAcrossWorkspaceTabsWithMatchingEntryIDs() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    await runtime.reconcileFileTreeRuntimes()

    guard case .created("tab-2") = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected tab-2 creation")
    }
    let tab2PaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: tab2PaneID)
    await runtime.reconcileFileTreeRuntimes()

    runtime.selectFileTreeEntry("root.txt", tabID: "tab-1")

    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.selectedEntryID, "root.txt")
    XCTAssertNil(runtime.fileTreeRuntimeStore.model(for: "tab-2")?.state.selectedEntryID)
    XCTAssertEqual(
      FileTreePanelModel(
        state: try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: "tab-2")?.state)
      ).selectedEntryID,
      nil
    )
  }

  func testSnippetEditSidebarFocusPathDoesNotRetargetFilesRoot() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    _ = try SnippetStore(database: database).create(
      id: "edit",
      draft: SnippetDraft(title: "Edit", body: "body"),
      at: Date(timeIntervalSince1970: 1)
    )
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    await runtime.reconcileFileTreeRuntimes()

    let rootPathsBeforeSnippetEdit = await loader.rootPaths()
    XCTAssertEqual(rootPathsBeforeSnippetEdit, [directory.path])
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("edit")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "snippet.edit"))
    )
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .snippets)
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .rootContext?.rootPath,
      directory.path
    )
    let rootPathsAfterSnippetEdit = await loader.rootPaths()
    XCTAssertEqual(rootPathsAfterSnippetEdit, [directory.path])
  }

  func testCommandRoutedPaneCloseRetargetsFilesRuntimeWhenSourceTerminalCloses() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    let sourcePaneID = PaneContentID("pane-2")
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: sourcePaneID)
    await runtime.reconcileFileTreeRuntimes()
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath,
      secondDirectory.path)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.close",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string(sourcePaneID.rawValue),
          ]
        ),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
    )
    let retargeted = await waitUntil {
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath
        == firstDirectory.path
    }

    XCTAssertTrue(retargeted)
  }

  func testSameRootRefreshPreservesExpandedAndSelectedPathsThatStillExist() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, childName: "src", kind: .directory),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )
    model.retarget(
      FileTreeRuntimeTarget(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        sourcePaneContentID: "pane-1",
        sourcePaneTitle: nil,
        sourcePaneIndex: nil,
        rootPath: directory.path,
        providerGeneration: 1
      )
    )
    await model.loadRoot()
    model.toggleExpansion("src")
    model.toggleExpansion("src/nested")
    model.select("src/nested")

    await model.refresh(path: directory.path)

    XCTAssertEqual(model.state.expandedEntryIDs, ["src", "src/nested"])
    XCTAssertEqual(model.state.selectedEntryID, "src/nested")
  }

  func testRootRefreshKeepsAcceptedListingVisibleWhileLoaderIsSuspended() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let refresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertEqual(
      model.state.refreshIdentities[directory.path]?.requestID,
      refreshRequest.requestID
    )

    await loader.finish(
      refreshRequest,
      state: loadedState(for: refreshRequest, childName: "fresh.txt")
    )
    let refreshAccepted = await refresh.value
    XCTAssertTrue(refreshAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["fresh.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
  }

  func testHeaderRefreshRecoversVisibleExpandedChildFailureAfterRootSettles() async throws {
    let directory = try runtimeTemporaryDirectory()
    let childPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)

    let initialReconciliation = Task { @MainActor in
      await runtime.reconcileFileTreeRuntimes()
    }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    await initialReconciliation.value

    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    let failedWatcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: childPath)
    }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    let failedWatcherAccepted = await failedWatcherRefresh.value
    XCTAssertFalse(failedWatcherAccepted)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[childPath]),
      ["Cached.swift"]
    )
    XCTAssertNotNil(runtime.fileTreePanelPresentation().compactFailure)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    let receivedRootRetryRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRetryRequest = try XCTUnwrap(receivedRootRetryRequest)
    let prematureChildRetry = await loader.pendingRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    XCTAssertNil(prematureChildRetry)
    XCTAssertTrue(runtime.fileTreePanelPresentation().isRefreshing)

    await loader.finish(
      rootRetryRequest,
      state: loadedState(for: rootRetryRequest, childName: "Sources", kind: .directory)
    )
    let receivedChildRetryRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    let childRetryRequest = try XCTUnwrap(receivedChildRetryRequest)
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(
      model.state.refreshIdentities[childPath]?.requestID,
      childRetryRequest.requestID
    )
    XCTAssertNotNil(runtime.fileTreePanelPresentation().compactFailure)
    XCTAssertTrue(runtime.fileTreePanelPresentation().isRefreshing)

    await loader.finish(
      childRetryRequest,
      state: loadedState(for: childRetryRequest, childName: "Fresh.swift")
    )
    let settled = await waitUntil {
      model.state.refreshIdentities.isEmpty
    }

    XCTAssertTrue(settled)
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertNil(runtime.fileTreePanelPresentation().compactFailure)
    XCTAssertFalse(runtime.fileTreePanelPresentation().isRefreshing)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[childPath]),
      ["Fresh.swift"]
    )
  }

  func testSuccessfulRootRefreshSelectivelyPrunesFailureForRemovedExpandedDirectory()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    let childPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    let survivingChildPath = directory.appendingPathComponent("Tests", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)
    let childEntry = try FileTreeEntry(
      rootPath: directory.path,
      absolutePath: childPath,
      kind: .directory
    )
    let survivingChildEntry = try FileTreeEntry(
      rootPath: directory.path,
      absolutePath: survivingChildPath,
      kind: .directory
    )

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: [childEntry, survivingChildEntry])
    )
    let initialRootAccepted = await initialRootLoad.value
    XCTAssertTrue(initialRootAccepted)

    model.toggleExpansion("Sources")
    model.select("Sources/Cached.swift")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    model.toggleExpansion("Tests")
    let initialSurvivingChildLoad = Task {
      @MainActor in await model.refresh(path: survivingChildPath)
    }
    let receivedInitialSurvivingChildRequest = await loader.waitForRequest(
      directoryPath: survivingChildPath
    )
    let initialSurvivingChildRequest = try XCTUnwrap(receivedInitialSurvivingChildRequest)
    await loader.finish(
      initialSurvivingChildRequest,
      state: loadedState(
        for: initialSurvivingChildRequest,
        childName: "CachedTest.swift"
      )
    )
    let initialSurvivingChildAccepted = await initialSurvivingChildLoad.value
    XCTAssertTrue(initialSurvivingChildAccepted)

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    let failedChildAccepted = await failedChildRefresh.value
    XCTAssertTrue(failedChildAccepted)

    let failedSurvivingChildRefresh = Task {
      @MainActor in await model.refresh(path: survivingChildPath)
    }
    let receivedFailedSurvivingChildRequest = await loader.waitForRequest(
      directoryPath: survivingChildPath,
      excluding: initialSurvivingChildRequest.requestID
    )
    let failedSurvivingChildRequest = try XCTUnwrap(receivedFailedSurvivingChildRequest)
    await loader.finish(
      failedSurvivingChildRequest,
      state: .failed(
        .failedListing,
        try XCTUnwrap(failedSurvivingChildRequest.identity)
      )
    )
    let failedSurvivingChildAccepted = await failedSurvivingChildRefresh.value
    XCTAssertTrue(failedSurvivingChildAccepted)
    XCTAssertEqual(model.state.refreshFailures[childPath], .failed(.failedListing))
    XCTAssertEqual(
      model.state.refreshFailures[survivingChildPath],
      .failed(.failedListing)
    )
    XCTAssertNotNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    let rootRefresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let receivedRootRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRefreshRequest = try XCTUnwrap(receivedRootRefreshRequest)
    await loader.finish(
      rootRefreshRequest,
      state: loadedState(for: rootRefreshRequest, entries: [survivingChildEntry])
    )
    let rootRefreshAccepted = await rootRefresh.value
    XCTAssertTrue(rootRefreshAccepted)

    XCTAssertFalse(model.state.expandedEntryIDs.contains("Sources"))
    XCTAssertTrue(model.state.expandedEntryIDs.contains("Tests"))
    XCTAssertNil(model.state.selectedEntryID)
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertEqual(
      model.state.refreshFailures[survivingChildPath],
      .failed(.failedListing)
    )
    XCTAssertNotNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )
  }

  func testConcurrentRootAndChildRefreshesKeepListingsAndSettleIndependently() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, childName: "Sources", kind: .directory)
    )
    let rootLoadAccepted = await rootLoad.value
    XCTAssertTrue(rootLoadAccepted)

    let childLoad = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: child.path)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let childLoadAccepted = await childLoad.value
    XCTAssertTrue(childLoadAccepted)

    let rootRefresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let childRefresh = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedRootRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRefreshRequest = try XCTUnwrap(receivedRootRefreshRequest)
    let receivedChildRefreshRequest = await loader.waitForRequest(
      directoryPath: child.path,
      excluding: initialChildRequest.requestID
    )
    let childRefreshRequest = try XCTUnwrap(receivedChildRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )
    XCTAssertEqual(Set(model.state.refreshIdentities.keys), [directory.path, child.path])

    await loader.finish(
      rootRefreshRequest,
      state: loadedState(for: rootRefreshRequest, childName: "Sources", kind: .directory)
    )
    let rootRefreshAccepted = await rootRefresh.value
    XCTAssertTrue(rootRefreshAccepted)
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(
      model.state.refreshIdentities[child.path]?.requestID,
      childRefreshRequest.requestID
    )
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )

    await loader.finish(
      childRefreshRequest,
      state: loadedState(for: childRefreshRequest, childName: "Fresh.swift")
    )
    let childRefreshAccepted = await childRefresh.value
    XCTAssertTrue(childRefreshAccepted)
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Fresh.swift"]
    )
  }

  func testWatcherChildRefreshRetainsRowsUpdatesOnlyChildAndSettlesPresentation() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let rootRequest = try XCTUnwrap(receivedRootRequest)
    await loader.finish(
      rootRequest,
      state: loadedState(for: rootRequest, childName: "Sources", kind: .directory)
    )
    let rootLoadAccepted = await rootLoad.value
    XCTAssertTrue(rootLoadAccepted)

    let childLoad = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedChildRequest = await loader.waitForRequest(directoryPath: child.path)
    let childRequest = try XCTUnwrap(receivedChildRequest)
    await loader.finish(
      childRequest,
      state: loadedState(for: childRequest, childName: "Cached.swift")
    )
    let childLoadAccepted = await childLoad.value
    XCTAssertTrue(childLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: child.path)
    }
    let receivedWatcherRequest = await loader.waitForRequest(
      directoryPath: child.path,
      excluding: childRequest.requestID
    )
    let watcherRequest = try XCTUnwrap(receivedWatcherRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )
    XCTAssertEqual(Set(model.state.refreshIdentities.keys), [child.path])
    XCTAssertTrue(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).isRefreshing
    )

    await loader.finish(
      watcherRequest,
      state: loadedState(for: watcherRequest, childName: "Fresh.swift")
    )
    let watcherRefreshAccepted = await watcherRefresh.value
    XCTAssertTrue(watcherRefreshAccepted)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Fresh.swift"]
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertFalse(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).isRefreshing
    )
  }

  func testWatcherRefreshFailureKeepsAcceptedRowsAndReturnsFalse() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: directory.path)
    }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertEqual(
      model.state.refreshIdentities[directory.path]?.requestID,
      refreshRequest.requestID
    )

    await loader.finish(
      refreshRequest,
      state: .failed(.failedListing, try XCTUnwrap(refreshRequest.identity))
    )
    let watcherRefreshLoaded = await watcherRefresh.value
    XCTAssertFalse(watcherRefreshLoaded)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(model.state.refreshFailures[directory.path], .failed(.failedListing))
  }

  func testWatcherUnavailableRefreshKeepsAcceptedRowsAndReturnsFalse() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: directory.path)
    }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    await loader.finish(refreshRequest, state: .unavailable(.missing))
    let watcherRefreshLoaded = await watcherRefresh.value

    XCTAssertFalse(watcherRefreshLoaded)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(model.state.refreshFailures[directory.path], .unavailable(.missing))
  }

  func testInitialLoadFailureStillReplacesEmptyContent() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedRequest = await loader.waitForRequest(directoryPath: directory.path)
    let request = try XCTUnwrap(receivedRequest)
    await loader.finish(
      request,
      state: .failed(.failedListing, try XCTUnwrap(request.identity))
    )

    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)
    XCTAssertEqual(
      model.state.directoryState,
      .failed(.failedListing, try XCTUnwrap(request.identity))
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertTrue(model.state.refreshFailures.isEmpty)
  }

  func testReturningToVisitedRootRestoresAcceptedRowsBeforeReloadCompletes() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "first-cached.txt")
    )
    let firstLoadAccepted = await firstLoad.value
    XCTAssertTrue(firstLoadAccepted)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)
    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "second-cached.txt")
    )
    let secondLoadAccepted = await secondLoad.value
    XCTAssertTrue(secondLoadAccepted)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    guard case .loaded(_, let restoredIdentity) = model.state.directoryState else {
      return XCTFail("Expected cached root presentation")
    }
    XCTAssertEqual(restoredIdentity.sourcePaneContentID, "pane-1")
    XCTAssertEqual(restoredIdentity.contextGeneration, model.state.rootContext?.contextGeneration)
    XCTAssertNotEqual(restoredIdentity.requestID, firstRequest.requestID)
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    let revalidation = Task { @MainActor in await model.loadRoot() }
    let receivedRevalidationRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: firstRequest.requestID
    )
    let revalidationRequest = try XCTUnwrap(receivedRevalidationRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["first-cached.txt"])
    XCTAssertEqual(
      model.state.refreshIdentities[firstDirectory.path]?.requestID,
      revalidationRequest.requestID
    )

    await loader.finish(
      revalidationRequest,
      state: loadedState(for: revalidationRequest, childName: "first-fresh.txt")
    )
    let revalidationAccepted = await revalidation.value
    XCTAssertTrue(revalidationAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["first-fresh.txt"])
  }

  func testCollapsedChildListingIsNotRestoredWhenReturningToVisitedRoot() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let sourcesPath = firstDirectory.appendingPathComponent("Sources", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    _ = await initialRootLoad.value

    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Stale.swift")
    )
    _ = await initialChildLoad.value

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    _ = await failedChildRefresh.value
    XCTAssertEqual(model.state.refreshFailures[sourcesPath], .failed(.failedListing))
    model.toggleExpansion("Sources")

    XCTAssertNil(model.state.refreshFailures[sourcesPath])
    XCTAssertNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    _ = await secondRootLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[sourcesPath]))
    XCTAssertNil(model.state.refreshFailures[sourcesPath])

    model.toggleExpansion("Sources")
    XCTAssertTrue(model.shouldLoadExpandedDirectory(path: sourcesPath))
    let freshChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedFreshChildRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: failedChildRequest.requestID
    )
    let freshChildRequest = try XCTUnwrap(receivedFreshChildRequest)
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[sourcesPath]))

    await loader.finish(
      freshChildRequest,
      state: loadedState(for: freshChildRequest, childName: "Fresh.swift")
    )
    let freshChildAccepted = await freshChildLoad.value
    XCTAssertTrue(freshChildAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[sourcesPath]), ["Fresh.swift"])
  }

  func testHiddenExpandedDescendantIsNotRestoredOrRevalidatedAfterAncestorCollapse()
    async throws
  {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let parentPath = firstDirectory.appendingPathComponent("Parent", isDirectory: true).path
    let childPath = firstDirectory.appendingPathComponent("Parent/Child", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let parentEntry = try FileTreeEntry(
      rootPath: firstDirectory.path,
      absolutePath: parentPath,
      kind: .directory
    )
    let childEntry = try FileTreeEntry(
      rootPath: firstDirectory.path,
      absolutePath: childPath,
      kind: .directory
    )
    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: [parentEntry])
    )
    _ = await initialRootLoad.value

    model.toggleExpansion("Parent")
    let parentLoad = Task { @MainActor in await model.refresh(path: parentPath) }
    let receivedParentRequest = await loader.waitForRequest(directoryPath: parentPath)
    let parentRequest = try XCTUnwrap(receivedParentRequest)
    await loader.finish(
      parentRequest,
      state: loadedState(for: parentRequest, entries: [childEntry])
    )
    _ = await parentLoad.value

    model.toggleExpansion("Parent/Child")
    let childLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let childRequest = try XCTUnwrap(receivedChildRequest)
    await loader.finish(
      childRequest,
      state: loadedState(for: childRequest, childName: "Stale.swift")
    )
    _ = await childLoad.value

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: childRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    _ = await failedChildRefresh.value
    model.toggleExpansion("Parent")

    XCTAssertTrue(model.state.expandedEntryIDs.contains("Parent/Child"))
    XCTAssertFalse(model.state.expandedEntryIDs.contains("Parent"))
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    _ = await secondRootLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    XCTAssertTrue(model.state.expandedEntryIDs.contains("Parent/Child"))
    XCTAssertFalse(model.state.expandedEntryIDs.contains("Parent"))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[childPath]))
    XCTAssertNil(model.state.refreshFailures[childPath])

    let restoredRootRevalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRestoredRootRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: initialRootRequest.requestID
    )
    let restoredRootRequest = try XCTUnwrap(receivedRestoredRootRequest)
    await loader.finish(
      restoredRootRequest,
      state: loadedState(for: restoredRootRequest, entries: [parentEntry])
    )
    let unexpectedHiddenChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    if let unexpectedHiddenChildRequest {
      await loader.finish(
        unexpectedHiddenChildRequest,
        state: loadedState(for: unexpectedHiddenChildRequest, childName: "Unexpected.swift")
      )
    }
    _ = await restoredRootRevalidation.value
    XCTAssertNil(unexpectedHiddenChildRequest)

    model.toggleExpansion("Parent")
    XCTAssertTrue(model.shouldLoadExpandedDirectory(path: parentPath))
    let freshParentLoad = Task { @MainActor in await model.refresh(path: parentPath) }
    let receivedFreshParentRequest = await loader.waitForRequest(
      directoryPath: parentPath,
      excluding: parentRequest.requestID
    )
    let freshParentRequest = try XCTUnwrap(receivedFreshParentRequest)
    await loader.finish(
      freshParentRequest,
      state: loadedState(for: freshParentRequest, entries: [childEntry])
    )
    _ = await freshParentLoad.value
    XCTAssertTrue(model.shouldLoadExpandedDirectory(path: childPath))
  }

  func testUnseenRootShowsOnlyItsInitialLoadingState() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "first.txt")
    )
    _ = await firstLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)

    XCTAssertEqual(model.state.rootContext?.rootPath, secondDirectory.path)
    XCTAssertEqual(model.state.directoryState, .loading(try XCTUnwrap(secondRequest.identity)))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryState))
    XCTAssertNil(model.state.directoryStates[firstDirectory.path])

    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "second.txt")
    )
    _ = await secondLoad.value
  }

  func testSourcePaneAndGenerationRetargetRejectsLateSameRootResult() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: directory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: firstRequest.requestID
    )
    let secondRequest = try XCTUnwrap(receivedSecondRequest)

    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "late.txt")
    )
    let firstAccepted = await firstLoad.value
    XCTAssertFalse(firstAccepted)
    XCTAssertEqual(model.state.rootContext?.sourcePaneContentID, "pane-2")
    XCTAssertNotEqual(loadedEntryNames(in: model.state.directoryState), ["late.txt"])

    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "accepted.txt")
    )
    let secondAccepted = await secondLoad.value
    XCTAssertTrue(secondAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["accepted.txt"])
    XCTAssertEqual(
      model.state.directoryState.requestIdentity?.contextGeneration,
      model.state.rootContext?.contextGeneration
    )
  }

  func testSameRootSourcePaneRetargetRebindsAcceptedPresentationIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    _ = await initialLoad.value

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertEqual(model.state.directoryState.requestIdentity?.sourcePaneContentID, "pane-2")
    XCTAssertEqual(
      model.state.directoryState.requestIdentity?.contextGeneration,
      model.state.rootContext?.contextGeneration
    )
    XCTAssertNotEqual(
      model.state.directoryState.requestIdentity?.requestID,
      initialRequest.requestID
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
  }

  func testRootSnapshotRestoresSelectionFiltersAndRefreshFailure() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: ".selected.txt")
    )
    _ = await firstLoad.value
    model.select(".selected.txt")
    model.toggleDotfiles()
    model.toggleStaticNoise()

    let failedRefresh = Task { @MainActor in await model.refresh(path: firstDirectory.path) }
    let receivedFailedRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: firstRequest.requestID
    )
    let failedRequest = try XCTUnwrap(receivedFailedRequest)
    await loader.finish(
      failedRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedRequest.identity))
    )
    _ = await failedRefresh.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))

    XCTAssertEqual(model.state.selectedEntryID, ".selected.txt")
    XCTAssertEqual(
      model.state.filters,
      FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)
    )
    XCTAssertEqual(
      model.state.refreshFailures[firstDirectory.path],
      .failed(.failedListing)
    )
  }

  func testRestoredExpandedDirectoryRevalidatesAfterAcceptedRoot() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let sourcesPath = firstDirectory.appendingPathComponent("Sources", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    let initialRootLoad = Task { @MainActor in await runtime.reconcileFileTreeRuntimes() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    await initialRootLoad.value

    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path), for: paneID)
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    let secondRootAccepted = await waitUntil {
      loadedEntryNames(in: model.state.directoryState) == ["second.txt"]
    }
    XCTAssertTrue(secondRootAccepted)

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstDirectory.path), for: paneID)
    let receivedRestoredRootRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: initialRootRequest.requestID
    )
    let restoredRootRequest = try XCTUnwrap(receivedRestoredRootRequest)

    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]),
      ["Cached.swift"]
    )
    let childRequestBeforeRootAcceptance = await loader.pendingRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    XCTAssertNil(childRequestBeforeRootAcceptance)

    await loader.finish(
      restoredRootRequest,
      state: loadedState(
        for: restoredRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    let receivedChildRevalidationRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let childRevalidationRequest = try XCTUnwrap(receivedChildRevalidationRequest)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]),
      ["Cached.swift"]
    )

    await loader.finish(
      childRevalidationRequest,
      state: loadedState(for: childRevalidationRequest, childName: "Fresh.swift")
    )
    let childRevalidationAccepted = await waitUntil {
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]) == ["Fresh.swift"]
    }
    XCTAssertTrue(childRevalidationAccepted)
  }

  func testObsoleteExpandedRevalidationStopsBeforeStartingAnotherChild() async throws {
    let directory = try runtimeTemporaryDirectory()
    let firstChildPath = directory.appendingPathComponent("First", isDirectory: true).path
    let secondChildPath = directory.appendingPathComponent("Second", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootEntries = try [firstChildPath, secondChildPath].map {
      try FileTreeEntry(rootPath: directory.path, absolutePath: $0, kind: .directory)
    }
    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: rootEntries)
    )
    _ = await initialRootLoad.value

    model.toggleExpansion("First")
    model.toggleExpansion("Second")
    let initialFirstLoad = Task { @MainActor in await model.refresh(path: firstChildPath) }
    let receivedInitialFirstRequest = await loader.waitForRequest(directoryPath: firstChildPath)
    let initialFirstRequest = try XCTUnwrap(receivedInitialFirstRequest)
    await loader.finish(
      initialFirstRequest,
      state: loadedState(for: initialFirstRequest, childName: "First.swift")
    )
    _ = await initialFirstLoad.value
    let initialSecondLoad = Task { @MainActor in await model.refresh(path: secondChildPath) }
    let receivedInitialSecondRequest = await loader.waitForRequest(directoryPath: secondChildPath)
    let initialSecondRequest = try XCTUnwrap(receivedInitialSecondRequest)
    await loader.finish(
      initialSecondRequest,
      state: loadedState(for: initialSecondRequest, childName: "Second.swift")
    )
    _ = await initialSecondLoad.value

    let obsoleteRevalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRootRevalidationRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRevalidationRequest = try XCTUnwrap(receivedRootRevalidationRequest)
    await loader.finish(
      rootRevalidationRequest,
      state: loadedState(for: rootRevalidationRequest, entries: rootEntries)
    )
    let receivedFirstRevalidationRequest = await loader.waitForRequest(
      directoryPath: firstChildPath,
      excluding: initialFirstRequest.requestID
    )
    let firstRevalidationRequest = try XCTUnwrap(receivedFirstRevalidationRequest)

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )
    await loader.finish(
      firstRevalidationRequest,
      state: loadedState(for: firstRevalidationRequest, childName: "Late.swift")
    )

    let unexpectedSecondRequest = await loader.waitForRequest(
      directoryPath: secondChildPath,
      excluding: initialSecondRequest.requestID
    )
    if let unexpectedSecondRequest {
      await loader.finish(
        unexpectedSecondRequest,
        state: loadedState(for: unexpectedSecondRequest, childName: "Unexpected.swift")
      )
    }
    _ = await obsoleteRevalidation.value

    XCTAssertNil(unexpectedSecondRequest)
  }

  func testDisplayMetadataUpdateDuringRootRevalidationStillReloadsExpandedDirectory()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    let sourcesPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    _ = await initialRootLoad.value
    model.toggleExpansion("Sources")

    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    _ = await initialChildLoad.value

    let revalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRootRevalidationRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRevalidationRequest = try XCTUnwrap(receivedRootRevalidationRequest)
    let displayOnlyTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "updated",
      sourcePaneIndex: 2,
      rootPath: directory.path,
      providerGeneration: 1
    )
    XCTAssertFalse(model.retarget(displayOnlyTarget))

    await loader.finish(
      rootRevalidationRequest,
      state: loadedState(
        for: rootRevalidationRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    let receivedChildRevalidationRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let childRevalidationRequest = try XCTUnwrap(receivedChildRevalidationRequest)
    await loader.finish(
      childRevalidationRequest,
      state: loadedState(for: childRevalidationRequest, childName: "Fresh.swift")
    )
    let accepted = await revalidation.value

    XCTAssertTrue(accepted)
    XCTAssertEqual(model.state.rootContext?.sourcePaneTitle, "updated")
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[sourcesPath]), ["Fresh.swift"])
  }

  func testRootSnapshotCacheEvictsLeastRecentlyUsedInactiveRootAndCloseClearsIt() async throws {
    let directories = try (0..<9).map { _ in try runtimeTemporaryDirectory() }
    defer {
      for directory in directories {
        try? FileManager.default.removeItem(at: directory)
      }
    }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(
            for: request,
            childName: URL(fileURLWithPath: request.rootPath).lastPathComponent
          ),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )

    for directory in directories {
      XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directory.path)))
      let rootAccepted = await model.loadRoot()
      XCTAssertTrue(rootAccepted)
    }

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[0].path)))
    XCTAssertEqual(model.state.directoryState, .idle)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[8].path)))
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryState),
      [directories[8].lastPathComponent]
    )

    model.close()
    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[8].path)))
    XCTAssertEqual(model.state.directoryState, .idle)
  }

  func testDirectoryRefreshFallsBackSelectionToNearestExistingAncestorWhenSelectedChildVanishes()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let rootPath = directory.path
    let sourcePath = directory.appendingPathComponent("src", isDirectory: true).path
    let nestedPath = directory.appendingPathComponent("src/nested", isDirectory: true).path
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        let entries: [FileTreeEntry]
        switch request.directoryPath {
        case rootPath:
          entries = [
            try! FileTreeEntry(
              rootPath: request.rootPath, absolutePath: sourcePath, kind: .directory)
          ]
        case sourcePath:
          entries = [
            try! FileTreeEntry(
              rootPath: request.rootPath, absolutePath: nestedPath, kind: .directory)
          ]
        case nestedPath:
          entries = []
        default:
          entries = []
        }
        return LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, entries: entries),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )
    model.retarget(
      FileTreeRuntimeTarget(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        sourcePaneContentID: "pane-1",
        sourcePaneTitle: nil,
        sourcePaneIndex: nil,
        rootPath: directory.path,
        providerGeneration: 1
      )
    )
    await model.loadRoot()
    await model.refresh(path: sourcePath)
    await model.refresh(path: nestedPath)
    model.toggleExpansion("src")
    model.toggleExpansion("src/nested")
    model.select("src/nested/App.swift")

    await model.refresh(path: nestedPath)

    XCTAssertEqual(model.state.expandedEntryIDs, ["src", "src/nested"])
    XCTAssertEqual(model.state.selectedEntryID, "src/nested")
  }

  func testRetargetUpdatesSourceDisplayMetadataWithoutResettingRootIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, childName: "README.md"),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )
    let initialTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "zsh",
      sourcePaneIndex: 1,
      rootPath: directory.path,
      providerGeneration: 7
    )
    XCTAssertTrue(model.retarget(initialTarget))
    await model.loadRoot()
    let generation = try XCTUnwrap(model.state.rootContext?.contextGeneration)

    let displayOnlyTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "nvim",
      sourcePaneIndex: 3,
      rootPath: directory.path,
      providerGeneration: 7
    )

    XCTAssertFalse(model.retarget(displayOnlyTarget))
    XCTAssertEqual(model.state.rootContext?.contextGeneration, generation)
    XCTAssertEqual(model.state.rootContext?.sourcePaneTitle, "nvim")
    XCTAssertEqual(model.state.rootContext?.sourcePaneIndex, 3)
    XCTAssertEqual(model.state.rootContext?.rootPath, directory.path)
  }

  func testFileTreeRefreshActionReloadsRootAndTargetDirectory() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    let file = directory.appendingPathComponent("README.md")
    let missing = directory.appendingPathComponent("Missing", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    let missingResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.refresh", payload: ["path": .string(missing.path)]),
      context: runtime.currentActionContext()
    )
    let fileResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.refresh", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    let directoryPaths = await waitForDirectoryPaths(loader, count: 3)
    XCTAssertEqual(directoryPaths, [directory.path, directory.path, child.path])
    assertFileTreeFailure(missingResult, code: "file_tree_path_missing")
    assertFileTreeFailure(fileResult, code: "file_tree_path_not_directory")
  }

  func testFileTreeRefreshActionRetriesFailedActiveRootSearch() async throws {
    let directory = try runtimeTemporaryDirectory()
    try "readme".write(
      to: directory.appendingPathComponent("README.md"),
      atomically: true,
      encoding: .utf8
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    _ = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
    let query = FileSearchQuery(rawText: "missing")
    let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)
    runtime.updateFileTreePanelSearchQuery(query, expectedIdentity: identity)
    _ = await waitForFileSearchQuerySnapshot(
      runtime: runtime,
      tabID: tabID,
      query: "missing"
    )
    let model = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: tabID))
    let root = try XCTUnwrap(model.rootIdentity)
    XCTAssertTrue(
      model.applyIndexResult(
        root: root,
        status: .ready(.init(indexedCount: model.records.count)),
        records: model.records
      )
    )
    let cachedRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: cachedRequest,
        query: query,
        status: .ready(.init(indexedCount: model.records.count)),
        results: []
      )
    )
    let failedRequest = try XCTUnwrap(
      model.beginSearch(
        root: root,
        query: query,
        preservingAcceptedPresentation: true
      ))
    XCTAssertTrue(model.applySearchFailure(requestIdentity: failedRequest, query: query))
    XCTAssertEqual(model.results, [])
    XCTAssertTrue(model.hasAcceptedQueryPresentation)
    XCTAssertEqual(model.status, .failed(.failedQuery, nil))
    XCTAssertNotNil(runtime.fileTreePanelPresentation().searchSnapshot)
    XCTAssertNotNil(runtime.fileTreePanelPresentation().compactFailure)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )

    let recovered = await waitUntil {
      guard
        let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
      else {
        return false
      }
      if case .failed = snapshot.status {
        return false
      }
      return !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    }
    XCTAssertTrue(recovered)
    XCTAssertNil(runtime.fileTreePanelPresentation().compactFailure)
  }

  func testFileTreeRefreshDoesNotRetryFailedSearchFromObsoleteSamePathIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    let treeModel = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    let searchModel = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: tabID))
    let oldSearchRoot = try XCTUnwrap(searchModel.rootIdentity)
    let query = FileSearchQuery(rawText: "read")
    XCTAssertTrue(
      searchModel.applyIndexResult(
        root: oldSearchRoot,
        status: .ready(.init()),
        records: searchModel.records
      )
    )
    let failedRequest = try XCTUnwrap(
      searchModel.beginSearch(root: oldSearchRoot, query: query))
    XCTAssertTrue(
      searchModel.applySearchFailure(requestIdentity: failedRequest, query: query))
    let oldQueryGeneration = searchModel.queryGeneration
    let workspaceID = try XCTUnwrap(runtime.currentActionContext().workspace?.id)
    let newPaneID = PaneContentID("replacement-pane")
    XCTAssertTrue(
      treeModel.retarget(
        FileTreeRuntimeTarget(
          workspaceID: workspaceID,
          workspaceTabID: tabID,
          sourcePaneContentID: newPaneID,
          rootPath: directory.path,
          providerGeneration: 99
        )
      )
    )
    var context = runtime.currentActionContext()
    context.lastTerminalLikePane = TerminalLikeActionContext(
      id: newPaneID,
      localCWD: directory.path,
      resolvedTerminalContext: ResolvedTerminalContextSnapshot(
        workspaceID: workspaceID,
        workspaceTabID: tabID,
        paneContentID: newPaneID,
        paneKind: .terminal,
        resolvedAt: Date(),
        localCWD: directory.path,
        providerGeneration: 99,
        cwdSource: .shellReported
      )
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh"),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    XCTAssertEqual(searchModel.queryGeneration, oldQueryGeneration)
  }

  func testRepeatedFileTreeRefreshDeduplicatesActiveFailedQueryRetry() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let searcher = SuspendedFileSearchCachedSearcher()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      fileSearchRuntimeSearcher: { _, root, query, _ in
        await searcher.search(root: root, query: query)
      }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    _ = await waitUntil {
      !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    }
    let model = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: tabID))
    let root = try XCTUnwrap(model.rootIdentity)
    let query = FileSearchQuery(rawText: "missing")
    XCTAssertTrue(
      model.applyIndexResult(root: root, status: .ready(.init()), records: model.records))
    let acceptedRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: acceptedRequest,
        query: query,
        status: .ready(.init()),
        results: []
      )
    )
    let failedRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    XCTAssertTrue(model.applySearchFailure(requestIdentity: failedRequest, query: query))

    for _ in 0..<2 {
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: "file_tree.refresh"),
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
      )
    }

    await searcher.waitForStartCount(1)
    try? await Task.sleep(nanoseconds: 20_000_000)
    let startCount = await searcher.startCount()
    XCTAssertEqual(startCount, 1)
    XCTAssertTrue(runtime.fileTreePanelPresentation().isRefreshing)

    await searcher.finish()
    let settled = await waitUntil {
      !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    }
    XCTAssertTrue(settled)
  }

  func testFileTreeCopyActionsWritePlainPathStrings() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("Sources/App.swift")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "app".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pasteboard = RecordingPasteboard()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { pasteboard.copy($0) },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let copyPath = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )
    let copyRelative = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string(file.path), "root_path": .string(directory.path)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(copyPath, .succeeded(ActionDispatchReceipt(actionID: "file_tree.copy_path")))
    XCTAssertEqual(
      copyRelative,
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.copy_relative_path"))
    )
    XCTAssertEqual(pasteboard.values, [file.path, "Sources/App.swift"])
  }

  func testFileTreePathActionsRejectStaleRootBeforeReconcile() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let file = firstDirectory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let pasteboard = RecordingPasteboard()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { pasteboard.copy($0) },
      defaultTerminalCWD: firstDirectory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path),
      for: "pane-1"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected stale Files root to be unavailable")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "stale_file_tree_root")
    XCTAssertTrue(pasteboard.values.isEmpty)
  }

  func testFileTreePathActionsRejectRemoteContextBeforeReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pasteboard = RecordingPasteboard()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { pasteboard.copy($0) },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 0,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      ),
      fallbackTitle: "ssh prod"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        paneID, with: sshPane, in: tabID)
    else {
      return XCTFail("Expected SSH pane replacement")
    }

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected remote Files context to be unavailable")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "remote_file_tree_unavailable")
    XCTAssertTrue(pasteboard.values.isEmpty)
  }

  func testFileTreeExternalActionsValidateContainmentAndAdapterFailures() async throws {
    let directory = try runtimeTemporaryDirectory()
    let outside = try runtimeTemporaryDirectory().appendingPathComponent("outside.txt")
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    try "outside".write(to: outside, atomically: true, encoding: .utf8)
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: outside.deletingLastPathComponent())
    }
    let external = RecordingFileTreeExternalAdapters(revealResult: false, openResult: true)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      fileTreeRevealInFinder: { external.reveal($0) },
      fileTreeOpenExternally: { external.open($0) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let reveal = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )
    let openOutside = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.open_externally", payload: ["path": .string(outside.path)]),
      context: runtime.currentActionContext()
    )

    guard case .failed(let revealFailure) = reveal else {
      return XCTFail("Expected reveal failure")
    }
    XCTAssertEqual(revealFailure.diagnostic.diagnosticCode, "file_tree_reveal_failed")
    guard case .failed(let outsideFailure) = openOutside else {
      return XCTFail("Expected outside-root failure")
    }
    XCTAssertEqual(outsideFailure.diagnostic.diagnosticCode, "file_tree_path_outside_root")
    XCTAssertEqual(external.revealedPaths, [file.path])
    XCTAssertTrue(external.openedPaths.isEmpty)
  }

  func testFileTreeActionFailureRecordsActivityEvent() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      fileTreeRevealInFinder: { _ in false }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    guard case .failed = result else {
      return XCTFail("Expected file tree reveal failure")
    }
    let event = try XCTUnwrap(
      try activityEventStore.recent(limit: 10).first { $0.draft.category == .fileTree }?.draft)
    XCTAssertEqual(event.eventType, "file_tree.action.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.actionID, "file_tree.reveal_in_finder")
    XCTAssertEqual(event.diagnosticCode, "file_tree_reveal_failed")
  }

  func testFileTreePasteboardCopyFailureRecordsFailedActionActivityEvent() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { _ in false },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected file tree copy failure")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "file_tree_copy_failed")
    let event = try XCTUnwrap(
      try activityEventStore.recent(limit: 10).first { $0.draft.category == .fileTree }?.draft)
    XCTAssertEqual(event.eventType, "file_tree.action.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.actionID, "file_tree.copy_path")
    XCTAssertEqual(event.diagnosticCode, "file_tree_copy_failed")
  }

  func testFileTreeToggleActionsMutateRuntimeFiltersAndReloadRoot() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.toggle_dotfiles"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.toggle_dotfiles"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.toggle_noise"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.toggle_noise"))
    )

    let state = try XCTUnwrap(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state)
    XCTAssertTrue(state.filters.showHiddenDotfiles)
    XCTAssertTrue(state.filters.showStaticNoise)
    let rootPaths = await waitForRootPaths(loader, count: 3)
    XCTAssertEqual(rootPaths, [directory.path, directory.path, directory.path])
  }

  func testFileTreeToggleActionsAreUnavailableWhenFilesPanelIsInactiveAndDoNotMutateOrReload()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertNotEqual(runtime.currentActionContext().activePanelMode, .files)
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.toggle_dotfiles"),
      context: runtime.currentActionContext()
    )

    let state = try XCTUnwrap(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state)
    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected inactive Files panel to be unavailable")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "inactive_file_tree_panel")
    XCTAssertFalse(state.filters.showHiddenDotfiles)
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [directory.path])
  }

  func testFileTreeToggleActionsDoNotRequireCurrentLocalRootBeforeReconcile() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondDirectory.path),
      for: "pane-1"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.toggle_dotfiles"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_tree.toggle_dotfiles")))
    XCTAssertTrue(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .filters
        .showHiddenDotfiles ?? false
    )
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [firstDirectory.path])
  }

  func testFileTreeToggleActionsDoNotRequireLocalRootForRemoteContextBeforeReconcile() async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 0,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      ),
      fallbackTitle: "ssh prod"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        paneID, with: sshPane, in: tabID)
    else {
      return XCTFail("Expected SSH pane replacement")
    }

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.toggle_noise"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_tree.toggle_noise")))
    XCTAssertTrue(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .filters
        .showStaticNoise ?? false
    )
    let rootPaths = await loader.rootPaths()
    XCTAssertEqual(rootPaths, [directory.path])
  }

  func testFileTreeToggleActionsMutateFiltersWhenFilesPanelHasNoTerminalContext() async throws {
    let store = FileTreeRuntimeStore(
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .unavailable(.noTerminalContext),
          diagnostics: diagnostics(for: request, state: .unavailable)
        )
      },
      traceRecorder: nil
    )
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
      activePanelMode: .files
    )
    await store.reconcileSelectedTab(context: context, liveTabIDs: ["tab-1"])

    XCTAssertEqual(
      store.toggleDotfiles(
        FileTreeActionTarget(actionID: "file_tree.toggle_dotfiles"), context: context),
      .succeeded
    )

    XCTAssertTrue(store.model(for: "tab-1")?.state.filters.showHiddenDotfiles ?? false)
    XCTAssertNil(store.model(for: "tab-1")?.state.rootContext)
  }

  func testFileTreeActionDispatchRecordsBoundedSuccessUnavailableAndFailedTraces() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { _ in true },
      defaultTerminalCWD: directory.path,
      fileTreeRevealInFinder: { _ in false }
    )
    await runtime.reconcileFileTreeRuntimes()

    let unavailable = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    let success = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )
    let failed = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )

    guard case .unavailable(let unavailableReason) = unavailable else {
      return XCTFail("Expected inactive Files panel to be unavailable")
    }
    XCTAssertEqual(unavailableReason.diagnosticCode, "inactive_file_tree_panel")
    XCTAssertEqual(success, .succeeded(ActionDispatchReceipt(actionID: "file_tree.copy_path")))
    guard case .failed(let failure) = failed else {
      return XCTFail("Expected reveal failure")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "file_tree_reveal_failed")

    let records = traceLines.records(named: "file.tree.action_dispatch_result")
    XCTAssertEqual(records.count, 3)
    XCTAssertTrue(
      records.contains {
        $0.contains(#""action.id":"file_tree.copy_path""#)
          && $0.contains(#""file_tree.action_result":"unavailable""#)
          && $0.contains(#""diagnostic.code":"inactive_file_tree_panel""#)
      })
    XCTAssertTrue(
      records.contains {
        $0.contains(#""action.id":"file_tree.copy_path""#)
          && $0.contains(#""file_tree.action_result":"succeeded""#)
      })
    XCTAssertTrue(
      records.contains {
        $0.contains(#""action.id":"file_tree.reveal_in_finder""#)
          && $0.contains(#""file_tree.action_result":"failed""#)
          && $0.contains(#""diagnostic.code":"file_tree_reveal_failed""#)
      })
    for record in records {
      XCTAssertTrue(record.contains(#""workspace_tab.id":"#))
      XCTAssertTrue(record.contains(#""panel.mode":"#))
      XCTAssertTrue(record.contains(#""path":"#))
      XCTAssertLessThanOrEqual(record.count, 2_000)
    }
  }

  func testFileTreeToggleActionsReloadExpandedChildDirectoryStates() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try "visible".write(
      to: child.appendingPathComponent("visible.txt"),
      atomically: true,
      encoding: .utf8
    )
    try "hidden".write(
      to: child.appendingPathComponent(".hidden-child"),
      atomically: true,
      encoding: .utf8
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview"))
    )
    let initiallyLoadedChild = await waitUntil {
      guard
        case .loaded(let listing, _) = runtime.fileTreeRuntimeStore
          .model(for: runtime.workspaceTabStore.selectedTabID)?.state.directoryStates[child.path]
      else {
        return false
      }
      return listing.entries.map(\.name) == ["visible.txt"]
    }
    XCTAssertTrue(initiallyLoadedChild)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.toggle_dotfiles"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.toggle_dotfiles"))
    )

    let reloadedExpandedChild = await waitUntil {
      guard
        let state = runtime.fileTreeRuntimeStore.model(
          for: runtime.workspaceTabStore.selectedTabID)?.state,
        state.filters.showHiddenDotfiles,
        state.expandedEntryIDs == ["Sources"],
        case .loaded(let listing, _) = state.directoryStates[child.path]
      else {
        return false
      }
      return listing.entries.map(\.name).contains(".hidden-child")
    }
    XCTAssertTrue(reloadedExpandedChild)
  }

  func testFileTreeDirectoryOpenPreviewTogglesExpansionInsteadOfOpeningPreviewPane() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(child.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      0
    )
    XCTAssertEqual(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
        .expandedEntryIDs,
      ["Sources"]
    )
  }

  func testFileTreeDirectoryOpenPreviewLoadsChildrenWithoutReplacingRootListing() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview"))
    )

    let directoryPaths = await waitForDirectoryPaths(loader, count: 2)
    XCTAssertEqual(directoryPaths, [directory.path, child.path])
    let state = try XCTUnwrap(
      runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state)
    XCTAssertEqual(state.expandedEntryIDs, ["Sources"])
    XCTAssertNotNil(state.directoryStates[directory.path])
    XCTAssertNotNil(state.directoryStates[child.path])
    XCTAssertEqual(state.directoryState.requestIdentity?.directoryPath, directory.path)
  }

  func testStaleChildListingResultIsDiscardedByDirectoryRequestIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)

    let rootLoad = Task { @MainActor in await runtime.reconcileFileTreeRuntimes() }
    let receivedRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let rootRequest = try XCTUnwrap(receivedRootRequest)
    await loader.finish(
      rootRequest,
      state: loadedState(for: rootRequest, childName: "Sources", kind: .directory)
    )
    _ = await rootLoad.value

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview"))
    )
    let receivedFirstChildRequest = await loader.waitForRequest(directoryPath: child.path)
    let firstChildRequest = try XCTUnwrap(receivedFirstChildRequest)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    let receivedSecondChildRequest = await loader.waitForRequest(
      directoryPath: child.path,
      excluding: firstChildRequest.requestID
    )
    let secondChildRequest = try XCTUnwrap(receivedSecondChildRequest)

    await loader.finish(
      firstChildRequest,
      state: loadedState(for: firstChildRequest, childName: "stale.txt")
    )
    await loader.finish(
      secondChildRequest,
      state: loadedState(for: secondChildRequest, childName: "fresh.txt")
    )

    let loadedFreshChild = await waitUntil {
      guard
        case .loaded(let listing, let identity) = runtime.fileTreeRuntimeStore
          .model(for: runtime.workspaceTabStore.selectedTabID)?.state.directoryStates[child.path]
      else {
        return false
      }
      return identity.requestID == secondChildRequest.requestID
        && listing.entries.map(\.name) == ["fresh.txt"]
    }
    XCTAssertTrue(loadedFreshChild)
  }

  func testFileTreeRootHeaderCarriesLastTerminalLikePaneTitleAndIndex() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let pane = PaneContentRecord(
      id: paneID,
      displayIndex: 3,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: directory.path,
        titleMetadata: TerminalTitleMetadata(programTitle: "zsh")
      ),
      fallbackTitle: "Terminal"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(paneID, with: pane, in: tabID)
    else {
      return XCTFail("Expected terminal pane replacement")
    }

    await runtime.reconcileFileTreeRuntimes()

    let rootContext = try XCTUnwrap(
      runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(rootContext.sourcePaneTitle, "zsh")
    XCTAssertEqual(rootContext.sourcePaneIndex, 3)
  }

  func testFileTreeOpenPreviewAcceptsRelativePathWithRootPath() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "file_tree.open_preview",
        payload: ["path": .string("README.md"), "root_path": .string(directory.path)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1
    )
  }

  func testFileTreeActionsUnavailableWhenFilesPanelInactiveOrRemote() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pasteboard = RecordingPasteboard()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { pasteboard.copy($0) },
      defaultTerminalCWD: directory.path
    )
    await runtime.reconcileFileTreeRuntimes()

    let inactive = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string(directory.path)]),
      context: runtime.currentActionContext()
    )

    guard case .unavailable(let unavailable) = inactive else {
      return XCTFail("Expected inactive Files panel to be unavailable")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "inactive_file_tree_panel")
    XCTAssertTrue(pasteboard.values.isEmpty)
  }

  func testFileTreeOpenPreviewStartsPreviewWatcherThroughDispatchReconcile() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("preview.txt")
    try "Preview".write(to: file, atomically: true, encoding: .utf8)
    let order = RuntimeFileWatchOrderRecorder()
    let watcher = RuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(file.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview"))
    )

    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let started = await watcher.waitForStartedCount(2)
    XCTAssertTrue(
      started.contains {
        guard case .previewPane(let scope) = $0 else {
          return false
        }
        return scope.paneID == previewPane.id && scope.watchedFilePath == file.path
      })
  }

  func testFilesWatcherRoutesAgainstChildDirectoryLoadedAfterWatcherStart() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let order = RuntimeFileWatchOrderRecorder()
    let loader = RecordingFileTreeLoader()
    let watcher = RuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let started = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(started.last)

    let pathsBeforeOpen = await loader.directoryPaths().count
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.open_preview", payload: ["path": .string(child.path)]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview"))
    )
    let pathsAfterOpen = await waitForDirectoryPaths(loader, count: pathsBeforeOpen + 1)
    XCTAssertEqual(pathsAfterOpen.last, child.path)

    try await watcher.emit(
      .changed,
      changedPaths: [child.appendingPathComponent("Created.swift").path],
      scope: scope
    )
    let pathsAfterWatch = await waitForDirectoryPaths(loader, count: pathsBeforeOpen + 2)
    XCTAssertEqual(pathsAfterWatch.last, child.path)
  }

  func testWatcherTreeRefreshFailureFromRuntimeModelRecordsWatcherDiagnostics() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: database)
    let traceLines = TraceLineSink()
    let loader = SucceedTwiceThenFailFileTreeLoader()
    let order = RuntimeFileWatchOrderRecorder()
    let watcher = RuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let started = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(started.last)

    try await watcher.emit(
      .changed,
      changedPaths: [directory.appendingPathComponent("Changed.swift").path],
      scope: scope
    )
    await runtime.drainFileWatchRefreshCoordinator()

    let events = try activityStore.recent(limit: 10)
    XCTAssertTrue(events.contains { $0.draft.eventType == "file_tree.watcher.refresh_failed" })
    XCTAssertTrue(traceLines.contains(#""name":"file.watch.refresh_failed""#))
  }

  func testFilesWatchersStartAfterVisibleSelectedRootRefreshAndStopWhenHiddenOrBackgrounded()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let order = RuntimeFileWatchOrderRecorder()
    let loader = OrderedFileTreeLoader(order: order)
    let watcher = RuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) },
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )

    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let initialStartedScopes = await watcher.startedScopes()
    XCTAssertTrue(initialStartedScopes.isEmpty)

    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: "tab-1")
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()

    let firstStart = await watcher.waitForStartedCount(1)
    XCTAssertEqual(
      firstStart.last,
      try LocalFileWatchScope.treeRoot(
        workspaceID: WorkspaceStore.defaultWorkspaceID,
        workspaceTabID: "tab-1",
        rootPath: directory.path,
        sourcePaneContentID: "pane-1"
      ))
    let orderedEvents = await order.events()
    XCTAssertEqual(
      Array(orderedEvents.suffix(2)),
      ["tree:\(directory.path)", "watch:tree:\(directory.path)"]
    )

    XCTAssertEqual(runtime.workspaceTabStore.createTab(), .created("tab-2"))
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let firstStop = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(firstStop.count, 1)

    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: "tab-2")
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let secondStart = await watcher.waitForStartedCount(2)
    XCTAssertEqual(secondStart.count, 2)

    runtime.workspaceTabStore.toggleSidebarMode(.files, for: "tab-2")
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let secondStop = await watcher.waitForStoppedCount(2)
    XCTAssertEqual(secondStop.count, 2)
  }

  private func appendNonTerminalPane(
    _ kind: PaneKind,
    to surface: BonsplitWorkspaceTabSurface,
    in runtime: IbudoRuntime
  ) throws -> PaneContentID {
    let paneID = PaneContentID("pane-\(kind.rawValue)")
    let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "\(UUID().uuidString).txt")
    try "preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let context =
      kind == .filePreview
      ? try FilePreviewPaneContext(location: LocalFileLocation(path: fileURL.path)) : nil
    guard
      let tabID = Optional(runtime.workspaceTabStore.selectedTabID),
      let selectedTab = runtime.workspaceTabStore.selectedTab
    else {
      XCTFail("Expected selected tab")
      return paneID
    }
    let previousPaneIDs = Set(selectedTab.paneContents.map(\.id))
    guard surface.performSplitRight(targetPaneContentID: "pane-1") == .succeeded else {
      XCTFail("Expected split to apply for \(kind)")
      return paneID
    }
    guard
      let splitPane = runtime.workspaceTabStore.selectedTab?.paneContents.first(where: {
        !previousPaneIDs.contains($0.id)
      })
    else {
      XCTFail("Expected split pane for \(kind)")
      return paneID
    }
    let pane = PaneContentRecord(
      id: splitPane.id,
      displayIndex: splitPane.displayIndex,
      kind: kind,
      filePreviewContext: context,
      fallbackTitle: kind.rawValue
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        splitPane.id, with: pane, in: tabID)
    else {
      XCTFail("Expected replacement for \(kind)")
      return splitPane.id
    }
    return splitPane.id
  }

  func testFileSearchRuntimeReconcilesAfterSelectedFileTreeRoot() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    do {
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: nil,
        database: database,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        defaultTerminalCWD: directory.path
      )

      await runtime.reconcileFileTreeRuntimes()
      let tabID = runtime.workspaceTabStore.selectedTabID
      let fileTreeRoot = try XCTUnwrap(
        runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext)
      let snapshot = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)

      XCTAssertEqual(snapshot?.root.rootPath, fileTreeRoot.rootPath)
      XCTAssertEqual(snapshot?.root.rootGeneration, fileTreeRoot.contextGeneration)
      XCTAssertEqual(snapshot?.records.map(\.relativePath), ["README.md"])
      runtime.fileSearchRuntimeStore.stop()
    }
    try? database.close()
    try? FileManager.default.removeItem(at: databaseURL)
  }

  func testFileTreePanelSearchQueryUpdatesSelectedRootSnapshot() async throws {
    let directory = try runtimeTemporaryDirectory()
    let readme = directory.appendingPathComponent("README.md")
    let hidden = directory.appendingPathComponent(".secret")
    try "readme".write(to: readme, atomically: true, encoding: .utf8)
    try "secret".write(to: hidden, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    do {
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: nil,
        database: database,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        defaultTerminalCWD: directory.path
      )

      await runtime.reconcileFileTreeRuntimes()
      let tabID = runtime.workspaceTabStore.selectedTabID
      _ = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
      let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: false),
        expectedIdentity: identity
      )
      var snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime,
        tabID: tabID,
        query: "read"
      )

      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), ["README.md"])
      XCTAssertEqual(
        runtime.fileTreePanelSearchSnapshot()?.results.map(\.record.relativePath),
        [
          "README.md"
        ])
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.rawText, "read")
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.includeHidden, false)

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "secret", includeHidden: false, includeStaticNoise: false),
        expectedIdentity: identity
      )
      snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime, tabID: tabID, query: "secret")
      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), [])

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "secret", includeHidden: true, includeStaticNoise: false),
        expectedIdentity: identity
      )
      snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime,
        tabID: tabID,
        query: "secret",
        includeHidden: true
      )
      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), [])
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.rawText, "secret")
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.includeHidden, true)

      runtime.fileSearchRuntimeStore.stop()
    }
    try? database.close()
    try? FileManager.default.removeItem(at: databaseURL)
  }

  func testFileTreePanelSearchQueryRequiresExactExpectedIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    try "readme".write(
      to: directory.appendingPathComponent("README.md"),
      atomically: true,
      encoding: .utf8
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )

    await runtime.reconcileFileTreeRuntimes()
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
    let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)
    let staleIdentities = [
      FileTreePanelSearchIdentity(
        workspaceID: "stale-workspace",
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: "stale-tab",
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath + "/stale",
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: "stale-pane",
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration.next()
      ),
    ]

    for staleIdentity in staleIdentities {
      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "stale"),
        expectedIdentity: staleIdentity
      )
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.normalizedText, "")
    }

    runtime.updateFileTreePanelSearchQuery(
      FileSearchQuery(rawText: "read"),
      expectedIdentity: identity
    )
    let snapshot = await waitForFileSearchQuerySnapshot(
      runtime: runtime,
      tabID: tabID,
      query: "read"
    )
    XCTAssertEqual(snapshot?.query.normalizedText, "read")
  }
}

private func localProvider(workingDirectory: String) -> NvimTerminalContextProviderSnapshot {
  NvimTerminalContextProviderSnapshot(
    status: .available,
    workingDirectory: workingDirectory,
    instanceID: UUID().uuidString,
    lastSeenAt: Date(),
    staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
  )
}

private func loadedState(
  for request: LocalFileTreeListRequest,
  childName: String,
  kind: FileTreeEntryKind = .file
) -> FileTreeDirectoryState {
  let entry = try! FileTreeEntry(
    rootPath: request.rootPath,
    absolutePath: URL(fileURLWithPath: request.rootPath).appendingPathComponent(childName).path,
    kind: kind
  )
  let identity = try! FileTreeRequestIdentity(
    workspaceID: request.workspaceID,
    workspaceTabID: request.workspaceTabID,
    panelMode: request.panelMode,
    rootPath: request.rootPath,
    directoryPath: request.directoryPath,
    sourcePaneContentID: request.sourcePaneContentID,
    contextGeneration: request.contextGeneration,
    requestID: request.requestID
  )
  return .loaded(
    FileTreeDirectoryListing(entries: [entry], isLimited: false, totalEntryCount: 1), identity)
}

private func loadedState(
  for request: LocalFileTreeListRequest,
  entries: [FileTreeEntry]
) -> FileTreeDirectoryState {
  let identity = try! FileTreeRequestIdentity(
    workspaceID: request.workspaceID,
    workspaceTabID: request.workspaceTabID,
    panelMode: request.panelMode,
    rootPath: request.rootPath,
    directoryPath: request.directoryPath,
    sourcePaneContentID: request.sourcePaneContentID,
    contextGeneration: request.contextGeneration,
    requestID: request.requestID
  )
  return .loaded(
    FileTreeDirectoryListing(entries: entries, isLimited: false, totalEntryCount: entries.count),
    identity
  )
}

@MainActor
private func fileTreeRuntimeModel(
  rootPath: String,
  loader: SuspendedFileTreeLoader
) -> FileTreeRuntimeModel {
  let model = FileTreeRuntimeModel(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    loader: { request in await loader.load(request) },
    traceRecorder: nil
  )
  model.retarget(
    FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: nil,
      sourcePaneIndex: nil,
      rootPath: rootPath,
      providerGeneration: 1
    )
  )
  return model
}

private func fileTreeTarget(rootPath: String) -> FileTreeRuntimeTarget {
  FileTreeRuntimeTarget(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    sourcePaneContentID: "pane-1",
    sourcePaneTitle: nil,
    sourcePaneIndex: nil,
    rootPath: rootPath,
    providerGeneration: 1
  )
}

private func loadedEntryNames(in state: FileTreeDirectoryState?) -> [String]? {
  guard case .loaded(let listing, _) = state else {
    return nil
  }
  return listing.entries.map(\.name)
}

@MainActor
private func assertRuntimeUnavailableState(
  for cwd: String,
  is reason: FileTreeUnavailableReason,
  file: StaticString = #filePath,
  line: UInt = #line
) async throws {
  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: StorageTestFixture.migratedDatabase(),
    runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
    copyToPasteboard: { _ in },
    defaultTerminalCWD: cwd
  )

  await runtime.reconcileFileTreeRuntimes()

  XCTAssertEqual(
    runtime.fileTreeRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?.state
      .directoryState,
    .unavailable(reason),
    file: file,
    line: line
  )
}

private actor RecordingFileTreeLoader {
  private(set) var requests: [LocalFileTreeListRequest] = []

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    requests.append(request)
    return LocalFileTreeListResult(
      identity: request.identity,
      state: loadedState(for: request, childName: "root.txt"),
      diagnostics: diagnostics(for: request, state: .loaded)
    )
  }

  func rootPaths() -> [String] {
    requests.map(\.rootPath)
  }

  func directoryPaths() -> [String] {
    requests.map(\.directoryPath)
  }
}

private actor OrderedFileTreeLoader {
  private let order: RuntimeFileWatchOrderRecorder

  init(order: RuntimeFileWatchOrderRecorder) {
    self.order = order
  }

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    await order.record("tree:\(request.directoryPath)")
    return LocalFileTreeListResult(
      identity: request.identity,
      state: loadedState(for: request, childName: "root.txt"),
      diagnostics: diagnostics(for: request, state: .loaded)
    )
  }
}

private actor SucceedTwiceThenFailFileTreeLoader {
  private var requestCount = 0

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    requestCount += 1
    guard let identity = request.identity else {
      return LocalFileTreeListResult(
        identity: nil,
        state: .unavailable(.invalidPath),
        diagnostics: diagnostics(for: request, state: .unavailable)
      )
    }
    let state: FileTreeDirectoryState =
      requestCount <= 2
      ? loadedState(for: request, childName: "root.txt")
      : .failed(.failedListing, identity)
    return LocalFileTreeListResult(
      identity: identity,
      state: state,
      diagnostics: diagnostics(
        for: request,
        state: requestCount <= 2 ? .loaded : .failed
      )
    )
  }
}

private actor RuntimeFileWatchOrderRecorder {
  private var recordedEvents: [String] = []

  func record(_ event: String) {
    recordedEvents.append(event)
  }

  func events() -> [String] {
    recordedEvents
  }
}

private actor RuntimeFileWatchStarter {
  private let order: RuntimeFileWatchOrderRecorder
  private var started: [LocalFileWatchScope] = []
  private var stopped: [LocalFileWatchScope] = []
  private var continuations: [LocalFileWatchScope: AsyncStream<LocalFileWatchItem>.Continuation] =
    [:]

  init(order: RuntimeFileWatchOrderRecorder) {
    self.order = order
  }

  func start(_ scope: LocalFileWatchScope) async -> any LocalFileWatchSubscription {
    let stream = AsyncStream<LocalFileWatchItem> { continuation in
      continuations[scope] = continuation
    }
    started.append(scope)
    await order.record("watch:\(scope.runtimeTestDescription)")
    return RuntimeRecordingLocalFileWatchSubscription(scope: scope, stream: stream) {
      [weak self] scope in
      Task {
        await self?.stop(scope)
      }
    }
  }

  func startedScopes() -> [LocalFileWatchScope] {
    started
  }

  func waitForStartedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if started.count >= count {
        return started
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return started
  }

  func waitForStoppedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if stopped.count >= count {
        return stopped
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return stopped
  }

  func emit(
    _ kind: LocalFileWatchEventKind,
    changedPaths: [String],
    scope: LocalFileWatchScope
  ) async throws {
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: kind,
      changedPaths: changedPaths,
      generation: .initial
    )
    continuations[scope]?.yield(.event(event))
  }

  private func stop(_ scope: LocalFileWatchScope) {
    stopped.append(scope)
    continuations[scope]?.finish()
    continuations[scope] = nil
  }
}

private final class RuntimeRecordingLocalFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<LocalFileWatchItem>
  private let scope: LocalFileWatchScope
  private let stopHandler: @Sendable (LocalFileWatchScope) -> Void

  init(
    scope: LocalFileWatchScope,
    stream: AsyncStream<LocalFileWatchItem>,
    stopHandler: @escaping @Sendable (LocalFileWatchScope) -> Void
  ) {
    self.scope = scope
    self.stopHandler = stopHandler
    self.items = stream
  }

  func stop() {
    stopHandler(scope)
  }
}

extension LocalFileWatchScope {
  fileprivate var runtimeTestDescription: String {
    switch self {
    case .treeRoot(let scope):
      return "tree:\(scope.rootPath)"
    case .previewPane(let scope):
      return "preview:\(scope.paneID.rawValue):\(scope.watchedFilePath)"
    }
  }
}

private final class RecordingPasteboard: @unchecked Sendable {
  private(set) var values: [String] = []

  func copy(_ value: String) -> Bool {
    values.append(value)
    return true
  }
}

private final class RecordingFileTreeExternalAdapters: @unchecked Sendable {
  private let revealResult: Bool
  private let openResult: Bool
  private(set) var revealedPaths: [String] = []
  private(set) var openedPaths: [String] = []

  init(revealResult: Bool, openResult: Bool) {
    self.revealResult = revealResult
    self.openResult = openResult
  }

  func reveal(_ url: URL) -> Bool {
    revealedPaths.append(url.path)
    return revealResult
  }

  func open(_ url: URL) -> Bool {
    openedPaths.append(url.path)
    return openResult
  }
}

private actor SuspendedFileTreeLoader {
  private struct Pending {
    var request: LocalFileTreeListRequest
    var continuation: CheckedContinuation<LocalFileTreeListResult, Never>
  }

  private var pending: [Pending] = []

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    await withCheckedContinuation { continuation in
      pending.append(Pending(request: request, continuation: continuation))
    }
  }

  func waitForRequest(rootPath: String) async -> LocalFileTreeListRequest? {
    for _ in 0..<100 {
      if let request = pending.first(where: { $0.request.rootPath == rootPath })?.request {
        return request
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return nil
  }

  func waitForRequest(
    directoryPath: String,
    excluding requestID: FileTreeRequestID? = nil
  ) async -> LocalFileTreeListRequest? {
    for _ in 0..<100 {
      if let request = pending.first(where: {
        $0.request.directoryPath == directoryPath && $0.request.requestID != requestID
      })?.request {
        return request
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return nil
  }

  func pendingRequest(
    directoryPath: String,
    excluding requestID: FileTreeRequestID? = nil
  ) -> LocalFileTreeListRequest? {
    pending.first(where: {
      $0.request.directoryPath == directoryPath && $0.request.requestID != requestID
    })?.request
  }

  func finish(_ request: LocalFileTreeListRequest, state: FileTreeDirectoryState) {
    guard let index = pending.firstIndex(where: { $0.request == request }) else {
      return
    }
    let pendingRequest = pending.remove(at: index)
    pendingRequest.continuation.resume(
      returning: LocalFileTreeListResult(
        identity: request.identity,
        state: state,
        diagnostics: diagnostics(for: request, state: .loaded)
      )
    )
  }
}

private actor SuspendedFileSearchCachedSearcher {
  private var starts = 0
  private var continuation: CheckedContinuation<Void, Never>?

  func search(
    root: FileSearchRootIdentity,
    query: FileSearchQuery
  ) async -> FileSearchQueryResult {
    starts += 1
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
    return FileSearchQueryResult(
      root: root,
      query: query,
      results: []
    )
  }

  func waitForStartCount(_ count: Int) async {
    for _ in 0..<100 where starts < count {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  func startCount() -> Int {
    starts
  }

  func finish() {
    continuation?.resume()
    continuation = nil
  }
}

private func diagnostics(
  for request: LocalFileTreeListRequest,
  state: LocalFileTreeResultState
) -> LocalFileTreeDiagnostics {
  LocalFileTreeDiagnostics(
    request: request,
    returnedRowCount: 1,
    totalEntryCount: 1,
    rowLimit: FileTreePolicy.defaultRowLimit,
    isLimited: false,
    resultState: state,
    executedOnMainThread: false
  )
}

private func presentationPanelState(
  rootPath: String,
  entries: [FileTreeEntry] = []
) throws -> FileTreePanelState {
  let context = try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    rootPath: rootPath,
    sourcePaneContentID: "pane-1"
  )
  let identity = try FileTreeRequestIdentity(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    panelMode: .files,
    rootPath: rootPath,
    directoryPath: rootPath,
    sourcePaneContentID: "pane-1",
    contextGeneration: .initial,
    requestID: "presentation-request"
  )
  let directoryState = FileTreeDirectoryState.loaded(
    FileTreeDirectoryListing(
      entries: entries,
      isLimited: false,
      totalEntryCount: entries.count
    ),
    identity
  )
  return FileTreePanelState(
    rootContext: context,
    directoryState: directoryState,
    directoryStates: [rootPath: directoryState]
  )
}

private func presentationSearchSnapshot(
  rootPath: String,
  status: FileSearchIndexStatus,
  query: FileSearchQuery,
  results: [FileSearchResult]
) throws -> FileTreePanelSearchSnapshot {
  FileTreePanelSearchSnapshot(
    identity: FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: rootPath,
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    ),
    status: status,
    query: query,
    results: results
  )
}

private func presentationSearchResult(
  rootPath: String,
  absolutePath: String
) throws -> FileSearchResult {
  try FileSearchResult(
    record: FileSearchRecord(
      rootPath: rootPath,
      absolutePath: absolutePath,
      kind: .file
    ),
    score: 100
  )
}

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  for _ in 0..<50 {
    if await predicate() {
      return true
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await predicate()
}

private func waitForRootPaths(
  _ loader: RecordingFileTreeLoader,
  count: Int
) async -> [String] {
  for _ in 0..<50 {
    let paths = await loader.rootPaths()
    if paths.count >= count {
      return paths
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await loader.rootPaths()
}

private func waitForDirectoryPaths(
  _ loader: RecordingFileTreeLoader,
  count: Int
) async -> [String] {
  for _ in 0..<50 {
    let paths = await loader.directoryPaths()
    if paths.count >= count {
      return paths
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await loader.directoryPaths()
}

@MainActor
private func waitForFileSearchSnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID
) async -> FileSearchRuntimeSnapshot? {
  for _ in 0..<100 {
    if let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID),
      !snapshot.records.isEmpty
    {
      return snapshot
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
}

@MainActor
private func waitForFileSearchQuerySnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID,
  query: String,
  includeHidden: Bool = false,
  includeStaticNoise: Bool = false
) async -> FileSearchRuntimeSnapshot? {
  for _ in 0..<100 {
    if let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID),
      snapshot.query.rawText == query,
      snapshot.query.includeHidden == includeHidden,
      snapshot.query.includeStaticNoise == includeStaticNoise,
      !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    {
      return snapshot
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
}

private func assertFileTreeFailure(
  _ result: ActionDispatchResult,
  code: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .failed(let failure) = result else {
    XCTFail("Expected file tree failure, got \(result)", file: file, line: line)
    return
  }
  XCTAssertEqual(failure.diagnostic.diagnosticCode, code, file: file, line: line)
}
