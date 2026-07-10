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

@MainActor
final class RuntimeLaunchBootstrapGitContextTests: XCTestCase {
  func testGitSidebarEntrypointPersistsVisibleGitPanelForActionContext() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)

    XCTAssertNil(runtime.currentActionContext().activePanelMode)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar"))
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .git)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .git)
    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.repoRoot == canonicalPath(repo)
    }
    XCTAssertTrue(resolved)
  }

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
      RepoActionContext(root: canonicalPath(repo), branch: "main")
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

  func testOpenChangesActionCarriesSelectedFileIntoCapturedChangesPane() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_changes", payload: ["path": .string("README.md")]),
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
    XCTAssertEqual(pane.changesContext?.selectedFile, "README.md")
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
      runtime.currentActionContext().repo,
      RepoActionContext(root: canonicalPath(repo), branch: "main"))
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

  func testFocusedGitRefreshPopulatesSnapshotAndActionContextFlags() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          branch: "main",
          files: [
            GitChangedFile(
              path: "README.md",
              stagedState: .modified,
              unstagedState: .none,
              bucket: .staged
            )
          ]
        )
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.snapshot?.branch.currentName, "main")
    XCTAssertEqual(context.snapshot?.workingTree.changedFiles.map(\.path), ["README.md"])
    XCTAssertEqual(
      runtime.currentActionContext().repo,
      RepoActionContext(
        root: canonicalPath(repo),
        branch: "main",
        hasStagedChanges: true
      )
    )
    let requests = await refresher.requests()
    XCTAssertEqual(requests.map(\.repoRoot), [canonicalPath(repo)])
    XCTAssertEqual(requests.first?.workspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(requests.first?.workspaceTabID, runtime.workspaceTabStore.selectedTabID)
    XCTAssertEqual(requests.first?.paneContentID, "pane-1")
    XCTAssertEqual(requests.first?.panelMode, PanelModeID.git.rawValue)
    let requestedSlices = await refresher.requestedSlices()
    XCTAssertEqual(requestedSlices, [[.workingTree]])
  }

  func testConfirmedRepositoryPublishesCachedSnapshotWhileRevalidationIsPending() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let cachedSnapshot = snapshot(repoRoot: repoRoot, branch: "cached")
    let refresher = DeferredGitRefreshService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryCacheLookup: { root in
        guard GitRepositoryPath.canonicalRoot(root) == repoRoot else {
          return nil
        }
        return GitRepositoryStoreModel(
          repoRoot: repoRoot,
          currentSnapshot: cachedSnapshot,
          lastKnownGoodSnapshot: cachedSnapshot,
          workingTreeRefresh: GitRepositorySliceRefreshState(
            freshness: GitRepositoryStoreFreshness(lastKnownGoodUpdatedAt: Date())
          )
        )
      },
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    await refresher.waitForRequestCount(1)

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, repoRoot)
    XCTAssertEqual(context.snapshot?.branch.currentName, "cached")

    await refresher.completeFirst(with: snapshot(repoRoot: repoRoot, branch: "fresh"))
    await reconcile.value
  }

  func testCwdRetargetKeepsSafeSnapshotVisibleWhileRepositoryResolutionIsPending() async throws {
    let repo = try makeGitRepository()
    let subdirectory = repo.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let resolver = SecondCallDeferredGitResolver(repoRoot: repoRoot)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      },
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: subdirectory.path),
      for: paneID
    )

    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    await resolver.waitForDeferredRequest()

    let model = try focusedGitModel(in: runtime)
    XCTAssertTrue(model.isRetargeting)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.branch.currentName, "main")
    XCTAssertNil(runtime.currentActionContext().repo)

    await resolver.completeDeferred()
    await reconcile.value
  }

  func testManualGitRefreshUpdatesSnapshot() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: canonicalPath(repo), branch: "main"),
        snapshot(
          repoRoot: canonicalPath(repo),
          branch: "feature",
          files: [
            GitChangedFile(path: "Sources/App.swift", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.refresh")))
    let refreshed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.branch == "feature"
    }
    XCTAssertTrue(refreshed)
    XCTAssertEqual(
      try resolvedContext(in: runtime).snapshot?.workingTree.changedFiles.first?.path,
      "Sources/App.swift")
    let refreshRequests = await refresher.requests()
    XCTAssertEqual(refreshRequests.count, 2)
  }

  func testHistorySelectionAndManualRefreshRequestOnlyRequiredSlices() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    try focusedGitModel(in: runtime).selectPanelTab(.history)
    var historyRequestCount = await refresher.requestedSlices().count
    for _ in 0..<200 where historyRequestCount < 2 {
      try? await Task.sleep(nanoseconds: 10_000_000)
      historyRequestCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(historyRequestCount, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    var manualRequestCount = await refresher.requestedSlices().count
    for _ in 0..<200 where manualRequestCount < 3 {
      try? await Task.sleep(nanoseconds: 10_000_000)
      manualRequestCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(manualRequestCount, 3)
    let slices = await refresher.requestedSlices()
    XCTAssertEqual(slices[0], [.workingTree])
    XCTAssertEqual(slices[1], [.history, .stash])
    XCTAssertEqual(slices[2], Set(GitRepositoryRefreshSlice.allCases))
  }

  func testPanelTabSelectionInvalidatesObservation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    model.selectPanelTab(.history)
    let historyLoaded = await waitUntilGitContext {
      model.activeRefreshSlices.isEmpty
    }
    XCTAssertTrue(historyLoaded)
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(model.selectedPanelTab, .history)
    let invalidated = expectation(description: "Git panel presentation invalidated")
    withObservationTracking {
      _ = model.selectedPanelTab
    } onChange: {
      invalidated.fulfill()
    }

    model.selectPanelTab(.changes)

    await fulfillment(of: [invalidated], timeout: 1)
    XCTAssertEqual(model.selectedPanelTab, .changes)
  }

  func testStageFileDispatchesMutationAndRefreshesStatus() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.stage_file")))
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    let stageRequests = await mutations.stageRequests()
    XCTAssertEqual(stageRequests.map(\.file.path), ["README.md"])
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.pendingOperations, [])
  }

  func testStageAllDispatchesBulkMutationAndRefreshesStatus() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(
              path: "README.md",
              stagedState: .modified,
              unstagedState: .none,
              bucket: .staged
            )
          ]
        ),
      ]
    )
    let bulkCalls = GitBulkCallCounter()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageAll: { _ in
        await bulkCalls.recordStageAll()
        return GitOperationCompletion(refreshDomains: [.status])
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_all"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.stage_all")))
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    let stageAllCount = await bulkCalls.stageAllCount()
    XCTAssertEqual(stageAllCount, 1)
  }

  func testConflictRowStageDispatchesMutationAndUnstageStaysBlocked() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(
              path: "README.md",
              status: .conflicted,
              stagedState: .conflicted,
              unstagedState: .conflicted,
              bucket: .conflicted
            )
          ]
        )
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) },
      gitUnstageFile: { request in try await mutations.unstage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let unstageResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )
    let stageResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )

    let unavailable = ActionUnavailable(
      reason: "Resolve the Git conflict before staging or unstaging this file.",
      diagnosticCode: "conflicted_git_file_selection"
    )
    XCTAssertEqual(stageResult, .succeeded(ActionDispatchReceipt(actionID: "git.stage_file")))
    XCTAssertEqual(unstageResult, .unavailable(unavailable))
    let stageRecorded = await mutations.waitForStageCount(1)
    XCTAssertTrue(stageRecorded)
    let stageRequests = await mutations.stageRequests()
    let unstageRequests = await mutations.unstageRequests()
    XCTAssertEqual(stageRequests.map(\.file.path), ["README.md"])
    XCTAssertEqual(unstageRequests, [])
  }

  func testDuplicateStageForPendingRowIsRejectedBeforeSecondMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git operation is already pending for this file.",
          diagnosticCode: "git_file_operation_pending"
        ))
    )

    await mutations.waitForStageCount(1)
    let stageRequests = await mutations.stageRequests()
    XCTAssertEqual(stageRequests.count, 1)
    await mutations.completeStage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let cleared = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(cleared)
  }

  func testDuplicateUnstageForPendingRowIsRejectedBeforeSecondMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitUnstageFile: { request in try await mutations.unstage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.unstage_file"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git operation is already pending for this file.",
          diagnosticCode: "git_file_operation_pending"
        ))
    )

    await mutations.waitForUnstageCount(1)
    let unstageRequests = await mutations.unstageRequests()
    XCTAssertEqual(unstageRequests.count, 1)
    await mutations.completeUnstage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let cleared = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(cleared)
  }

  func testCommitDraftUpdateRequiresResolvedMatchingContextAndPreservesSameRetarget()
    async throws
  {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "  keep spacing  ",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "  keep spacing  ")

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "  keep spacing  ")
    let staleContext = runtime.currentActionContext()

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft("wrong repo", context: staleContext),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testCommitDraftPreservesWhenRetargetingWithinSameResolvedRepo() async throws {
    let repo = try makeGitRepository()
    let subdirectory = repo.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(
      at: subdirectory,
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    let staleContext = runtime.currentActionContext()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "draft within repo",
        context: staleContext
      ),
      .succeeded
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: subdirectory.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, canonicalPath(repo))
    XCTAssertEqual(context.localCWD, subdirectory.path)
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "draft within repo")
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft("stale", context: staleContext),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
  }

  func testCommitDraftRestoresPerRepositoryWhenCwdReturns() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "first draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    let firstModel = try focusedGitModel(in: runtime)
    firstModel.selectPanelTab(.history)
    firstModel.selectPanelPath("Sources/First.swift")
    firstModel.setExpandedPanelNodeIDs(["section:tracked"])
    firstModel.setPanelScrollAnchor("Sources/First.swift")

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let secondModel = try focusedGitModel(in: runtime)
    XCTAssertEqual(secondModel.commitDraft, "")
    XCTAssertEqual(secondModel.selectedPanelTab, .changes)
    XCTAssertNil(secondModel.selectedPanelPath)
    XCTAssertNil(secondModel.expandedPanelNodeIDs)
    XCTAssertNil(secondModel.panelScrollAnchor)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "second draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let restoredModel = try focusedGitModel(in: runtime)
    XCTAssertEqual(restoredModel.commitDraft, "first draft")
    XCTAssertEqual(restoredModel.selectedPanelTab, .history)
    XCTAssertEqual(restoredModel.selectedPanelPath, "Sources/First.swift")
    XCTAssertEqual(restoredModel.expandedPanelNodeIDs, ["section:tracked"])
    XCTAssertEqual(restoredModel.panelScrollAnchor, "Sources/First.swift")
  }

  func testCommitBlocksWithoutStagedChangesOrMessageAndClearsDraftOnSuccess() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: canonicalPath(repo)),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(repo), branch: "main"),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(GitActionHandlers.missingStagedChanges())
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    let stagedBeforeCommit = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(stagedBeforeCommit)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "ship it",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("   ")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(GitActionHandlers.emptyCommitMessage())
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests.map(\.message), ["ship it"])
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testCommitRefreshesHistoryOnlyWhenHistoryTabIsSelected() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let stagedSnapshot = snapshot(
      repoRoot: repoRoot,
      files: [
        GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
      ]
    )
    let refresher = RecordingGitRefreshService(
      snapshots: [
        stagedSnapshot,
        stagedSnapshot,
        snapshot(repoRoot: repoRoot),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    try focusedGitModel(in: runtime).selectPanelTab(.history)
    var historyRequestCount = await refresher.requestedSlices().count
    for _ in 0..<200 where historyRequestCount < 2 {
      try? await Task.sleep(nanoseconds: 10_000_000)
      historyRequestCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(historyRequestCount, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)

    let slices = await refresher.requestedSlices()
    XCTAssertEqual(
      slices,
      [
        [.workingTree],
        [.history, .stash],
        [.workingTree, .history],
      ])
  }

  func testDuplicateCommitWhilePendingIsRejectedBeforeSecondMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(repo)),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git commit is already pending.",
          diagnosticCode: "git_commit_pending"
        ))
    )

    await mutations.waitForCommitCount(1)
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests.map(\.message), ["ship it"])
    await mutations.completeCommit(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.branch, .status, .history]))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)
  }

  func testCommitWhileRowOperationPendingIsRejectedBeforeCommitMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged),
            GitChangedFile(path: "Sources/App.swift", unstagedState: .modified, bucket: .unstaged),
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged),
            GitChangedFile(path: "Sources/App.swift", stagedState: .modified, bucket: .staged),
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("Sources/App.swift")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    await mutations.waitForStageCount(1)
    XCTAssertEqual(
      try focusedGitModel(in: runtime).pendingRowOperations["Sources/App.swift"], .stage)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git file operation is pending. Wait for it to finish before committing.",
          diagnosticCode: "git_file_operation_pending"
        ))
    )
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests, [])

    await mutations.completeStage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let cleared = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(cleared)
  }

  func testStageFailurePreservesSnapshotExposesInlineFailureAndRecordsActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        )
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in
        throw GitContractError(
          code: .commandFailed,
          repoRoot: request.repoRoot,
          operationFamily: .stage,
          diagnosticCode: "git_stage_failed",
          retrySuitability: .retryable,
          message: "Stage failed."
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let safeSnapshot = try XCTUnwrap(try resolvedContext(in: runtime).snapshot)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode) == "git_stage_failed"
    }
    XCTAssertTrue(failed)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot, safeSnapshot)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations, [:])
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.category, .git)
    XCTAssertEqual(event.eventType, "git.stage_file.failed")
    XCTAssertEqual(event.actionID, "git.stage_file")
    XCTAssertEqual(event.diagnosticCode, "git_stage_failed")
    XCTAssertEqual(event.context.scopeType, .panel)
    XCTAssertEqual(event.context.scopeID, PanelModeID.git.rawValue)
    let traceRecorded = await waitUntilGitContext {
      traceLines.lines.contains { $0.contains("\"name\":\"git.stage_file.failed\"") }
    }
    XCTAssertTrue(traceRecorded)
  }

  func testManualRefreshFailureRecordsInlineFailureAndActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = QueueingGitRefreshService(
      outcomes: [
        .snapshot(snapshot(repoRoot: canonicalPath(repo))),
        .failure(refreshFailedError()),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
        == "git_refresh_failed"
    }
    XCTAssertTrue(failed)
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.eventType, "git.refresh.failed")
    XCTAssertEqual(event.actionID, "git.refresh")
    XCTAssertEqual(event.diagnosticCode, "git_refresh_failed")
  }

  func testRefreshSuccessClearsInlineFailureAndUsesSidebarTraceNames() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let refresher = QueueingGitRefreshService(
      outcomes: [
        .snapshot(snapshot(repoRoot: canonicalPath(repo), branch: "main")),
        .failure(refreshFailedError()),
        .snapshot(snapshot(repoRoot: canonicalPath(repo), branch: "feature")),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )
    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure) != nil
    }
    XCTAssertTrue(failed)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )
    let refreshed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.branch == "feature"
        && (try? focusedGitModel(in: runtime).lastInlineFailure) == nil
    }
    XCTAssertTrue(refreshed)
    XCTAssertTrue(
      traceLines.lines.contains { $0.contains("\"name\":\"git.sidebar.refresh_requested\"") }
    )
    XCTAssertTrue(
      traceLines.lines.contains { $0.contains("\"name\":\"git.sidebar.snapshot_refreshed\"") }
    )
    XCTAssertTrue(
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.sidebar.snapshot_refreshed\"")
          && $0.contains("\"refresh.slices\":\"working_tree\"")
          && $0.contains("\"refresh.mode\":\"revalidation\"")
      }
    )
  }

  func testStaleRefreshResultUsesSidebarTraceName() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let refresher = QueueingGitRefreshService(
      outcomes: [
        .snapshot(snapshot(repoRoot: canonicalPath(repo))),
        .failure(
          GitContractError(
            code: .staleResult,
            repoRoot: canonicalPath(repo),
            operationFamily: .refresh,
            diagnosticCode: "stale_result",
            retrySuitability: .retryAfterUserAction,
            message: "Stale refresh result."
          )),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )

    let staleRecorded = await waitUntilGitContext {
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.sidebar.stale_result_discarded\"")
      }
    }
    XCTAssertTrue(staleRecorded)
    XCTAssertTrue(
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.sidebar.stale_result_discarded\"")
          && $0.contains("\"stale_result.reason\":\"service_stale_result\"")
      }
    )
  }

  func testStageRejectsCapturedContextAfterSameRepoProviderGenerationChanges()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    let staleActionContext = runtime.currentActionContext()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: repo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: staleActionContext
      ),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    let stageRequests = await mutations.stageRequests()
    XCTAssertEqual(stageRequests, [])
  }

  func testUnstageFailureRecordsInlineFailureAndActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        )
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitUnstageFile: { request in
        throw GitContractError(
          code: .commandFailed,
          repoRoot: request.repoRoot,
          operationFamily: .unstage,
          diagnosticCode: "git_unstage_failed",
          retrySuitability: .retryable,
          message: "Unstage failed."
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.unstage_file"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
        == "git_unstage_failed"
    }
    XCTAssertTrue(failed)
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.eventType, "git.unstage_file.failed")
    XCTAssertEqual(event.actionID, "git.unstage_file")
    XCTAssertEqual(event.diagnosticCode, "git_unstage_failed")
  }

  func testCommitFailureRecordsInlineFailureAndActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        )
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in
        throw GitContractError(
          code: .commandFailed,
          repoRoot: request.repoRoot,
          operationFamily: .commit,
          diagnosticCode: "git_commit_failed",
          retrySuitability: .retryable,
          message: "Commit failed."
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
        == "git_commit_failed"
    }
    XCTAssertTrue(failed)
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.eventType, "git.commit.failed")
    XCTAssertEqual(event.actionID, "git.commit")
    XCTAssertEqual(event.diagnosticCode, "git_commit_failed")
  }

  func testCommitDraftClearsOnRetargetAndUnavailableTransition() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")

    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      )
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testStaleStageCompletionDoesNotClearNewerPendingRowOrMutateCurrentRepo()
    async throws
  {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let traceLines = InMemoryTraceLineSink()
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(firstRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(secondRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(secondRepo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    await mutations.waitForStageCount(1)

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    await mutations.waitForStageCount(2)

    await mutations.completeStage(at: 0, with: .success(GitOperationCompletion(refreshDomains: [])))
    let staleRecorded = await waitUntilGitContext {
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.stage_file.stale_result_discarded\"")
      }
    }
    XCTAssertTrue(staleRecorded)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations["README.md"], .stage)
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))

    await mutations.completeStage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations, [:])
  }

  func testStaleStageFailureDoesNotRecordFailureActivity() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(firstRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(secondRepo)),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )
    await mutations.waitForStageCount(1)
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    await mutations.completeStage(
      at: 0,
      with: .failure(
        GitContractError(
          code: .commandFailed,
          repoRoot: canonicalPath(firstRepo),
          operationFamily: .stage,
          diagnosticCode: "git_stage_failed",
          retrySuitability: .retryable,
          message: "Stage failed."
        ))
    )
    let staleDiscarded = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(staleDiscarded)
    XCTAssertNil(try focusedGitModel(in: runtime).lastInlineFailure)
    XCTAssertTrue(try runtime.activityEventStore.recent(limit: 10).isEmpty)
  }
}

@MainActor
private func makeRuntime(
  workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
  defaultTerminalCWD: String,
  lineSink: @escaping @Sendable (String) -> Void = { _ in },
  gitFocusedRepoResolver: GitFocusedRepoRuntimeResolver? = nil,
  gitRepositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup? = nil,
  gitRepositoryRefresh: GitFocusedRepoRuntimeRefresher? = nil,
  gitStageFile: GitFocusedRepoRuntimeFileMutation? = nil,
  gitUnstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
  gitStageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
  gitUnstageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
  gitCommit: GitFocusedRepoRuntimeCommitMutation? = nil
) throws -> IbudoRuntime {
  try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: StorageTestFixture.migratedDatabase(),
    runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: workspaceTabIDGenerator,
    defaultTerminalCWD: defaultTerminalCWD,
    gitFocusedRepoResolver: gitFocusedRepoResolver,
    gitRepositoryCacheLookup: gitRepositoryCacheLookup,
    gitRepositoryRefresh: gitRepositoryRefresh,
    gitStageFile: gitStageFile,
    gitUnstageFile: gitUnstageFile,
    gitStageAll: gitStageAll,
    gitUnstageAll: gitUnstageAll,
    gitCommit: gitCommit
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
private func focusedGitModel(in runtime: IbudoRuntime) throws -> GitFocusedRepoRuntimeModel {
  try XCTUnwrap(
    runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID))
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

private func snapshot(
  repoRoot: String,
  branch: String? = nil,
  files: [GitChangedFile] = []
) -> GitRepositorySnapshot {
  GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: repoRoot),
    displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
    branch: GitBranchSnapshot(currentName: branch),
    workingTree: GitWorkingTreeSnapshot(
      statusBuckets: Array(Set(files.map(\.bucket))).sorted { $0.rawValue < $1.rawValue },
      changedFiles: files
    ),
    availability: GitRepositoryAvailability(state: .available)
  )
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

private actor SecondCallDeferredGitResolver {
  private let repoRoot: String
  private var callCount = 0
  private var deferredContinuation: CheckedContinuation<GitRepositoryResolution, Never>?

  init(repoRoot: String) {
    self.repoRoot = repoRoot
  }

  func resolve(path: String, requestID: GitRequestID) async -> GitRepositoryResolution {
    callCount += 1
    if callCount == 1 {
      return .resolved(root: repoRoot, originalPath: path, pathKind: .repositoryRoot)
    }
    return await withCheckedContinuation { continuation in
      deferredContinuation = continuation
    }
  }

  func waitForDeferredRequest() async {
    while deferredContinuation == nil {
      await Task.yield()
    }
  }

  func completeDeferred() {
    deferredContinuation?.resume(
      returning: .resolved(
        root: repoRoot,
        originalPath: repoRoot,
        pathKind: .directory
      )
    )
    deferredContinuation = nil
  }
}

private actor RecordingGitRefreshService {
  private var snapshots: [GitRepositorySnapshot]
  private var recordedRequests: [GitRefreshRequest] = []
  private var sliceRequests: [Set<GitRepositoryRefreshSlice>] = []

  init(snapshots: [GitRepositorySnapshot]) {
    self.snapshots = snapshots
  }

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) -> GitRepositoryRefreshOutcome {
    sliceRequests.append(request.slices)
    let snapshot = snapshots.isEmpty ? nil : snapshots.removeFirst()
    let refreshRequest = GitRefreshRequest(
      repoRoot: request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: recordedRequests.count + 1,
      operationID: request.operationID,
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.sourcePaneContentID,
      panelMode: request.panelMode.rawValue,
      diffSource: request.diffSource
    )
    recordedRequests.append(refreshRequest)
    return GitRepositoryRefreshOutcome(
      request: refreshRequest,
      snapshot: snapshot,
      model: snapshot.map {
        GitRepositoryStoreModel(
          repoRoot: request.repoRoot, currentSnapshot: $0, lastKnownGoodSnapshot: $0)
      },
      error: nil
    )
  }

  func requests() -> [GitRefreshRequest] {
    recordedRequests
  }

  func requestedSlices() -> [Set<GitRepositoryRefreshSlice>] {
    sliceRequests
  }
}

private actor QueueingGitRefreshService {
  enum Outcome {
    case snapshot(GitRepositorySnapshot)
    case failure(GitContractError)
  }

  private var outcomes: [Outcome]
  private var recordedRequests: [GitRefreshRequest] = []

  init(outcomes: [Outcome]) {
    self.outcomes = outcomes
  }

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) -> GitRepositoryRefreshOutcome {
    let outcome = outcomes.isEmpty ? nil : outcomes.removeFirst()
    let refreshRequest = GitRefreshRequest(
      repoRoot: request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: recordedRequests.count + 1,
      operationID: request.operationID,
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.sourcePaneContentID,
      panelMode: request.panelMode.rawValue,
      diffSource: request.diffSource
    )
    recordedRequests.append(refreshRequest)
    switch outcome {
    case .snapshot(let snapshot):
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: snapshot,
        model: GitRepositoryStoreModel(
          repoRoot: request.repoRoot,
          currentSnapshot: snapshot,
          lastKnownGoodSnapshot: snapshot
        ),
        error: nil
      )
    case .failure(let error):
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: nil,
        model: nil,
        error: error
      )
    case nil:
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: nil,
        model: nil,
        error: nil
      )
    }
  }

  func requests() -> [GitRefreshRequest] {
    recordedRequests
  }
}

private actor DeferredGitRefreshService {
  private struct Pending {
    let request: GitFocusedRepoRuntimeRefreshRequest
    let continuation: CheckedContinuation<GitRepositoryRefreshOutcome, Never>
  }

  private var pending: [Pending] = []

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) async -> GitRepositoryRefreshOutcome
  {
    await withCheckedContinuation { continuation in
      pending.append(Pending(request: request, continuation: continuation))
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while pending.count < count {
      await Task.yield()
    }
  }

  func completeFirst(with snapshot: GitRepositorySnapshot) {
    guard !pending.isEmpty else {
      return
    }
    let pending = pending.removeFirst()
    let request = GitRefreshRequest(
      repoRoot: pending.request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: 1,
      operationID: pending.request.operationID,
      workspaceID: pending.request.workspaceID,
      workspaceTabID: pending.request.workspaceTabID,
      paneContentID: pending.request.sourcePaneContentID,
      panelMode: pending.request.panelMode.rawValue,
      diffSource: pending.request.diffSource
    )
    pending.continuation.resume(
      returning: GitRepositoryRefreshOutcome(
        request: request,
        snapshot: snapshot,
        model: GitRepositoryStoreModel(
          repoRoot: request.repoRoot,
          currentSnapshot: snapshot,
          lastKnownGoodSnapshot: snapshot
        ),
        error: nil
      )
    )
  }
}

private actor RecordingGitMutationService {
  private var stages: [GitFocusedRepoRuntimeFileMutationRequest] = []
  private var unstages: [GitFocusedRepoRuntimeFileMutationRequest] = []
  private var commits: [GitFocusedRepoRuntimeCommitRequest] = []

  func stage(_ request: GitFocusedRepoRuntimeFileMutationRequest) throws -> GitOperationCompletion {
    stages.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func unstage(_ request: GitFocusedRepoRuntimeFileMutationRequest) throws -> GitOperationCompletion
  {
    unstages.append(request)
    return GitOperationCompletion(refreshDomains: [.status])
  }

  func commit(_ request: GitFocusedRepoRuntimeCommitRequest) throws -> GitOperationCompletion {
    commits.append(request)
    return GitOperationCompletion(refreshDomains: [.branch, .status, .history])
  }

  func stageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    stages
  }

  func waitForStageCount(_ count: Int, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if stages.count >= count {
        return true
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return stages.count >= count
  }

  func unstageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    unstages
  }

  func commitRequests() -> [GitFocusedRepoRuntimeCommitRequest] {
    commits
  }
}

private actor GitBulkCallCounter {
  private var stageAllCalls = 0

  func recordStageAll() {
    stageAllCalls += 1
  }

  func stageAllCount() -> Int {
    stageAllCalls
  }
}

private actor DeferredGitMutationService {
  private struct PendingStage {
    let request: GitFocusedRepoRuntimeFileMutationRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private struct PendingUnstage {
    let request: GitFocusedRepoRuntimeFileMutationRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private struct PendingCommit {
    let request: GitFocusedRepoRuntimeCommitRequest
    let continuation: CheckedContinuation<GitOperationCompletion, Error>
  }

  private var stages: [PendingStage] = []
  private var unstages: [PendingUnstage] = []
  private var commits: [PendingCommit] = []

  func stage(_ request: GitFocusedRepoRuntimeFileMutationRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      stages.append(PendingStage(request: request, continuation: continuation))
    }
  }

  func unstage(_ request: GitFocusedRepoRuntimeFileMutationRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      unstages.append(PendingUnstage(request: request, continuation: continuation))
    }
  }

  func commit(_ request: GitFocusedRepoRuntimeCommitRequest) async throws
    -> GitOperationCompletion
  {
    try await withCheckedThrowingContinuation { continuation in
      commits.append(PendingCommit(request: request, continuation: continuation))
    }
  }

  func waitForStageCount(_ count: Int) async {
    while stages.count < count {
      await Task.yield()
    }
  }

  func waitForUnstageCount(_ count: Int) async {
    while unstages.count < count {
      await Task.yield()
    }
  }

  func waitForCommitCount(_ count: Int) async {
    while commits.count < count {
      await Task.yield()
    }
  }

  func stageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    stages.map(\.request)
  }

  func unstageRequests() -> [GitFocusedRepoRuntimeFileMutationRequest] {
    unstages.map(\.request)
  }

  func commitRequests() -> [GitFocusedRepoRuntimeCommitRequest] {
    commits.map(\.request)
  }

  func completeStage(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard stages.indices.contains(index) else {
      return
    }
    let pending = stages.remove(at: index)
    pending.continuation.resume(with: result)
  }

  func completeUnstage(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard unstages.indices.contains(index) else {
      return
    }
    let pending = unstages.remove(at: index)
    pending.continuation.resume(with: result)
  }

  func completeCommit(at index: Int, with result: Result<GitOperationCompletion, Error>) {
    guard commits.indices.contains(index) else {
      return
    }
    let pending = commits.remove(at: index)
    pending.continuation.resume(with: result)
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
