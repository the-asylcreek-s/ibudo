import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapFilePreviewTests: XCTestCase {
  func testChooseLocalFileCancellationDoesNotOpenPaneOrDispatchOpen() async throws {
    var observedActions: [ActionID] = []
    var chooserWasPresented = false
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in observedActions.append(request.id) },
      localFilePreviewChooser: { _ in
        chooserWasPresented = true
        return .cancelled
      }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "file_preview.choose_local_file")
      )
    )
    let presentedChooser = await waitUntil { chooserWasPresented }
    XCTAssertTrue(presentedChooser)
    XCTAssertEqual(observedActions, [])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter {
        $0.kind == PaneKind.filePreview
      }.count,
      0
    )
  }

  func testChooseLocalFileRecordsUnavailableCompletionDiagnosticWithoutObserverResult()
    async throws
  {
    let unavailable = ActionUnavailable(
      reason: "File preview chooser is unavailable.",
      diagnosticCode: "file_preview_chooser_unavailable"
    )
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: database)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    var observedResults: [(ActionID, ActionDispatchResult)] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, result in observedResults.append((request.id, result)) },
      localFilePreviewChooser: { _ in .unavailable(unavailable) }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "file_preview.choose_local_file")
      )
    )
    let recordedUnavailableDiagnostic = await waitUntil {
      (try? activityStore.recent(limit: 10).contains {
        $0.draft.eventType == "command.dispatch.unavailable"
          && $0.draft.actionID == "file_preview.choose_local_file"
          && $0.draft.diagnosticCode == "file_preview_chooser_unavailable"
      }) == true
    }
    XCTAssertTrue(recordedUnavailableDiagnostic)
    XCTAssertTrue(observedResults.isEmpty)
    XCTAssertTrue(
      lines.lines.contains {
        $0.contains(#""name":"file_preview.choose_local_file.completion""#)
          && $0.contains(#""diagnostic.code":"file_preview_chooser_unavailable""#)
      }
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter {
        $0.kind == PaneKind.filePreview
      }.count,
      0
    )
  }

  func testChooseLocalFileRecordsFailedCompletionDiagnosticWithoutObserverResult() async throws {
    let failure = ActionDispatchFailure(
      message: "File preview chooser failed.",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "file_preview.choose_local_file",
        domain: .fileTree,
        severity: .error,
        recovery: .retryable,
        message: "File preview chooser failed.",
        diagnosticCode: "file_preview_chooser_failed"
      )
    )
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: database)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    var observedResults: [(ActionID, ActionDispatchResult)] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, result in observedResults.append((request.id, result)) },
      localFilePreviewChooser: { _ in .failed(failure) }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "file_preview.choose_local_file")
      )
    )
    let recordedFailureDiagnostic = await waitUntil {
      (try? activityStore.recent(limit: 10).contains {
        $0.draft.eventType == "command.dispatch.failed"
          && $0.draft.actionID == "file_preview.choose_local_file"
          && $0.draft.diagnosticCode == "file_preview_chooser_failed"
      }) == true
    }
    XCTAssertTrue(recordedFailureDiagnostic)
    XCTAssertTrue(observedResults.isEmpty)
    XCTAssertTrue(
      lines.lines.contains {
        $0.contains(#""name":"file_preview.choose_local_file.completion""#)
          && $0.contains(#""diagnostic.code":"file_preview_chooser_failed""#)
      }
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter {
        $0.kind == PaneKind.filePreview
      }.count,
      0
    )
  }

  func testChooseLocalFileDispatchesOpenWithSelectedPathAndLastTerminalCWD() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("readme.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    var chooserInitialDirectory: URL?
    var observedActions: [ActionID] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in observedActions.append(request.id) },
      defaultTerminalCWD: directory.path,
      localFilePreviewChooser: { initialDirectory in
        chooserInitialDirectory = initialDirectory
        return .selected(try! LocalFileLocation(path: fileURL.path))
      }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "file_preview.choose_local_file")
      )
    )
    let dispatchedOpen = await waitUntil { observedActions == ["file_preview.open"] }
    XCTAssertTrue(dispatchedOpen)
    XCTAssertEqual(chooserInitialDirectory?.path, directory.path)
    XCTAssertEqual(observedActions, ["file_preview.open"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.last?.kind, .filePreview)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.filePreviewContext?.location.path,
      fileURL.path)
  }

  func testPaneFocusActionClaimsFilePreviewKeyboardOwnership() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("readme.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    var observedActions: [ActionID] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in observedActions.append(request.id) },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: directory.path,
      localFilePreviewChooser: { _ in
        .selected(try! LocalFileLocation(path: fileURL.path))
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let chooseResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      chooseResult,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let dispatchedOpen = await waitUntil { observedActions == ["file_preview.open"] }
    XCTAssertTrue(dispatchedOpen)
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )

    let terminalFocusResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      terminalFocusResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )

    let previewFocusResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string(previewPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      previewFocusResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, surface.paneID(for: previewPane.id))
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      previewPane.id
    )
  }

  func testChooseLocalFileUsesResolverDerivedLastTerminalCWD() async throws {
    let defaultDirectory = try runtimeTemporaryDirectory()
    let providerDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: defaultDirectory)
      try? FileManager.default.removeItem(at: providerDirectory)
    }
    let fileURL = providerDirectory.appendingPathComponent("provider-readme.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    var chooserInitialDirectory: URL?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: defaultDirectory.path,
      localFilePreviewChooser: { initialDirectory in
        chooserInitialDirectory = initialDirectory
        return .selected(try! LocalFileLocation(path: fileURL.path))
      }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: providerDirectory.path,
        instanceID: "nvim-1",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "file_preview.choose_local_file")
      )
    )
    let receivedInitialDirectory = await waitUntil { chooserInitialDirectory != nil }
    XCTAssertTrue(receivedInitialDirectory)
    XCTAssertEqual(chooserInitialDirectory?.path, providerDirectory.path)
  }

  func testChooseLocalFileUsesRefreshedTmuxCWD() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/new",
        listedPaneCWD: "/new"
      )
    )
    var chooserInitialDirectory: URL?
    let runtime = try runtime(tmuxCommandRunner: runner) { initialDirectory in
      chooserInitialDirectory = initialDirectory
      return .cancelled
    }
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    var stale = availableProvider()
    stale.activePaneCWD = "/old"
    runtime.recordTmuxTerminalContextProvider(stale, for: paneID)
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let receivedRefreshedCWD = await waitUntil { chooserInitialDirectory?.path == "/new" }
    XCTAssertTrue(receivedRefreshedCWD)
  }

  func testChooseLocalFileUsesLastTerminalTmuxCWDWhenFilePreviewIsFocused() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("focused-preview.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/terminal",
        listedPaneCWD: "/terminal"
      )
    )
    var chooserInitialDirectory: URL?
    let runtime = try runtime(tmuxCommandRunner: runner) { initialDirectory in
      chooserInitialDirectory = initialDirectory
      return .cancelled
    }
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let terminalPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        identityHint(tabID: tabID, paneID: terminalPaneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    var stale = availableProvider()
    stale.activePaneCWD = "/old"
    runtime.recordTmuxTerminalContextProvider(stale, for: terminalPaneID)
    await runner.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let receivedTerminalCWD = await waitUntil { chooserInitialDirectory?.path == "/terminal" }
    XCTAssertTrue(receivedTerminalCWD)
  }

  func testChooseLocalFilePreservesDispatchContextAcrossScheduledChooser() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/captured",
        listedPaneCWD: "/captured"
      )
    )
    await runner.setCommandDelay(nanoseconds: 300_000_000)
    var chooserInitialDirectory: URL?
    let runtime = try runtime(tmuxCommandRunner: runner) { initialDirectory in
      chooserInitialDirectory = initialDirectory
      return .cancelled
    }
    let capturedTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let capturedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        identityHint(tabID: capturedTabID, paneID: capturedPaneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    var stale = availableProvider()
    stale.activePaneCWD = "/old"
    runtime.recordTmuxTerminalContextProvider(stale, for: capturedPaneID)
    await runner.resetCommands()
    let capturedContext = runtime.currentActionContext()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: capturedContext
    )
    try await runner.waitForCommand(named: "list-clients")
    XCTAssertEqual(runtime.workspaceTabStore.createTab(), .created("tab-2"))
    await runner.setCommandDelay(nanoseconds: 0)

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let receivedCapturedCWD = await waitUntil { chooserInitialDirectory?.path == "/captured" }
    XCTAssertTrue(receivedCapturedCWD)
  }

  func testChooseLocalFilePreservesDispatchContextWhenCapturedTabCloses() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setOutputs(
      .available(
        socketPath: "/private/tmp/tmux-501/default",
        activePaneCWD: "/refreshed-after-close",
        listedPaneCWD: "/refreshed-after-close"
      )
    )
    await runner.setCommandDelay(nanoseconds: 300_000_000)
    var chooserInitialDirectory: URL?
    let runtime = try runtime(tmuxCommandRunner: runner, defaultTerminalCWD: "/selected") {
      initialDirectory in
      chooserInitialDirectory = initialDirectory
      return .cancelled
    }
    let capturedTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let capturedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertEqual(runtime.workspaceTabStore.createTab(), .created("tab-2"))
    XCTAssertEqual(runtime.workspaceTabStore.selectTab(capturedTabID), .selected(capturedTabID))
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        identityHint(tabID: capturedTabID, paneID: capturedPaneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    var provider = availableProvider()
    provider.activePaneCWD = "/captured-before-close"
    runtime.recordTmuxTerminalContextProvider(provider, for: capturedPaneID)
    await runner.resetCommands()
    let capturedContext = runtime.currentActionContext()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: capturedContext
    )
    try await runner.waitForCommand(named: "list-clients")
    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string(capturedTabID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    await runner.setCommandDelay(nanoseconds: 0)

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let preservedClosedTabCWD = await waitUntil {
      chooserInitialDirectory?.path == "/captured-before-close"
    }
    XCTAssertTrue(preservedClosedTabCWD)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: capturedPaneID).status,
      .notRegistered
    )
  }

  func testChooseLocalFileFallsBackWhenTmuxRefreshFails() async throws {
    let runner = RecordingTmuxCommandRunner()
    await runner.setError(.timeout)
    var chooserInitialDirectory: URL?
    let runtime = try runtime(tmuxCommandRunner: runner, defaultTerminalCWD: "/fallback") {
      initialDirectory in
      chooserInitialDirectory = initialDirectory
      return .cancelled
    }
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        identityHint(tabID: tabID, paneID: paneID, observedAt: Date()),
        instanceID: "tmux-1"
      )
    )
    runtime.recordTmuxTerminalContextProvider(availableProvider(), for: paneID)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.choose_local_file"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "file_preview.choose_local_file"))
    )
    let receivedFallbackCWD = await waitUntil { chooserInitialDirectory?.path == "/fallback" }
    XCTAssertTrue(receivedFallbackCWD)
  }

  func testOpenPreviewCreatesPaneAndStartsRuntimeLoad() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("notes.txt")
    try "Loaded preview".write(to: fileURL, atomically: true, encoding: .utf8)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.last)
    XCTAssertEqual(pane.kind, .filePreview)
    XCTAssertEqual(
      runtime.filePreviewRuntimeStore.model(for: pane.id)?.state.resolution?.detectedType, .text)
    XCTAssertTrue(lines.lines.contains { $0.contains("file.preview.open") })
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
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let openResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    await runtime.reconcileFilePreviewRuntimes()
    scheduler.runScheduled()

    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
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

    _ = runtime.actionDispatcher.dispatch(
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

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "file_preview.open"))
    )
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
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.actionDispatcher.dispatch(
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
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID

    _ = runtime.actionDispatcher.dispatch(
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

  func testOpenExistingPreviewFocusesWithoutDuplicatingAndTracesFocus() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("existing.txt")
    try "Existing".write(to: fileURL, atomically: true, encoding: .utf8)
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )
    let request = ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)])

    _ = runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext())
    await runtime.reconcileFilePreviewRuntimes()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus", payload: ["pane_id": .string("pane-1")]),
      context: runtime.currentActionContext()
    )
    let result = runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1)
    XCTAssertTrue(lines.lines.contains { $0.contains("file.preview.focus_existing") })
  }

  func testDirectDirectoryPayloadIsUnavailableAndCreatesNoPane() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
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
    XCTAssertEqual(unavailable.diagnosticCode, "file_preview_directory_unsupported")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      0)
  }

  func testTerminalFocusAfterPreviewOpenDoesNotRetargetPreviewContext() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appendingPathComponent("first.txt")
    try "First".write(to: first, atomically: true, encoding: .utf8)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }
    )

    _ = runtime.actionDispatcher.dispatch(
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

@MainActor
private func runtime(
  tmuxCommandRunner: any TmuxCommandRunning,
  defaultTerminalCWD: String = "/repo",
  localFilePreviewChooser: @escaping LocalFilePreviewChooser
) throws -> IbudoRuntime {
  try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: StorageTestFixture.migratedDatabase(),
    runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
    copyToPasteboard: { _ in },
    workspaceTabIDGenerator: .deterministic(prefix: "tab"),
    defaultTerminalCWD: defaultTerminalCWD,
    localFilePreviewChooser: localFilePreviewChooser,
    tmuxCommandRunner: tmuxCommandRunner
  )
}

private func identityHint(
  tabID: WorkspaceTabID,
  paneID: PaneContentID,
  observedAt: Date
) -> TmuxTerminalIdentityHint {
  TmuxTerminalIdentityHint(
    workspaceTabID: tabID,
    paneContentID: paneID,
    socketPath: "/private/tmp/tmux-501/default",
    socketName: nil,
    tmuxPaneID: "%3",
    serverPID: 12345,
    focusedTerminalProofSource: "pane_tty",
    focusedTerminalProofValue: "/dev/ttys001",
    observedAt: observedAt
  )
}

private func availableProvider() -> TmuxTerminalContextProviderSnapshot {
  TmuxTerminalContextProviderSnapshot(
    status: .available,
    socketPath: "/private/tmp/tmux-501/default",
    activeSessionID: "$1",
    activeWindowID: "@2",
    activePaneID: "%3",
    activePaneCWD: "/repo",
    clientIdentity: TmuxClientSnapshot(
      socketPath: "/private/tmp/tmux-501/default",
      clientTarget: "client-1",
      sessionID: "$1",
      windowID: "@2",
      paneID: "%3",
      proofSource: "pane_tty",
      proofValue: "/dev/ttys001"
    ),
    lastSeenAt: Date(),
    staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
    tmuxCapabilities: [.selectSession, .selectWindow, .selectPane],
    capabilities: [.reportActivePane, .reportLocalCWD]
  )
}

@MainActor
private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  for _ in 0..<50 {
    if predicate() {
      return true
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return predicate()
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
