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

@MainActor
final class RuntimeLaunchBootstrapFilePreviewTests: XCTestCase {
  func testChooseLocalFileCancellationDoesNotOpenPaneOrDispatchOpen() async throws {
    var observedActions: [ActionID] = []
    var chooserWasPresented = false
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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
      filesServices: .localFixture,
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

    _ = runtime.paneCreateServer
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
    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview } == true
    }
    XCTAssertEqual(chooserInitialDirectory?.path, directory.path)
    XCTAssertEqual(observedActions, ["file_preview.open"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.last?.kind, .filePreview)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.last?.filePreviewContext?.location.path,
      fileURL.path)
  }

  func testPaneFocusActionKeepsFilePreviewFocusPendingWithoutAttachedHost() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("readme.txt")
    try "Preview".write(to: fileURL, atomically: true, encoding: .utf8)
    var observedActions: [ActionID] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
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

    _ = runtime.paneCreateServer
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
    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview } == true
    }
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
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      previewPane.id
    )
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
    XCTAssertNil(runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane)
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
      filesServices: .localFixture,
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
    _ = try await runtime.dispatchPreviewOpen(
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

}

@MainActor
private func runtime(
  tmuxCommandRunner: any TmuxCommandRunning,
  defaultTerminalCWD: String = "/repo",
  localFilePreviewChooser: @escaping LocalFilePreviewChooser
) throws -> IbudoRuntime {
  try RuntimeLaunchBootstrap.runtime(
    filesServices: .localFixture,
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
