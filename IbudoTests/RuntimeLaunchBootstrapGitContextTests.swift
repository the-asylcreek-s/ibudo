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
final class RuntimeLaunchBootstrapGitContextTests: XCTestCase {
  func testFreshRuntimeCreationSchedulesFocusedGitReconcileForSelectedTerminal() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)

    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.repoRoot == canonicalPath(repo)
    }

    XCTAssertTrue(resolved)
    XCTAssertEqual(
      runtime.currentActionContext().repo, RepoActionContext(root: canonicalPath(repo)))
  }

  func testLocalTerminalCWDInsideRepoResolvesCanonicalRepoRoot() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let subdirectory = repo.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    let runtime = try makeRuntime(defaultTerminalCWD: subdirectory.path)

    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, repo.resolvingSymlinksInPath().standardizedFileURL.path)
    XCTAssertEqual(context.pathKind, GitFocusedRepoPathKind.directory)
    XCTAssertEqual(context.localCWD, subdirectory.path)
    XCTAssertEqual(
      runtime.currentActionContext().repo,
      RepoActionContext(root: canonicalPath(repo))
    )
  }

  func testLocalTerminalCWDFileInsideRepoResolvesCanonicalRepoRoot() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let file = repo.appendingPathComponent("README.md", isDirectory: false)
    try "fixture".write(to: file, atomically: true, encoding: .utf8)
    let runtime = try makeRuntime(defaultTerminalCWD: file.path)

    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, canonicalPath(repo))
    XCTAssertEqual(context.pathKind, GitFocusedRepoPathKind.file)
    XCTAssertEqual(context.localCWD, file.path)
  }

  func testLocalTerminalCWDOutsideRepoProducesNoRepoState() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(defaultTerminalCWD: directory.path)

    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try unavailableReason(in: runtime), .notARepository)
    XCTAssertNil(runtime.currentActionContext().repo)
  }

  func testMissingLocalCWDProducesStructuredUnavailableState() async throws {
    let parent = try runtimeTemporaryDirectory()
    let missing = parent.appendingPathComponent("Missing", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let runtime = try makeRuntime(defaultTerminalCWD: missing.path)

    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try unavailableReason(in: runtime), .pathMissing)
    XCTAssertNil(runtime.currentActionContext().repo)
  }

  func testActionContextRepoIsNilForNoTerminalContext() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(defaultTerminalCWD: directory.path)

    try replaceSelectedPane(
      in: runtime,
      withKind: .browser,
      browserContext: BrowserPaneContext(currentURL: URL(string: "https://example.test"))
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try unavailableReason(in: runtime), .noTerminalContext)
    XCTAssertNil(runtime.currentActionContext().repo)
  }

  func testActionContextRepoIsNilForNoLocalCWD() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(defaultTerminalCWD: directory.path)

    try replaceSelectedPane(
      in: runtime,
      withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "")
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try unavailableReason(in: runtime), .noLocalCWD)
    XCTAssertNil(runtime.currentActionContext().repo)
  }

  func testSSHTerminalContextProducesRemoteUnavailableAndDoesNotCallResolver() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = RecordingGitFocusedResolver()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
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

    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try unavailableReason(in: runtime), .remoteGitUnavailable)
    XCTAssertNil(runtime.currentActionContext().repo)
    let paths = await resolver.paths()
    XCTAssertEqual(paths, [])
  }

  func testOpenChangesActionCreatesCapturedChangesPaneFromResolvedRepo() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path, lineSink: traceLines.enqueue)

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .changes
      })
    XCTAssertEqual(pane.changesContext?.repoRoot, canonicalPath(repo))
    XCTAssertEqual(pane.changesContext?.sourcePaneContentID, "pane-1")
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, pane.id)
    let trace = try parseTraceObject(
      from: traceLines.lines,
      named: "git.changes_pane.capture_succeeded"
    )
    let attributes = try XCTUnwrap(trace["attributes"] as? [String: Any])
    XCTAssertEqual(
      attributes["workspace.id"] as? String, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(
      attributes["workspace_tab.id"] as? String, runtime.workspaceTabStore.selectedTabID.rawValue)
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["panel.mode"] as? String, "git")
    XCTAssertEqual(attributes["cwd.source"] as? String, "requested")
    XCTAssertEqual(attributes["repo.root"] as? String, canonicalPath(repo))
    XCTAssertNotNil(attributes["request.id"] as? String)
    XCTAssertNotNil(attributes["context.generation"] as? Double)
    XCTAssertNil(attributes["diagnostic.code"])
    XCTAssertTrue(try runtime.activityEventStore.recent(limit: 10).isEmpty)
  }

  func testOpenChangesActionAppendsAndFocusesCapturedPaneThroughRegisteredSurface()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .changes
      })
    let surfacePaneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let surfaceTabID = try XCTUnwrap(surface.tabID(for: pane.id))
    XCTAssertEqual(pane.changesContext?.repoRoot, canonicalPath(repo))
    XCTAssertEqual(surface.controller.selectedTab(inPane: surfacePaneID)?.id, surfaceTabID)
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, surfacePaneID)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      pane.id
    )
  }

  func testOpenChangesActionUnavailableWithoutResolvedRepoDoesNotCreatePane() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(defaultTerminalCWD: directory.path, lineSink: traceLines.enqueue)

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.openChangesPaneFromFocusedGitContext(
      actionContext: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      GitActionResult.unavailable(
        ActionUnavailable(
          reason: "No resolved Git repository is available for the focused context.",
          diagnosticCode: "missing_resolved_git_context"
        ))
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .changes }.count,
      0
    )
    let trace = try parseTraceObject(
      from: traceLines.lines,
      named: "git.changes_pane.capture_unavailable"
    )
    let attributes = try XCTUnwrap(trace["attributes"] as? [String: Any])
    XCTAssertEqual(
      attributes["workspace.id"] as? String, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(
      attributes["workspace_tab.id"] as? String, runtime.workspaceTabStore.selectedTabID.rawValue)
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["panel.mode"] as? String, "git")
    XCTAssertEqual(attributes["cwd.source"] as? String, "requested")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_resolved_git_context")
    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(events.count, 1)
    let event = events[0].draft
    XCTAssertEqual(event.category, .git)
    XCTAssertEqual(event.eventType, "git.changes_pane.open.unavailable")
    XCTAssertEqual(event.actionID, "git.open_changes")
    XCTAssertEqual(event.diagnosticCode, "missing_resolved_git_context")
    XCTAssertEqual(event.context.scopeType, .panel)
    XCTAssertEqual(event.context.scopeID, "git")
  }

  func testRefreshFailedFocusedRepoPreservesSafeActionContextRepo() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)

    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    try replaceFocusedGitState(
      in: runtime,
      with: .refreshFailed(context: context, error: refreshFailedError())
    )

    XCTAssertEqual(
      runtime.currentActionContext().repo, RepoActionContext(root: canonicalPath(repo)))
  }

  func testOpenChangesActionCreatesPaneFromRefreshFailedRepoContext() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)

    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    try replaceFocusedGitState(
      in: runtime,
      with: .refreshFailed(context: context, error: refreshFailedError())
    )
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .changes
      })
    XCTAssertEqual(pane.changesContext?.repoRoot, canonicalPath(repo))
    XCTAssertTrue(try runtime.activityEventStore.recent(limit: 10).isEmpty)
  }

  func testExistingChangesPaneKeepsCapturedRepoAfterFocusedRepoMoves() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    let changesPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?.id)
    XCTAssertEqual(
      changesPane(in: runtime, paneID: changesPaneID)?.repoRoot, canonicalPath(firstRepo))

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: terminalPaneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))
    XCTAssertEqual(
      changesPane(in: runtime, paneID: changesPaneID)?.repoRoot, canonicalPath(firstRepo))
  }

  func testNonTerminalFocusDoesNotRetargetAwayFromLastTerminalLikeRepo() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let resolver = RecordingGitFocusedResolver()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: WorkspaceTabIDGenerator.deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))

    for kind in [PaneKind.browser, .filePreview, .changes, .capturedPanel] {
      let paneID = try appendNonTerminalPane(kind, to: surface, in: runtime)
      let focusResult = runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(paneID.rawValue)]
        ),
        context: runtime.currentActionContext()
      )
      XCTAssertEqual(
        focusResult,
        ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      )
      await runtime.reconcileGitFocusedRepoRuntime()
      XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))
    }

    _ = runtime.workspaceTabStore.showSidebarMode(PanelModeID.snippets, for: "tab-1")
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))
    let paths = await resolver.paths()
    XCTAssertEqual(paths, [repo.path])
  }

  func testComposerAndSidebarFocusDoNotRetargetAwayFromLastTerminalLikeRepo() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let resolver = RecordingGitFocusedResolver()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: WorkspaceTabIDGenerator.deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "composer.toggle"),
        context: runtime.currentActionContext()
      ),
      ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "composer.toggle"))
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))

    _ = runtime.workspaceTabStore.showSidebarMode(PanelModeID.files, for: "tab-1")
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .files)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))

    let paths = await resolver.paths()
    XCTAssertEqual(paths, [repo.path])
  }

  func testWorkspaceTabSwitchingPreservesSeparateGitContextState() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: WorkspaceTabIDGenerator.deterministic(prefix: "tab"),
      defaultTerminalCWD: firstRepo.path
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(firstRepo))

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext()
    )
    let secondPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path), for: secondPaneID)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(secondRepo))

    _ = runtime.workspaceTabStore.selectTab("tab-1")
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(firstRepo))
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.model(for: "tab-2")?.state.resolvedContext?.repoRoot,
      canonicalPath(secondRepo)
    )
  }

  func testWorkspaceTabSelectDispatchSchedulesGitReconcileFromLastTerminalLikePane() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: firstRepo.path
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(firstRepo))

    let createRequest = ActionRequest(id: "workspace_tab.create")
    let createResult = runtime.actionDispatcher.dispatch(
      createRequest,
      context: runtime.currentActionContext()
    )
    observeRuntimePostDispatch(runtime: runtime, request: createRequest, result: createResult)
    XCTAssertEqual(
      createResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )

    let secondTabID = runtime.workspaceTabStore.selectedTabID
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    let terminalPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == terminalPaneID }
    )
    try replacePane(
      terminalPaneID,
      in: runtime,
      with: PaneContentRecord(
        id: terminalPaneID,
        displayIndex: terminalPane.displayIndex,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: secondRepo.path),
        fallbackTitle: "terminal"
      )
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let previousPaneIDs = Set(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id) ?? [])
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: terminalPaneID), .succeeded)
    let browserPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        !previousPaneIDs.contains($0.id)
      }
    )
    let browserPaneID = browserPane.id
    try replacePane(
      browserPaneID,
      in: runtime,
      with: PaneContentRecord(
        id: browserPaneID,
        displayIndex: browserPane.displayIndex,
        kind: .browser,
        browserContext: BrowserPaneContext(currentURL: URL(string: "https://example.test")),
        fallbackTitle: "browser"
      )
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      browserPaneID
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID,
      terminalPaneID
    )

    let selectFirstRequest = ActionRequest(
      id: "workspace_tab.select",
      payload: ["workspace_tab_id": .string("tab-1")]
    )
    let selectFirstResult = runtime.actionDispatcher.dispatch(
      selectFirstRequest,
      context: runtime.currentActionContext()
    )
    observeRuntimePostDispatch(
      runtime: runtime,
      request: selectFirstRequest,
      result: selectFirstResult
    )
    XCTAssertEqual(
      selectFirstResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )

    let selectSecondRequest = ActionRequest(
      id: "workspace_tab.select",
      payload: ["workspace_tab_id": .string(secondTabID.rawValue)]
    )
    let selectSecondResult = runtime.actionDispatcher.dispatch(
      selectSecondRequest,
      context: runtime.currentActionContext()
    )
    observeRuntimePostDispatch(
      runtime: runtime,
      request: selectSecondRequest,
      result: selectSecondResult
    )

    XCTAssertEqual(
      selectSecondResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )
    let resolvedSecondRepo = await waitUntilGitContext {
      runtime.currentActionContext().repo?.root == canonicalPath(secondRepo)
    }
    XCTAssertTrue(resolvedSecondRepo)
  }

  func testStaleResolutionResultIsDiscarded() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let resolver = DeferredGitFocusedResolver()
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: WorkspaceTabIDGenerator.deterministic(prefix: "tab"),
      defaultTerminalCWD: firstRepo.path,
      lineSink: traceLines.enqueue,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    await resolver.waitForRequestCount(1)
    XCTAssertNil(runtime.currentActionContext().repo)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path), for: paneID)
    let secondTask = Task { @MainActor in await runtime.reconcileGitFocusedRepoRuntime() }
    await resolver.waitForRequestCount(2)

    await resolver.completeFirst(
      with: .resolved(
        root: canonicalPath(firstRepo),
        originalPath: firstRepo.path,
        pathKind: .repositoryRoot
      )
    )
    XCTAssertNotEqual(
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.repoRoot,
      canonicalPath(firstRepo)
    )
    XCTAssertNil(runtime.currentActionContext().repo)
    let staleTraceRecorded = await waitUntilGitContext {
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.focused_repo.stale_result_discarded\"")
      }
    }
    XCTAssertTrue(staleTraceRecorded)
    let staleTrace = try parseTraceObject(
      from: traceLines.lines,
      named: "git.focused_repo.stale_result_discarded"
    )
    let attributes = try XCTUnwrap(staleTrace["attributes"] as? [String: Any])
    XCTAssertEqual(
      attributes["workspace.id"] as? String, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, paneID.rawValue)
    XCTAssertEqual(attributes["cwd.path"] as? String, canonicalPath(firstRepo))
    XCTAssertEqual(attributes["cwd.source"] as? String, "requested")
    XCTAssertEqual(attributes["repo.root"] as? String, canonicalPath(firstRepo))
    XCTAssertEqual(attributes["context.generation"] as? Double, 2)
    XCTAssertNotNil(attributes["request.id"] as? String)
    XCTAssertNil(attributes["diagnostic.code"])

    await resolver.completeFirst(
      with: .resolved(
        root: canonicalPath(secondRepo),
        originalPath: secondRepo.path,
        pathKind: .repositoryRoot
      )
    )
    _ = await secondTask.value

    let resolvedSecond = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.repoRoot == canonicalPath(secondRepo)
    }
    XCTAssertTrue(resolvedSecond)
  }

  func testActionContextDoesNotExposeStaleRepoImmediatelyAfterTerminalRetarget() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    let outsideRepo = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
      try? FileManager.default.removeItem(at: outsideRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(firstRepo))

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    XCTAssertNil(runtime.currentActionContext().repo)
    XCTAssertEqual(
      runtime.openChangesPaneFromFocusedGitContext(actionContext: runtime.currentActionContext()),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: outsideRepo.path),
      for: paneID
    )
    XCTAssertNil(runtime.currentActionContext().repo)
    XCTAssertEqual(
      runtime.openChangesPaneFromFocusedGitContext(actionContext: runtime.currentActionContext()),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )

    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      )
    )
    XCTAssertNil(runtime.currentActionContext().repo)
    XCTAssertEqual(
      runtime.openChangesPaneFromFocusedGitContext(actionContext: runtime.currentActionContext()),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
  }

  func testOpenChangesUnavailableActivityDoesNotStoreUnboundedRemoteContext() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let remotePath = "/srv/" + String(repeating: "nested-private-path/", count: 20)
    let runtime = try makeRuntime(defaultTerminalCWD: directory.path)

    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: remotePath, trust: .reported)
      )
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"),
        context: runtime.currentActionContext()
      ),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertNotEqual(event.context.remoteContext, remotePath)
    XCTAssertLessThanOrEqual(event.context.remoteContext?.count ?? 0, 160)
  }
}

@MainActor
private func makeRuntime(
  workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
  defaultTerminalCWD: String,
  lineSink: @escaping @Sendable (String) -> Void = { _ in },
  gitFocusedRepoResolver: GitFocusedRepoRuntimeResolver? = nil
) throws -> IbudoRuntime {
  try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: StorageTestFixture.migratedDatabase(),
    runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: workspaceTabIDGenerator,
    defaultTerminalCWD: defaultTerminalCWD,
    gitFocusedRepoResolver: gitFocusedRepoResolver
  )
}

private func parseTraceObject(
  from lines: [String],
  named name: String
) throws -> [String: Any] {
  guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
    throw RuntimeTraceParseError.missingTraceLine(name: name)
  }
  return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

private enum RuntimeTraceParseError: Error {
  case missingTraceLine(name: String)
}

@MainActor
private func resolvedContext(in runtime: IbudoRuntime) throws -> GitFocusedRepoContext {
  let model = try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
  switch model.state {
  case .resolved(let context):
    return context
  case .refreshFailed(let context, _):
    return context
  case .unavailable(let state):
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: 2,
      userInfo: [
        NSLocalizedDescriptionKey:
          "Expected resolved Git context, got unavailable \(state.reason.rawValue)"
      ]
    )
  case .resolving:
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: 3,
      userInfo: [NSLocalizedDescriptionKey: "Expected resolved Git context, got resolving"]
    )
  }
}

@MainActor
private func unavailableReason(in runtime: IbudoRuntime) throws -> GitFocusedRepoUnavailableReason {
  let model = try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
  guard case .unavailable(let state) = model.state else {
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: 4,
      userInfo: [
        NSLocalizedDescriptionKey: "Expected unavailable focused Git state, got \(model.state)"
      ]
    )
  }
  return state.reason
}

@MainActor
private func replaceFocusedGitState(
  in runtime: IbudoRuntime,
  with state: GitFocusedRepoState
) throws {
  let model = try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
  model.replaceStateForTesting(state)
}

private func refreshFailedError() -> GitContractError {
  GitContractError(
    code: .commandFailed,
    operationFamily: .refresh,
    diagnosticCode: "git_refresh_failed",
    retrySuitability: .retryable,
    message: "Refresh failed."
  )
}

private func makeGitRepository() throws -> URL {
  let directory = try runtimeTemporaryDirectory()
  try runGit(["init"], in: directory)
  return directory
}

private func runGit(_ arguments: [String], in directory: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git"] + arguments
  process.currentDirectoryURL = directory
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  try process.run()
  process.waitUntilExit()
  if process.terminationStatus != 0 {
    let output =
      String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: output]
    )
  }
}

private func canonicalPath(_ url: URL) -> String {
  url.resolvingSymlinksInPath().standardizedFileURL.path
}

@MainActor
private func waitUntilGitContext(
  timeout: TimeInterval = 2,
  condition: @escaping @MainActor () -> Bool
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if condition() {
      return true
    }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return condition()
}

@MainActor
private func appendNonTerminalPane(
  _ kind: PaneKind,
  to surface: BonsplitWorkspaceTabSurface,
  in runtime: IbudoRuntime
) throws -> PaneContentID {
  let tabID = runtime.workspaceTabStore.selectedTabID
  let previousPaneIDs = Set(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id) ?? [])
  guard surface.performSplitRight(targetPaneContentID: "pane-1") == .succeeded else {
    throw NSError(domain: "RuntimeLaunchBootstrapGitContextTests", code: 5)
  }
  let paneID = try XCTUnwrap(
    runtime.workspaceTabStore.selectedTab?.paneContents.first {
      !previousPaneIDs.contains($0.id)
    }?.id
  )
  let context =
    kind == .changes
    ? ChangesPaneContext(
      repoRoot: "/tmp/repo",
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: tabID,
      sourcePaneContentID: "pane-1"
    )
    : nil
  let existingPane = try XCTUnwrap(
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }
  )
  let pane = PaneContentRecord(
    id: paneID,
    displayIndex: existingPane.displayIndex,
    kind: kind,
    changesContext: context,
    fallbackTitle: kind.rawValue
  )
  guard
    case .replaced = runtime.workspaceTabStore.replacePaneContent(
      paneID,
      with: pane,
      in: tabID
    )
  else {
    throw NSError(domain: "RuntimeLaunchBootstrapGitContextTests", code: 1)
  }
  return paneID
}

private func localProvider(workingDirectory: String) -> NvimTerminalContextProviderSnapshot {
  NvimTerminalContextProviderSnapshot(
    status: .available,
    workingDirectory: workingDirectory,
    instanceID: "nvim-test",
    lastSeenAt: Date(),
    staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
  )
}

@MainActor
private func replaceSelectedPane(
  in runtime: IbudoRuntime,
  withKind kind: PaneKind,
  terminalContext: TerminalPaneContext? = nil,
  browserContext: BrowserPaneContext? = nil,
  sshTerminalContext: SSHTerminalPaneContext? = nil
) throws {
  let tabID = runtime.workspaceTabStore.selectedTabID
  let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
  let replacement = PaneContentRecord(
    id: pane.id,
    displayIndex: pane.displayIndex,
    kind: kind,
    terminalContext: terminalContext,
    sshTerminalContext: sshTerminalContext,
    browserContext: browserContext,
    fallbackTitle: kind.rawValue
  )
  guard
    case .replaced = runtime.workspaceTabStore.replacePaneContent(
      pane.id, with: replacement, in: tabID)
  else {
    throw NSError(domain: "RuntimeLaunchBootstrapGitContextTests", code: 6)
  }
}

@MainActor
private func replacePane(
  _ paneID: PaneContentID,
  in runtime: IbudoRuntime,
  with pane: PaneContentRecord
) throws {
  let tabID = runtime.workspaceTabStore.selectedTabID
  guard
    case .replaced = runtime.workspaceTabStore.replacePaneContent(
      paneID,
      with: pane,
      in: tabID
    )
  else {
    throw NSError(domain: "RuntimeLaunchBootstrapGitContextTests", code: 7)
  }
}

@MainActor
private func changesPane(
  in runtime: IbudoRuntime,
  paneID: PaneContentID
) -> ChangesPaneContext? {
  runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }?.changesContext
}

private actor RecordingGitFocusedResolver {
  private var recordedPaths: [String] = []

  func resolve(path: String, requestID: GitRequestID) -> GitRepositoryResolution {
    recordedPaths.append(path)
    return .resolved(
      root: canonicalPath(URL(fileURLWithPath: path)), originalPath: path, pathKind: .repositoryRoot
    )
  }

  func paths() -> [String] {
    recordedPaths
  }
}

private actor DeferredGitFocusedResolver {
  private struct Pending {
    let path: String
    let requestID: GitRequestID
    let continuation: CheckedContinuation<GitRepositoryResolution, Never>
  }

  private var pending: [Pending] = []

  func resolve(path: String, requestID: GitRequestID) async -> GitRepositoryResolution {
    await withCheckedContinuation { continuation in
      pending.append(Pending(path: path, requestID: requestID, continuation: continuation))
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while pending.count < count {
      await Task.yield()
    }
  }

  func completeFirst(with result: GitRepositoryResolution) {
    guard pending.isEmpty == false else {
      return
    }
    pending.removeFirst().continuation.resume(returning: result)
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
