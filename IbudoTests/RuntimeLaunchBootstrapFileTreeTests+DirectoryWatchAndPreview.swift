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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.paneCreateServer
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
    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview }
        == true
    }
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1
    )
  }

  func testOwnerFileTreeOpenPreviewFollowsASymlinkWhoseTargetLeavesTheRoot() async throws {
    let directory = try runtimeTemporaryDirectory()
    let outside = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: outside)
    }
    let target = outside.appendingPathComponent("real.md")
    try "outside".write(to: target, atomically: true, encoding: .utf8)
    let link = directory.appendingPathComponent("link.md").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target.path)
    let resolvedOutside = try XCTUnwrap(realpath(outside.path, nil))
    defer { free(resolvedOutside) }
    let realOutside = String(cString: resolvedOutside)
    let directoryLink = directory.appendingPathComponent("dirlink").path
    try FileManager.default.createSymbolicLink(
      atPath: directoryLink, withDestinationPath: outside.path)
    // Production reads the tree through the owner's server, whose stat refuses the link.
    let owner = FilesOwnerFixture(replies: [], files: [realOutside + "/real.md": "outside"])
    await owner.addEscapingLink(link, to: realOutside + "/real.md")
    await owner.addEscapingLink(directoryLink, to: realOutside, kind: "directory")
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .serverBackedFixture(
        server: ServerFilesService(client: ServerServiceClient(transport: owner))),
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    _ = runtime.paneCreateServer
    _ = runtime.workspaceTabStore.showSidebarMode(
      PanelModeID.files, for: runtime.workspaceTabStore.selectedTabID)
    await runtime.reconcileFileTreeRuntimes()

    // A link to a folder stays closed: one stat, one resolve, no second stat, no preview.
    let folderResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "file_tree.open_preview",
        payload: ["path": .string(directoryLink), "root_path": .string(directory.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      folderResult, .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview")))
    for _ in 0..<300 {
      if await owner.fileRequests.contains("files.resolve") { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    try await Task.sleep(for: .milliseconds(300))
    let folderRequests = await owner.fileRequests
    XCTAssertEqual(folderRequests.filter { $0 == "files.resolve" }.count, 1)
    XCTAssertEqual(folderRequests.filter { $0 == "files.stat" }.count, 1)
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "file_tree.open_preview",
        payload: ["path": .string(link), "root_path": .string(directory.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_tree.open_preview")))
    var preview: PaneContentRecord?
    for _ in 0..<300 where preview == nil {
      preview = runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
      if preview == nil { try await Task.sleep(for: .milliseconds(10)) }
    }
    let opened = try XCTUnwrap(preview)
    XCTAssertEqual(opened.filePreviewContext?.location.path, realOutside + "/real.md")
    XCTAssertEqual(opened.filePreviewContext?.location.rootPath, realOutside)
  }

  func testFileTreeActionsUnavailableWhenFilesPanelInactiveOrRemote() async throws {
    let directory = try runtimeTemporaryDirectory()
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
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    _ = runtime.paneCreateServer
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

    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview }
        == true
    }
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
      filesServices: .localFixture,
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

  func testDirectoryReplacementRefreshesExpandedDescendantWithUnchangedPath() async throws {
    let fixture = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixture) }
    let root = fixture.appendingPathComponent("Root")
    let sources = root.appendingPathComponent("Sources")
    let nested = sources.appendingPathComponent("Nested")
    let replacement = fixture.appendingPathComponent("Replacement")
    let replacementNested = replacement.appendingPathComponent("Nested")
    for folder in [nested, replacementNested] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data().write(to: nested.appendingPathComponent("old.txt"))
    try Data().write(to: replacementNested.appendingPathComponent("new.txt"))
    let watcher = RuntimeFileWatchStarter(order: RuntimeFileWatchOrderRecorder())
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      defaultTerminalCWD: root.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let started = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(started.last)
    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    model.toggleExpansion("Sources")
    await model.loadOpenedDirectory(path: sources.path)
    model.toggleExpansion("Sources/Nested")
    await model.loadOpenedDirectory(path: nested.path)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[nested.path]), ["old.txt"])

    try FileManager.default.moveItem(at: sources, to: fixture.appendingPathComponent("Original"))
    try FileManager.default.moveItem(at: replacement, to: sources)
    try await watcher.emit(
      .directoryChanges, changedPaths: [root.path, sources.path],
      invalidatedDirectories: [sources.path], scope: scope)
    let refreshed = await waitUntil {
      loadedEntryNames(in: model.state.directoryStates[nested.path]) == ["new.txt"]
    }
    XCTAssertTrue(refreshed)
    XCTAssertEqual(model.state.expandedEntryIDs, ["Sources", "Sources/Nested"])
  }

  func testWatchRescanInvalidatesFilesPresentationOnlyWhenRowsChange() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let watcher = RuntimeFileWatchStarter(order: RuntimeFileWatchOrderRecorder())
    let trace = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    await runtime.reconcileGitFocusedRepoRuntime()
    let scopes = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(scopes.last)
    // A same-target reconcile can return while startup's discovery is still in flight.
    let initialGitDiscoverySettled = await waitUntil {
      let model = runtime.gitFocusedRepoRuntimeStore.model(for: tabID)
      guard case .unavailable(let discovery)? = model?.state else { return false }
      return discovery.requestID != nil
    }
    guard initialGitDiscoverySettled else {
      return XCTFail("Initial Git discovery did not finish for the empty directory")
    }
    let initialIndexSettled = await waitUntil {
      !runtime.fileSearchRuntimeStore.hasActivePresentationWork(for: tabID)
    }
    XCTAssertTrue(initialIndexSettled)
    trace.clear()

    let tree = FileTreePublicationProbe { _ = runtime.fileTreePanelPresentation() }
    let search = FileTreePublicationProbe {
      _ = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
    }
    let git = FileTreePublicationProbe {
      _ = runtime.gitFocusedRepoRuntimeStore.model(for: tabID)?.state
      _ = nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
    }
    let context = FileTreePublicationProbe {
      _ = runtime.activeActionContext(focusedWindowID: "main-window")
    }
    try await watcher.emit(.rescan, changedPaths: [directory.path], scope: scope)
    let refreshed = await waitUntil { trace.contains(#""name":"file.watch.refresh_completed""#) }
    XCTAssertTrue(refreshed)
    await runtime.drainFileWatchRefreshCoordinator()
    XCTAssertEqual(tree.invalidations, 0, "An unchanged rescan invalidated Files presentation")
    XCTAssertEqual(search.invalidations, 0, "A paced watch event invalidated search state")

    await runtime.reconcileFileTreeRuntimes()
    XCTAssertTrue(trace.contains(#""reconciliation.disposition":"reused""#))
    XCTAssertEqual(tree.invalidations, 0, "An unchanged reconcile invalidated Files presentation")
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.activeActionContext(focusedWindowID: "main-window")
    XCTAssertEqual(search.invalidations, 0, "Reusing the search snapshot invalidated search state")
    XCTAssertEqual(git.invalidations, 0, "Stable Git reconcile invalidated Git state")
    XCTAssertEqual(context.invalidations, 0, "Stable terminal context invalidated its dependencies")

    let changed = FileTreePublicationProbe { _ = runtime.fileTreePanelPresentation() }
    let file = directory.appendingPathComponent("new.txt")
    try Data().write(to: file)
    try await watcher.emit(.rescan, changedPaths: [file.path], scope: scope)
    let updated = await waitUntil {
      FileTreePanelModel(presentation: runtime.fileTreePanelPresentation()).visibleRows
        .map(\.entry.name) == ["new.txt"]
    }
    XCTAssertTrue(updated, "A watched file appeared after the one-second test window")
    XCTAssertEqual(changed.invalidations, 1)
  }

  func testWatcherTreeRefreshFailureFromRuntimeModelRecordsWatcherDiagnostics() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = InMemoryActivityEventSink()
    let loader = SucceedTwiceThenFailFileTreeLoader()
    let order = RuntimeFileWatchOrderRecorder()
    let watcher = RuntimeFileWatchStarter(order: order)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: database,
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
      filesServices: .localFixture,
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

  func testClosedPanelIndexRequestWatchesRootAndExternalChangesReachSearch() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let readme = directory.appendingPathComponent("README.md")
    try "readme".write(to: readme, atomically: true, encoding: .utf8)
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = .milliseconds(1)
    defer { FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = nil }
    let watcher = RuntimeFileWatchStarter(order: RuntimeFileWatchOrderRecorder())
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )
    defer { runtime.fileSearchRuntimeStore.stop() }
    let tabID = runtime.workspaceTabStore.selectedTabID

    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()
    let beforeRequest = await watcher.startedScopes()
    XCTAssertTrue(beforeRequest.isEmpty, "Closed panel, no index request: nothing is watched.")

    let initial = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
    let initialPaths = await runtime.fileSearchRuntimeStore.recordsForTesting(tabID)
    XCTAssertNotNil(initial)
    XCTAssertEqual(initialPaths.map(\.relativePath), ["README.md"])
    let started = await watcher.waitForStartedCount(1)
    let scope = try XCTUnwrap(started.first)
    XCTAssertEqual(started.count, 1)

    // The first event reports the state the scan read; the changes after it reach the index.
    try await watcher.emit(.rescan, changedPaths: [directory.path], scope: scope)
    let created = directory.appendingPathComponent("created.txt")
    try "new".write(to: created, atomically: true, encoding: .utf8)
    try await watcher.emit(.created, changedPaths: [created.path], scope: scope)
    let sawCreate = await waitForIndexedPaths(runtime: runtime, tabID: tabID) {
      $0 == ["README.md", "created.txt"]
    }
    XCTAssertTrue(sawCreate)

    try FileManager.default.removeItem(at: readme)
    try await watcher.emit(.removed, changedPaths: [readme.path], scope: scope)
    let sawDelete = await waitForIndexedPaths(runtime: runtime, tabID: tabID) {
      $0 == ["created.txt"]
    }
    XCTAssertTrue(sawDelete)
    let startedAfter = await watcher.startedScopes()
    XCTAssertEqual(startedAfter.count, 1)
  }

  private func waitForIndexedPaths(
    runtime: IbudoRuntime, tabID: WorkspaceTabID, matching: ([String]) -> Bool
  ) async -> Bool {
    for _ in 0..<1000 {
      if runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID) != nil {
        let paths = await runtime.fileSearchRuntimeStore.recordsForTesting(tabID)
          .map(\.relativePath).sorted()
        if matching(paths) { return true }
      }
      try? await Task.sleep(for: .milliseconds(3))
    }
    return false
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
    invalidatedDirectories: [String] = [],
    scope: LocalFileWatchScope
  ) async throws {
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: kind,
      changedPaths: changedPaths,
      invalidatedDirectories: invalidatedDirectories,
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

extension ForwardedFilesOwnershipTests {
  func testForwardedWatchKeepsIdenticalListingQuiet() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/existing.txt": "owner"])
    await owner.notifyFileChange()
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    defer { local.remoteServers.activateLocal() }
    let shown = graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }

    func waitForListings(_ count: Int) async throws -> Bool {
      for _ in 0..<100 {
        if await owner.fileRequests.filter({ $0 == "files.list" }).count >= count { return true }
        try await Task.sleep(for: .milliseconds(10))
      }
      return false
    }

    let baselineRequested = try await waitForListings(2)
    XCTAssertTrue(baselineRequested)
    let tree = FileTreePublicationProbe { _ = local.fileTreePanelPresentation() }
    await owner.notifyFileChange()
    let unchangedRequested = try await waitForListings(3)
    XCTAssertTrue(unchangedRequested)
    await owner.notifyFileChange()
    // The watch consumer reloads serially, so this request follows the unchanged reload.
    let followUpRequested = try await waitForListings(4)
    XCTAssertTrue(followUpRequested)
    XCTAssertEqual(tree.invalidations, 0, "An unchanged forwarded rescan invalidated Files")

    await owner.addFile("/repo/new.txt")
    await owner.notifyFileChange()
    let changed = await waitUntil {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .map(\.entry.name) == ["existing.txt", "new.txt"]
    }
    XCTAssertTrue(changed, "A watched owner file appeared after the one-second test window")
  }
}

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  await fileTreeWaitUntil(predicate)
}
