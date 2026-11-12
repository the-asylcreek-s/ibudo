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
  func testFilesSidebarEntrypointPersistsVisibleFilesPanelForActionContext() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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

    let noContextRuntime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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

    let unavailableRuntime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: unavailableTraces.enqueue),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: missingDirectory.path
    )
    await unavailableRuntime.reconcileFileTreeRuntimes()

    let remoteRuntime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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
}

@MainActor
private func assertRuntimeUnavailableState(
  for cwd: String,
  is reason: FileTreeUnavailableReason,
  file: StaticString = #filePath,
  line: UInt = #line
) async throws {
  let runtime = try RuntimeLaunchBootstrap.runtime(filesServices: .localFixture,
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

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  await fileTreeWaitUntil(predicate)
}
