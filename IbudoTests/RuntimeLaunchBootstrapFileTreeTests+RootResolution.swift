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
  func testFilesRootFollowsTheFocusedPaneAndBorrowsNothingFromOthers() async throws {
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
    let loadedSecondRoot = await fileTreeWaitUntil {
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath
        == secondDirectory.path
    }
    XCTAssertTrue(loadedSecondRoot)

    for kind in [PaneKind.browser, .filePreview, .diff, .capturedPanel] {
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
      // Only the file preview has a folder (its file's parent); the others borrow nothing.
      XCTAssertEqual(
        runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath,
        kind == .filePreview
          ? FileTreeRuntimeStore.canonicalFolderPath(FileManager.default.temporaryDirectory.path)
          : nil,
        "\(kind)")
    }

    let refocusSecond = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(secondPaneID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      refocusSecond, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    await runtime.reconcileFileTreeRuntimes()
    let restoredSecondRoot = await fileTreeWaitUntil {
      runtime.fileTreeRuntimeStore.model(for: "tab-1")?.state.rootContext?.rootPath
        == secondDirectory.path
    }
    XCTAssertTrue(restoredSecondRoot)
  }

  func testFilesRootMarksNvimActionsOnlyWhenLastTerminalLikeResolvedContextHasNvim()
    async throws
  {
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
      filesServices: .localFixture,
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

    let retargeted = await fileTreeWaitUntil {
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
      filesServices: .localFixture,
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
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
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
      FileTreeDirectoryState.unavailable(.noFolder))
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

  func testOutsideRootListingResultSurfacesThroughRuntimeBootstrap() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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

  func testCommandRoutedPaneCloseRetargetsFilesRuntimeWhenSourceTerminalCloses() async throws {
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
    let retargeted = await fileTreeWaitUntil {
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
  let runtime = try RuntimeLaunchBootstrap.runtime(
    filesServices: .localFixture,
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
