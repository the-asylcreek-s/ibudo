import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapFileTreeTests {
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID,
      workspaceTabID: tabID,
      paneContentID: newPaneID,
      paneKind: .terminal,
      resolvedAt: Date(),
      localCWD: directory.path,
      providerGeneration: 99,
      cwdSource: .shellReported
    )
    context.lastTerminalLikePane = TerminalLikeActionContext(
      id: newPaneID,
      localCWD: directory.path,
      resolvedTerminalContext: resolved
    )
    context.selectedPane = PaneActionContext(
      id: newPaneID, index: 1, kind: .terminal, title: "zsh", resolvedTerminalContext: resolved)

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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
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
      filesServices: .localFixture,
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

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  await fileTreeWaitUntil(predicate)
}
