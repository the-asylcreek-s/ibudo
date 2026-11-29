import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistryTests {
  @Test func testPrepareIsIdempotentForLivePaneContentID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    let first = registry.prepareLocalTerminal(request)
    let second = registry.prepareLocalTerminal(request)

    #expect(first.handleID == second.handleID)
    #expect(first.state == .running)
    #expect(second.state == .running)
    #expect(adapter.prepareCallCount == 1)
  }

  @Test func testDestroyedHandleIsRetiredAndNotPreparedAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.destroy(request.paneContentID)
    let retired = registry.prepareLocalTerminal(request)

    #expect(retired.handleID == request.paneContentID)
    #expect(retired.state == .destroyed)
    #expect(adapter.prepareCallCount == 1)
    #expect(adapter.destroyedPaneContentIDs == [request.paneContentID])
  }

  @Test func testStaleProcessExitAfterDestroyIsIgnored() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.destroy(request.paneContentID)
    events.removeAll()
    registry.processExited(request.paneContentID, status: .exited(code: 0))

    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .destroyed)
    #expect(adapter.closeCallCount == 0)
    #expect(adapter.destroyedPaneContentIDs == [request.paneContentID])
    #expect(events.count == 1)
    #expect(events.first?.name == "terminal.lifecycle.process_exit_stale")
    #expect(events.first?.workspaceTabID == request.workspaceTabID)
    #expect(events.first?.paneContentID == request.paneContentID)
    #expect(events.first?.requestedCWD == request.requestedCWD)
    #expect(events.first?.effectiveCWD == request.requestedCWD)
    #expect(events.first?.state == .destroyed)
  }

  @Test func testStaleProcessExitForMissingPaneIsIgnoredAndTraced() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let paneContentID = PaneContentID("missing-pane")

    registry.processExited(paneContentID, status: .exited(code: 0))

    #expect(registry.debugSnapshot(for: paneContentID) == nil)
    #expect(adapter.closeCallCount == 0)
    #expect(adapter.destroyedPaneContentIDs == [])
    XCTAssertEqual(
      events,
      [
        TerminalRuntimeTraceEvent(
          name: "terminal.lifecycle.process_exit_stale",
          paneContentID: paneContentID,
          state: .destroyed
        )
      ]
    )
  }

  @Test func testHostViewAfterDestroyDoesNotAskAdapterToRecreateHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.hostView(for: request.paneContentID)
    registry.destroy(request.paneContentID)
    let retiredHost = registry.hostView(for: request.paneContentID)

    #expect(adapter.hostCreationCount == 1)
    #expect(retiredHost.accessibilityIdentifier() == "ibudo-terminal-retired-pane-terminal")
  }

  @Test func testHostViewAfterProcessExitReturnsRetiredHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    registry.processExited(request.paneContentID, status: .exited(code: 0))
    let retiredHost = registry.hostView(for: request.paneContentID)

    #expect(adapter.hostCreationCount == 1)
    #expect(adapter.destroyedPaneContentIDs == [request.paneContentID])
    #expect(retiredHost !== liveHost)
    #expect(retiredHost.accessibilityIdentifier() == "ibudo-terminal-retired-pane-terminal")
  }

  @Test func testHostViewAfterSurfaceFailureReturnsAdapterFailedHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    adapter.emitLifecycle(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalSurfaceCreationFailed
    )
    let failedHost = registry.hostView(for: request.paneContentID)

    #expect(adapter.hostViewRequests == [request.paneContentID, request.paneContentID])
    #expect(failedHost !== liveHost)
    #expect(failedHost.accessibilityIdentifier() == "ibudo-terminal-failed-pane-terminal")
  }

  @Test func testHostViewForUnpreparedPaneDoesNotAskAdapterOrCacheRetiredHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    let retiredHost = registry.hostView(for: request.paneContentID)
    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)

    #expect(retiredHost.accessibilityIdentifier() == "ibudo-terminal-retired-pane-terminal")
    #expect(adapter.hostCreationCount == 1)
    #expect(retiredHost !== liveHost)
    XCTAssertEqual(
      events.first,
      TerminalRuntimeTraceEvent(
        name: "terminal.lifecycle.host_view_stale",
        paneContentID: request.paneContentID,
        state: .destroyed
      )
    )
  }

  @Test func testPrepareFailsWhenAdapterReturnsMismatchedHandleID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .running(PaneContentID("other-pane"))

    let result = registry.prepareLocalTerminal(request)

    #expect(result.handleID == request.paneContentID)
    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalHandleMismatch)
    #expect(!registry.isRunning(request.paneContentID))
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  @Test func testPrepareFailureWithMismatchedPaneIDReportsRequestedPaneID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: PaneContentID("other-pane"))
    )

    let result = registry.prepareLocalTerminal(request)

    #expect(result.handleID == request.paneContentID)
    #expect(result.paneContentID == request.paneContentID)
    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalHandleMismatch)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  @Test func testPreparePreservesAdapterReadinessStateBeforeRunning() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .waitingForWindow
    )

    let result = registry.prepareLocalTerminal(request)

    #expect(result.handleID == request.paneContentID)
    #expect(result.state == .waitingForWindow)
    #expect(!result.isRunning)
    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .waitingForWindow)
  }

  @Test func testPrepareRejectsInvalidAdapterReadinessState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .destroyed
    )

    let result = registry.prepareLocalTerminal(request)

    #expect(result.handleID == request.paneContentID)
    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalRuntimeUnavailable)
    #expect(!registry.isRunning(request.paneContentID))
  }

  @Test func testResizeRoutesToLiveHandleWithoutPreparingAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.resize(request.paneContentID, to: CGSize(width: 800, height: 600), scale: 2)

    #expect(adapter.prepareCallCount == 1)
    XCTAssertEqual(
      adapter.resizeRequests,
      [
        .init(paneContentID: request.paneContentID, size: CGSize(width: 800, height: 600), scale: 2)
      ])
  }

  @Test func testFocusRoutesToLiveHandleWithoutPreparingAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)

    #expect(adapter.prepareCallCount == 1)
    #expect(adapter.focusedPaneContentIDs == [request.paneContentID])
  }

  @Test func testPasteTextToRunningLocalTerminalDeliversExactTextAndRestoresPasteboard() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
    adapter.clipboardTextProvider = { pasteboard.string }
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()
    let text = "  echo hello\nprintf 'kept'  \n"

    _ = registry.prepareLocalTerminal(request)
    let result = registry.pasteText(text, to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(adapter.deliveredPasteTexts == [text])
    #expect(pasteboard.string == "existing clipboard")
    #expect(
      pasteboard.operations == [
        .snapshot,
        .canRestore("existing clipboard"),
        .write(text),
        .restore("existing clipboard"),
      ])
  }

  @Test func testHeadlessAdapterRecordsExactInjectedPasteboardTextAndRestoresPasteboard() {
    let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
    let adapter = HeadlessTerminalRuntimeAdapter(clipboardTextProvider: { pasteboard.string })
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()
    let text = "\n  printf 'kept exactly'  \n"

    _ = registry.prepareLocalTerminal(request)
    registry.surfaceLifecycleChanged(request.paneContentID, state: .running)
    let result = registry.pasteText(text, to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(adapter.deliveredPasteTexts == [text])
    #expect(pasteboard.string == "existing clipboard")
  }

  @Test func testPasteTextUnavailableForMissingAndNonRunningHandlesWithoutPasteboardMutation() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let missingPaneContentID = PaneContentID("missing-pane")
    let pendingRequest = launchRequest(paneContentID: PaneContentID("pending-pane"))
    adapter.prepareResults[pendingRequest.paneContentID] = .prepared(
      pendingRequest.paneContentID,
      state: .pendingSurface
    )

    let missingResult = registry.pasteText("echo missing", to: missingPaneContentID)
    _ = registry.prepareLocalTerminal(pendingRequest)
    let pendingResult = registry.pasteText("echo pending", to: pendingRequest.paneContentID)

    #expect(
      missingResult
        == .unavailable(
          missingPaneContentID,
          reason: "Terminal is not running.",
          diagnosticCode: "terminal_paste_not_running"
        ))
    #expect(
      pendingResult
        == .unavailable(
          pendingRequest.paneContentID,
          reason: "Terminal is not running.",
          diagnosticCode: "terminal_paste_not_running"
        ))
    #expect(adapter.deliveredPasteTexts.isEmpty)
    #expect(pasteboard.operations.isEmpty)
    #expect(pasteboard.string == "existing clipboard")
  }

  @Test func testPasteTextUnavailableForEveryNonRunningRegistryState() {
    let unavailableStates: [TerminalRuntimeState] = [
      .recorded,
      .pendingSurface,
      .waitingForWindow,
      .waitingForSize,
      .closing,
      .destroyed,
      .failed,
    ]

    for state in unavailableStates {
      let adapter = RecordingTerminalRuntimeAdapter()
      let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
      let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
      let request = launchRequest(paneContentID: PaneContentID("pane-\(state.rawValue)"))

      switch state {
      case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize:
        adapter.prepareResults[request.paneContentID] = .prepared(
          request.paneContentID,
          state: state
        )
        _ = registry.prepareLocalTerminal(request)
      case .closing:
        _ = registry.prepareLocalTerminal(request)
        _ = registry.close(request.paneContentID, reason: .userRequested)
      case .destroyed:
        _ = registry.prepareLocalTerminal(request)
        registry.destroy(request.paneContentID)
      case .failed:
        adapter.prepareResults[request.paneContentID] = .failed(
          .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
        )
        _ = registry.prepareLocalTerminal(request)
      case .running:
        Issue.record("running is not an unavailable paste state")
      }

      let result = registry.pasteText("echo \(state.rawValue)", to: request.paneContentID)

      #expect(
        result
          == .unavailable(
            request.paneContentID,
            reason: "Terminal is not running.",
            diagnosticCode: "terminal_paste_not_running"
          ))
      #expect(adapter.deliveredPasteTexts.isEmpty)
      #expect(pasteboard.operations.isEmpty)
    }
  }

  @Test func testPasteTextFailsWhenPasteboardSnapshotWriteOrPasteFails() {
    let paneContentID = PaneContentID("pane-terminal")

    let snapshotFailure = pasteResult(snapshotSucceeds: false, paneContentID: paneContentID)
    #expect(
      snapshotFailure
        == .failed(
          paneContentID,
          message: "Could not snapshot the pasteboard.",
          diagnosticCode: "terminal_pasteboard_snapshot_failed"
        ))

    let writeFailure = pasteResult(writeSucceeds: false, paneContentID: paneContentID)
    #expect(
      writeFailure
        == .failed(
          paneContentID,
          message: "Could not write text to the pasteboard.",
          diagnosticCode: "terminal_pasteboard_write_failed"
        ))

    let pasteFailure = pasteResult(pasteSucceeds: false, paneContentID: paneContentID)
    #expect(
      pasteFailure
        == .failed(
          paneContentID,
          message: "Terminal paste binding failed.",
          diagnosticCode: "terminal_paste_binding_failed"
        ))
  }

  @Test func pasteSucceedsEvenWhenClipboardRestoreFails() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "original")
    pasteboard.restoreSucceeds = false
    adapter.clipboardTextProvider = { pasteboard.string }
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()
    _ = registry.prepareLocalTerminal(request)

    let result = registry.pasteText("echo hello", to: request.paneContentID)

    #expect(adapter.deliveredPasteTexts == ["echo hello"])
    #expect(pasteboard.operations.last == .restore("original"))

    #expect(
      result == .deliveredWithPasteboardRestoreFailure(
        request.paneContentID,
        message: "Could not restore the pasteboard.",
        diagnosticCode: "terminal_pasteboard_restore_failed"
      )
    )
  }

  @Test func testPasteTextRestoresPasteboardAfterPasteBindingFailure() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
    adapter.pasteSucceeds = false
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.pasteText("echo failure", to: request.paneContentID)

    #expect(pasteboard.string == "existing clipboard")
    #expect(
      pasteboard.operations
        == [
          .snapshot,
          .canRestore("existing clipboard"),
          .write("echo failure"),
          .restore("existing clipboard"),
        ]
    )
  }

  @Test func testPasteTextRestoresNonStringPasteboardItemData() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let item = RecordingPasteboardItemData(
      types: [
        "public.rtf": Data("{\\rtf1 rich}".utf8),
        "public.html": Data("<b>rich</b>".utf8),
      ]
    )
    let pasteboard = RecordingTerminalPasteboard(initialText: nil, itemData: [item])
    adapter.clipboardTextProvider = { pasteboard.string }
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let result = registry.pasteText("echo replacement", to: request.paneContentID)

    #expect(result == .delivered(request.paneContentID))
    #expect(pasteboard.itemData == [item])
  }

  @Test func testPasteTextReportsSnapshotFailureWhenDeclaredItemDataCannotBeRead() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let item = RecordingPasteboardItemData(
      declaredTypes: ["public.rtf", "public.html"],
      types: ["public.rtf": Data("{\\rtf1 rich}".utf8)]
    )
    let pasteboard = RecordingTerminalPasteboard(initialText: nil, itemData: [item])
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let result = registry.pasteText("echo replacement", to: request.paneContentID)

    #expect(
      result
        == .failed(
          request.paneContentID,
          message: "Could not snapshot the pasteboard.",
          diagnosticCode: "terminal_pasteboard_snapshot_failed"
        ))
    #expect(pasteboard.string == nil)
    #expect(pasteboard.itemData == [item])
  }

  @Test func testPasteTextReportsRestoreFailureWhenItemDataCannotBeWritten() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let item = RecordingPasteboardItemData(types: ["public.rtf": Data("{\\rtf1 rich}".utf8)])
    let pasteboard = RecordingTerminalPasteboard(initialText: nil, itemData: [item])
    adapter.clipboardTextProvider = { pasteboard.string }
    pasteboard.restoreFailureType = "public.rtf"
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let result = registry.pasteText("echo replacement", to: request.paneContentID)

    #expect(
      result
        == .failed(
          request.paneContentID,
          message: "Could not restore the pasteboard.",
          diagnosticCode: "terminal_pasteboard_restore_failed"
        ))
    #expect(adapter.deliveredPasteTexts.isEmpty)
    #expect(pasteboard.string == nil)
    #expect(pasteboard.itemData == [item])
    #expect(pasteboard.operations == [.snapshot, .canRestore(nil)])
  }

  @Test func testPasteboardRestorePreparationFailureLeavesCurrentContentsUnchanged() throws {
    let pasteboard = RecordingTerminalPasteboard(initialText: "snippet text")
    pasteboard.restoreFailureType = "public.rtf"
    let snapshotItem = try #require(
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(
          declaredTypes: ["public.rtf"],
          dataByType: ["public.rtf": Data("{\\rtf1 rich}".utf8)]
        )
      )
    )
    let snapshot = TerminalPasteboardSnapshot(string: nil, items: [snapshotItem])

    let result = pasteboard.restore(snapshot)

    #expect(!result)
    #expect(pasteboard.string == "snippet text")
    #expect(pasteboard.itemData.isEmpty)
  }

  @Test func testAppKitPasteboardRestorePreparationFailureLeavesNamedPasteboardUnchanged() throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ibudo-paste-test-\(UUID().uuidString)"))
    pasteboard.clearContents()
    #expect(pasteboard.setString("existing clipboard", forType: .string))
    let adapterPasteboard = AppKitTerminalPasteboard(
      pasteboard: pasteboard,
      itemFactory: { FailingPasteboardItem(failingType: "public.rtf") }
    )
    let snapshotItem = try #require(
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(
          declaredTypes: ["public.rtf"],
          dataByType: ["public.rtf": Data("{\\rtf1 rich}".utf8)]
        )
      )
    )
    let snapshot = TerminalPasteboardSnapshot(string: nil, items: [snapshotItem])

    let result = adapterPasteboard.restore(snapshot)

    #expect(!result)
    #expect(pasteboard.string(forType: .string) == "existing clipboard")
    pasteboard.clearContents()
  }

  @Test func testAppKitPasteboardRestorePreservesRichItemsOnNamedPasteboard() throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ibudo-paste-test-\(UUID().uuidString)"))
    let adapterPasteboard = AppKitTerminalPasteboard(pasteboard: pasteboard)
    let snapshotItem = try #require(
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(
          declaredTypes: ["public.rtf", "public.html"],
          dataByType: [
            "public.rtf": Data("{\\rtf1 rich}".utf8),
            "public.html": Data("<b>rich</b>".utf8),
          ]
        )
      )
    )
    let snapshot = TerminalPasteboardSnapshot(string: nil, items: [snapshotItem])

    let result = adapterPasteboard.restore(snapshot)

    #expect(result)
    let restoredItem = try #require(pasteboard.pasteboardItems?.first)
    #expect(
      restoredItem.data(forType: NSPasteboard.PasteboardType("public.rtf"))
        == Data("{\\rtf1 rich}".utf8))
    #expect(
      restoredItem.data(forType: NSPasteboard.PasteboardType("public.html"))
        == Data("<b>rich</b>".utf8))
    pasteboard.clearContents()
  }

  @Test func testPasteTextReportsRestoreFailureWhenWriteAndRestoreBothFail() {
    let paneContentID = PaneContentID("pane-terminal")
    let result = pasteResult(
      writeSucceeds: false,
      restoreSucceeds: false,
      paneContentID: paneContentID
    )

    #expect(
      result
        == .failed(
          paneContentID,
          message: "Could not restore the pasteboard.",
          diagnosticCode: "terminal_pasteboard_restore_failed"
        ))
  }

  @Test func testPasteboardItemSnapshotRequiresDataForEveryDeclaredType() {
    let item = RecordingPasteboardReadableItem(
      declaredTypes: ["public.rtf", "public.html"],
      dataByType: ["public.rtf": Data("{\\rtf1 rich}".utf8)]
    )

    #expect(TerminalPasteboardItemSnapshot.snapshot(item) == nil)
  }

  @Test func testPasteboardItemSnapshotRestoreRequiresEveryTypeWriteToSucceed() throws {
    let snapshot = try #require(
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(
          declaredTypes: ["public.rtf", "public.html"],
          dataByType: [
            "public.rtf": Data("{\\rtf1 rich}".utf8),
            "public.html": Data("<b>rich</b>".utf8),
          ]
        )
      )
    )
    let writer = RecordingPasteboardWritableItem(failingType: "public.html")

    #expect(!snapshot.restore(to: writer))
    #expect(writer.dataByType == ["public.rtf": Data("{\\rtf1 rich}".utf8)])
  }

  @Test func testGhosttyClipboardPasteActionUsesPasteFromClipboardBinding() {
    let paneContentID = PaneContentID("pane-terminal")
    let invoker = RecordingTerminalBindingInvoker(result: true)

    let result = GhosttyTerminalRuntimeAdapter.deliverClipboardPaste(
      to: paneContentID,
      invokeBinding: invoker.performBindingAction
    )

    #expect(result)
    #expect(invoker.actions == ["paste_from_clipboard"])
  }

  func launchRequest(
    paneContentID: PaneContentID = PaneContentID("pane-terminal")
  ) -> LocalTerminalLaunchRequest {
    return LocalTerminalLaunchRequest(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: paneContentID,
      paneIndex: 0,
      requestedCWD: "/tmp/project",
      environment: ["TERM": "xterm-256color"],
      profileID: "default"
    )
  }

  func pasteResult(
    snapshotSucceeds: Bool = true,
    writeSucceeds: Bool = true,
    pasteSucceeds: Bool = true,
    restoreSucceeds: Bool = true,
    paneContentID: PaneContentID
  ) -> TerminalPasteDeliveryResult {
    let adapter = RecordingTerminalRuntimeAdapter()
    let pasteboard = RecordingTerminalPasteboard(initialText: "existing clipboard")
    pasteboard.snapshotSucceeds = snapshotSucceeds
    pasteboard.writeSucceeds = writeSucceeds
    pasteboard.restoreSucceeds = restoreSucceeds
    adapter.pasteSucceeds = pasteSucceeds
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let request = launchRequest(paneContentID: paneContentID)

    _ = registry.prepareLocalTerminal(request)
    return registry.pasteText("echo hello", to: request.paneContentID)
  }
}
