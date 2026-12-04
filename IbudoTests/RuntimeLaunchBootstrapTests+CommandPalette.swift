import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testSSHProfileQueriesUseStartupSnapshotWithoutAdditionalReads() async throws {
    let profile = try SSHProfile(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 22,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let loader = CommandPaletteSSHProfileLoaderRecorder(results: [.valid(profile)])
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: loader.load)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: { id in id == profile.id ? .valid(profile) : nil }
    )
    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))

    await profileRuntime.waitForPendingLoadForTesting()
    runtime.commandPaletteController.updateQuery("prod")
    runtime.commandPaletteController.updateQuery("deploy")
    runtime.commandPaletteController.updateQuery("22")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(loader.callCount, 1)
    XCTAssertTrue(
      runtime.commandPaletteController.results.sections.flatMap(\.rows)
        .contains { $0.id == "ssh-profile:\(profile.id.uuidString)" })

    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()
    await runtime.waitForPendingCommandUsageWrites()

    XCTAssertNil(try runtime.commandUsageStore.usageEntry(actionID: "ssh.connect_profile"))
  }
  func testComposerCloseDoesNotOverrideFocusWhenOriginalRestorationWasSuperseded() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-composer-focus"
    )
    let tabID = store.selectedTabID
    let paneID = store.selectedTab?.focusState.selectedPaneContentID ?? "missing-pane"
    let terminalRuntimeRegistry = TerminalRuntimeRegistry(
      adapter: RecordingPaletteFocusTerminalAdapter()
    )
    _ = terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tabID,
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-composer-focus"
      ))

    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      isComposerFocused: { true }
    )
    let handlers = ComposerActionHandlers.storeBacked(
      storeProvider: { store },
      storeProviderForTabID: { requestedTabID in
        requestedTabID == tabID ? store : nil
      },
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      refreshActionProjection: {},
      claimComposerFocus: { _, context, reason in
        coordinator.beginRestorableFocusClaimAndClaimOwner(
          .composer,
          context: context,
          reason: reason
        )
      },
      finishComposerFocusRestoration: { _, handle, reason in
        coordinator.finishRestorableFocusClaimAsFocusClaim(handle, reason: reason)
      },
      focusPaneKeyboardOwner: { _, paneID, context, reason in
        coordinator.focusPane(paneID, context: context, reason: reason)
      }
    )
    let context = store.actionContext(tabID: tabID, focusedWindowID: "window-1")

    _ = handlers.toggle(ActionRequest(id: "composer.toggle"), context, .none)
    _ = coordinator.focusPane(paneID, context: context, reason: .paneFocusAction)
    let paletteHandle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: context,
      reason: .commandPaletteOpened
    )

    _ = handlers.toggle(ActionRequest(id: "composer.toggle"), context, .none)
    XCTAssertEqual(focusedPaneIDs, [paneID])

    coordinator.finishRestorableFocusClaim(
      paletteHandle,
      reason: .commandPaletteActionCompleted
    )

    XCTAssertEqual(focusedPaneIDs, [paneID, paneID])
  }

  func testOpenCommandPaletteActionOpensOrRetargetsPalette() throws {
    let cases = [
      (startsOpen: false, requestedWindowID: "window-1"),
      (startsOpen: true, requestedWindowID: "window-2"),
    ]
    for testCase in cases {
      let label = testCase.startsOpen ? "already open" : "initially closed"
      let database = try Self.migratedDatabase()
      let runtimeTraceRecorder = Self.testTraceRecorder()
      let runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: nil,
        database: database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        copyToPasteboard: { _ in }
      )

      if testCase.startsOpen {
        runtime.commandPaletteController.open(
          context: ActionContextSnapshot(focusedWindowID: "window-1"))
      }
      let requestedWindowID = testCase.requestedWindowID
      let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(focusedWindowID: requestedWindowID)
      )

      XCTAssertEqual(
        result,
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")),
        label
      )
      XCTAssertTrue(runtime.commandPaletteController.isOpen, label)
      XCTAssertEqual(
        runtime.commandPaletteController.openedContext?.focusedWindowID, requestedWindowID, label)
    }
  }

  func testOpenCommandPaletteActionCanDispatchOffMainActor() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )
    let dispatcher = runtime.commandRoutingRuntime.dispatcher

    let result = await Task.detached {
      dispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(focusedWindowID: "window-1")
      )
    }.value

    for _ in 0..<5 {
      await Task.yield()
    }

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  func testClosingCommandPaletteRestoresFocusedTerminalPane() throws {
    let database = try Self.migratedDatabase()
    let adapter = RecordingPaletteFocusTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: context
    )
    runtime.commandPaletteController.close()

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testCommandPaletteFocusDiagnosticsUseRuntimeTraceRecorder() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let adapter = RecordingPaletteFocusTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    _ = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: context
    )
    runtime.commandPaletteController.close()

    let capture = try Self.parseTraceObject(from: lines.lines, named: "focus.transition.capture")
    let captureAttributes = try XCTUnwrap(capture["attributes"] as? [String: Any])
    XCTAssertEqual(captureAttributes["focus.reason"] as? String, "command_palette_opened")
    XCTAssertEqual(captureAttributes["focus.owner.captured"] as? String, "terminal")

    let restore = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_requested"
    )
    let restoreAttributes = try XCTUnwrap(restore["attributes"] as? [String: Any])
    XCTAssertEqual(restoreAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(restoreAttributes["focus.owner.current"] as? String, "command_palette")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let appliedAttributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertFalse(lines.lines.contains { $0.contains("focus_palette_restore_direct_terminal") })
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testReloadTerminalConfigActionIsAvailableFromRuntimePalette() async throws {
    let runtime = try Self.runtime()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("reload terminal config")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "terminal.reload_config"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "terminal.reload_config"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
  }

  func testCommandPaletteIncludesOpenLocalFilePreview() async throws {
    let runtime = try Self.runtime()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("open local file preview")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "file_preview.choose_local_file"
    )
  }

  func testCommandPaletteIncludesCurrentRootFileRows() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("NeedleFile.swift")
    try "struct NeedleFile {}".write(to: fileURL, atomically: true, encoding: .utf8)
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
    let context = runtime.currentActionContext()
    let workspaceID = try XCTUnwrap(context.workspace?.id)
    let workspaceTabID = try XCTUnwrap(context.workspaceTab?.id)
    let sourcePaneID = try XCTUnwrap(context.lastTerminalLikePane?.id ?? context.selectedPane?.id)
    let rootContext = try FileTreeRootContext(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootURL.path,
      sourcePaneContentID: sourcePaneID
    )

    await runtime.fileSearchRuntimeStore.reconcileSelectedTab(
      context: context,
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: [workspaceTabID]
    )
    let maybeSnapshot = await waitForCommandPaletteFileSearchSnapshot(
      runtime: runtime,
      tabID: workspaceTabID
    )
    let snapshot = try XCTUnwrap(maybeSnapshot)
    XCTAssertEqual(snapshot.root.rootPath, rootURL.path)

    runtime.commandPaletteController.open(context: context, scope: PaletteScopes.scope(id: "files"))
    runtime.commandPaletteController.updateQuery("NeedleFile")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(runtime.commandPaletteController.flatRows.first)

    XCTAssertEqual(row.kind, .file)
    XCTAssertEqual(row.actionID, nil)
    XCTAssertEqual(row.primaryAction.actionID, "file_preview.open")
    XCTAssertEqual(
      row.primaryAction.payload,
      [
        "path": .string(fileURL.path),
        "root_path": .string(rootURL.path),
      ]
    )

    runtime.commandPaletteController.runSelected()

    await runtime.waitForPendingCommandUsageWrites()
    XCTAssertEqual(try runtime.commandUsageStore.usageEntry(actionID: row.usageID)?.useCount, 1)

    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    XCTAssertEqual(previewPane.filePreviewContext?.location.path, fileURL.path)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      previewPane.id
    )
    XCTAssertNil(runtime.currentActionContext().keyboardOwnerPane)
    XCTAssertNil(try runtime.commandUsageStore.usageEntry(actionID: "file_preview.open"))

    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: NvimTrustedFilePolicy(registeredCWD: "/private" + rootURL.path)
          .registeredCWD,
        instanceID: "nvim-1",
        rpcAddress: "/tmp/ibudo-nvim.sock",
        nvimCapabilities: [
          .openFileInCurrentWindow,
          .openFileInVerticalSplit,
          .openFileInHorizontalSplit,
        ],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: sourcePaneID
    )

    runtime.commandPaletteController.open(context: runtime.currentActionContext(), scope: PaletteScopes.scope(id: "files"))
    runtime.commandPaletteController.updateQuery("NeedleFile")
    _ = await settleCommandPaletteFileSearchSnapshot(runtime: runtime, tabID: workspaceTabID)
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    let nvimRow = try XCTUnwrap(runtime.commandPaletteController.flatRows.first)

    XCTAssertEqual(nvimRow.primaryAction.actionID, "tool.nvim.open_file")
    XCTAssertEqual(
      nvimRow.secondaryActions.prefix(2).map(\.title),
      ["Open in nvim - Vertical Split", "Open in nvim - Horizontal Split"]
    )
    runtime.commandPaletteController.close()

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry)
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    let closed = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"), context: runtime.currentActionContext())
    XCTAssertEqual(closed, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    runtime.commandPaletteController.open(context: runtime.currentActionContext(), scope: PaletteScopes.scope(id: "files"))
    runtime.commandPaletteController.updateQuery("NeedleFile")
    _ = await settleCommandPaletteFileSearchSnapshot(runtime: runtime, tabID: workspaceTabID)
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.openActionList()
    let actionTitles = runtime.commandPaletteController.actionListRenderModel?.rows.map(\.title)
    XCTAssertTrue(actionTitles?.contains("Open in nvim - Vertical Split") == true)
    runtime.commandPaletteController.close()

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.waitForPendingCommandUsageWrites()

    XCTAssertNotNil(
      try runtime.commandUsageStore.usageEntry(actionID: "diagnostics.copy_action_context")
    )
  }

  func testCommandPaletteExcludesHiddenAndNoiseRecordsFromCurrentRoot() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try "struct NeedleFile {}".write(
      to: rootURL.appendingPathComponent("NeedleFile.swift"),
      atomically: true,
      encoding: .utf8
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
    let context = runtime.currentActionContext()
    let workspaceID = try XCTUnwrap(context.workspace?.id)
    let workspaceTabID = try XCTUnwrap(context.workspaceTab?.id)
    let sourcePaneID = try XCTUnwrap(context.lastTerminalLikePane?.id ?? context.selectedPane?.id)
    let rootContext = try FileTreeRootContext(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootURL.path,
      sourcePaneContentID: sourcePaneID
    )

    await runtime.fileSearchRuntimeStore.reconcileSelectedTab(
      context: context,
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: [workspaceTabID]
    )
    let maybeSnapshot = await waitForCommandPaletteFileSearchSnapshot(
      runtime: runtime,
      tabID: workspaceTabID
    )
    let snapshot = try XCTUnwrap(maybeSnapshot)
    let records = try [
      FileSearchRecord(
        rootPath: rootURL.path,
        absolutePath: rootURL.appendingPathComponent("PaletteBoundaryVisible.swift").path,
        kind: .file
      ),
      FileSearchRecord(
        rootPath: rootURL.path,
        absolutePath: rootURL.appendingPathComponent(".hidden/PaletteBoundaryHidden.swift").path,
        kind: .file
      ),
      FileSearchRecord(
        rootPath: rootURL.path,
        absolutePath: rootURL.appendingPathComponent(".build/PaletteBoundaryBuild.swift").path,
        kind: .file
      ),
      FileSearchRecord(
        rootPath: rootURL.path,
        absolutePath: rootURL.appendingPathComponent(".swiftpm/PaletteBoundarySwiftPM.swift").path,
        kind: .file
      ),
    ]
    let model = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: workspaceTabID))
    model.publishStored(root: snapshot.root, status: snapshot.status, records: records)

    runtime.commandPaletteController.open(context: context, scope: PaletteScopes.scope(id: "files"))
    runtime.commandPaletteController.updateQuery("PaletteBoundary")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.filter { $0.kind == .file }.map(\.title),
      ["PaletteBoundaryVisible.swift"]
    )
  }

  func testFileSnapshotChangeSupersedesPendingPaletteGenerationAndRefreshesResults() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
    let context = runtime.currentActionContext()
    let workspaceID = try XCTUnwrap(context.workspace?.id)
    let workspaceTabID = try XCTUnwrap(context.workspaceTab?.id)
    let sourcePaneID = try XCTUnwrap(context.lastTerminalLikePane?.id ?? context.selectedPane?.id)
    let rootContext = try FileTreeRootContext(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      rootPath: rootURL.path,
      sourcePaneContentID: sourcePaneID
    )
    await runtime.fileSearchRuntimeStore.reconcileSelectedTab(
      context: context,
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: [workspaceTabID]
    )
    let maybeSnapshot = await waitForCommandPaletteFileSearchSnapshot(
      runtime: runtime,
      tabID: workspaceTabID
    )
    let snapshot = try XCTUnwrap(maybeSnapshot)
    let model = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: workspaceTabID))
    let search = PendingFileSnapshotPaletteSearch()
    let old = RootSearchRowFixture.action(actionID: "test.old")
    let current = RootSearchRowFixture.action(actionID: "test.current")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, trigger, publish in
        _ = publish(await search.sections(for: query.rawValue, trigger: trigger), "complete")
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    FileSearchPaletteObservation(
      controller: controller,
      fileSearchRuntimeStore: runtime.fileSearchRuntimeStore
    ).start()

    controller.open(context: context)
    controller.updateQuery("same")
    let inputStarted = await search.waitUntilRequested("same", count: 1)
    XCTAssertTrue(inputStarted)

    let addedRecord = try FileSearchRecord(
      rootPath: rootURL.path,
      absolutePath: rootURL.appendingPathComponent("Added.swift").path,
      kind: .file
    )
    model.publishStored(root: snapshot.root, status: snapshot.status, records: [addedRecord])
    let refreshStarted = await search.waitUntilRequested("same", count: 2)
    XCTAssertTrue(refreshStarted)
    let triggers = await search.triggers(for: "same")
    XCTAssertEqual(triggers, [.input, .sourceRefresh])

    await search.resolveNext("same", rows: [old])
    await Task.yield()
    XCTAssertNotEqual(controller.selectedRow?.id, old.id)

    await search.resolveNext("same", rows: [current])
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.selectedRow?.id, current.id)
  }

  func testPaletteRootSearchUsesComposerSurfaceWithoutDroppingTerminalTarget() throws {
    let terminalPane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal 1"
    )
    let capturedContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab 1"),
      selectedPane: terminalPane,
      deliveryTargetPane: terminalPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: terminalPane.id)
    )

    let activeContexts = CommandPaletteSurfaceContextDeriver.activeContexts(
      capturedOwner: FocusTransitionOwner.composer,
      context: capturedContext
    )

    XCTAssertEqual(capturedContext.commandDeliveryTargetPane?.id, terminalPane.id)
    XCTAssertEqual(capturedContext.lastTerminalLikePane?.id, terminalPane.id)
    XCTAssertTrue(activeContexts.contains(ActionContext.composer))
    XCTAssertEqual(
      activeContexts, [.composer, .terminalPane, .pane, .workspaceTab, .workspace])

    let source = try ActionRootSearchSource(
      registry: ActionRegistry(descriptors: [
        Self.paletteRootSearchDescriptor(
          id: "composer.expand",
          title: "Expand Composer",
          category: .composer,
          context: .composer
        ),
        Self.paletteRootSearchDescriptor(
          id: "pane.close",
          title: "Close Pane",
          category: .pane,
          context: .pane
        ),
      ]),
      shortcutLabels: [:]
    )
    let rootSearchContext = RootSearchContext(
      capturedActionContext: capturedContext,
      activeContexts: activeContexts,
      paletteOpen: true
    )
    let result = RootSearchEngine().search(
      "",
      rows: source.rows(context: rootSearchContext),
      usage: [:],
      context: rootSearchContext,
      limit: 10
    )

    let currentSurfaceRows =
      result.sections.first { $0.title == "Pane" }?.rows ?? []
    XCTAssertEqual(
      Set(currentSurfaceRows.map { $0.actionID?.rawValue }), ["composer.expand", "pane.close"])
  }

  func testPaletteDispatchUnavailableActionRecordsActivityEvent() async throws {
    let database = try Self.migratedDatabase()
    let shellActions = ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "diagnostics.copy_action_context"
    )
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
    XCTAssertEqual(events[0].draft.diagnosticCode, "missing_action_context_copy")
  }

  func testPaletteSearchDoesNotBlockOnUsageScoreLoad() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let loadStarted = expectation(description: "Usage score load started")
    let loadCompleted = expectation(description: "Usage score load completed")
    let loader = ControlledUsageScoreLoader(
      scores: [:], started: loadStarted, completed: loadCompleted)
    defer { loader.release() }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        loader.load()
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    XCTAssertFalse(runtime.commandPaletteController.flatRows.isEmpty)
    await fulfillment(of: [loadStarted], timeout: 10)
    runtime.commandPaletteController.updateQuery("copy")

    XCTAssertTrue(loader.isWaitingForRelease)
    XCTAssertEqual(runtime.commandPaletteController.query, "copy")
    XCTAssertFalse(runtime.commandPaletteController.flatRows.isEmpty)
    loader.release()
    await fulfillment(of: [loadCompleted], timeout: 10)
    await runtime.waitForPendingCommandUsageLoad()
  }

  func testCommandPaletteRowsUseLeaderOnlyShortcutDisplay() async throws {
    let database = try Self.migratedDatabase()
    let configuration = Self.configuration(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["c"]),
            value: .action("diagnostics.copy_action_context", payload: [:])
          ))
      ])
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy action context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertEqual(runtime.commandPaletteController.flatRows.first?.shortcut?.strokes.dropFirst(), [["c"]])
  }

  func testPaletteRefreshesWhenPersistedUsageScoresLoad() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let loadStarted = expectation(description: "Usage score load started")
    let loadCompleted = expectation(description: "Usage score load completed")
    let loader = ControlledUsageScoreLoader(
      scores: ["diagnostics.copy_action_context": 80],
      started: loadStarted,
      completed: loadCompleted
    )
    defer { loader.release() }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        loader.load()
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    await fulfillment(of: [loadStarted], timeout: 10)

    XCTAssertNotEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")

    loader.release()
    await fulfillment(of: [loadCompleted], timeout: 10)
    await runtime.waitForPendingCommandUsageLoad()

    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testInitialUsageScoreLoadCannotOverwriteRecordedUse() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let loadStarted = expectation(description: "Usage score load started")
    let loadCompleted = expectation(description: "Usage score load completed")
    let loader = ControlledUsageScoreLoader(
      scores: [:], started: loadStarted, completed: loadCompleted)
    defer { loader.release() }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        if loader.loadCount == 0 { return loader.load() }
        return try CommandUsageStore(database: database).frecencyScores()
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    await fulfillment(of: [loadStarted], timeout: 10)
    runtime.commandPaletteController.updateQuery("copy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.waitForPendingCommandUsageWrites()

    XCTAssertEqual(loader.loadCount, 1)
    loader.release()
    await fulfillment(of: [loadCompleted], timeout: 10)
    await runtime.waitForPendingCommandUsageLoad()

    runtime.commandPaletteController.open(context: ActionContextSnapshot())

    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testPaletteDispatchUnavailableActionCarriesTraceContextToActivityEvent() async throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let activityEventStore = ActivityEventStore(database: database)
    let shellActions = ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    XCTAssertEqual(event.actionID, "diagnostics.copy_action_context")
    let eventTraceID = try XCTUnwrap(event.traceID)
    let eventSpanID = try XCTUnwrap(event.spanID)

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)

    XCTAssertEqual(eventTraceID, traceID)
    XCTAssertEqual(eventSpanID, spanID)

    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "command_palette")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")
  }

  private static func paletteRootSearchDescriptor(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: category,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
  }

  private static func configuration(keymap: IbudoKeymap) -> ConfigurationBootstrapResult {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    return ConfigurationBootstrapResult(
      config: .defaults,
      keymap: keymap,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )
  }
}

private final class CommandPaletteSSHProfileLoaderRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private let results: [SSHProfileReadResult]
  private var calls = 0

  init(results: [SSHProfileReadResult]) {
    self.results = results
  }

  var callCount: Int { lock.withLock { calls } }

  func load() throws -> [SSHProfileReadResult] {
    lock.withLock { calls += 1 }
    return results
  }
}

private final class ControlledUsageScoreLoader: @unchecked Sendable {
  private let condition = NSCondition()
  private let scores: [ActionID: Int]
  private let started: XCTestExpectation
  private let completed: XCTestExpectation
  private var released = false
  private var waitingForRelease = false
  private var loads = 0

  init(
    scores: [ActionID: Int],
    started: XCTestExpectation,
    completed: XCTestExpectation
  ) {
    self.scores = scores
    self.started = started
    self.completed = completed
  }

  func load() -> [ActionID: Int] {
    condition.lock()
    loads += 1
    waitingForRelease = true
    started.fulfill()
    while !released {
      condition.wait()
    }
    waitingForRelease = false
    condition.unlock()
    completed.fulfill()
    return scores
  }

  var isWaitingForRelease: Bool {
    condition.withLock { waitingForRelease }
  }

  var loadCount: Int {
    condition.withLock { loads }
  }

  func release() {
    condition.withLock {
      released = true
      condition.broadcast()
    }
  }
}

@MainActor
private final class RecordingPaletteFocusTerminalAdapter: TerminalRuntimeAdapter {
  private(set) var focusedPaneContentIDs: [PaneContentID] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}
