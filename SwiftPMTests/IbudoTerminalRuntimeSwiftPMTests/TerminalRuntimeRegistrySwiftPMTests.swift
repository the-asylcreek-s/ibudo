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

   @Test func testPasteTextFailsWhenPasteboardSnapshotWritePasteOrRestoreFails() {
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

    let restoreFailure = pasteResult(restoreSucceeds: false, paneContentID: paneContentID)
    #expect(
      restoreFailure
        == .failed(
          paneContentID,
          message: "Could not restore the pasteboard.",
          diagnosticCode: "terminal_pasteboard_restore_failed"
        ))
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
    #expect(restoredItem.data(forType: NSPasteboard.PasteboardType("public.rtf")) == Data("{\\rtf1 rich}".utf8))
    #expect(restoredItem.data(forType: NSPasteboard.PasteboardType("public.html")) == Data("<b>rich</b>".utf8))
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

   @Test func testFocusingAnotherLiveHandleBlursPreviousHandleFirst() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let first = launchRequest(paneContentID: "pane-1")
    let second = launchRequest(paneContentID: "pane-2")

    _ = registry.prepareLocalTerminal(first)
    _ = registry.prepareLocalTerminal(second)
    registry.focus(first.paneContentID)
    registry.focus(second.paneContentID)

    #expect(adapter.focusedPaneContentIDs == ["pane-1", "pane-2"])
    #expect(adapter.blurredPaneContentIDs == ["pane-1"])
  }

   @Test func testDestroyBlursFocusedHandleBeforeDestroyingIt() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)
    registry.destroy(request.paneContentID)

    #expect(adapter.blurredPaneContentIDs == [request.paneContentID])
    #expect(adapter.destroyedPaneContentIDs == [request.paneContentID])
  }

   @Test func testCloseRoutesOnceForLiveHandle() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let first = registry.close(request.paneContentID, reason: .userRequested)
    let second = registry.close(request.paneContentID, reason: .userRequested)

    #expect(first == .closed(request.paneContentID))
    #expect(second == .closed(request.paneContentID))
    #expect(adapter.closedPaneContentIDs == [request.paneContentID])
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .closing)
  }

   @Test func testCancelCloseRestoresLiveHandleWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    #expect(adapter.closedPaneContentIDs == [request.paneContentID])
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    registry.focus(request.paneContentID)
    #expect(adapter.focusedPaneContentIDs == [request.paneContentID])
  }

   @Test func testCancelCloseNotifiesAdapterWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    #expect(adapter.cancelledPaneContentIDs == [request.paneContentID])
  }

   @Test func testFailedCloseUpdatesStateAndFailureCode() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    let result = registry.close(request.paneContentID, reason: .userRequested)

    XCTAssertEqual(
      result,
      .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    )
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

   @Test func testHostViewAfterFailedCloseReturnsAdapterFailedHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    let failedHost = registry.hostView(for: request.paneContentID)

    #expect(adapter.hostViewRequests == [request.paneContentID, request.paneContentID])
    #expect(failedHost !== liveHost)
    #expect(failedHost.accessibilityIdentifier() == "ibudo-terminal-failed-pane-terminal")
  }

   @Test func testRepeatedFailedCloseWithMismatchedPaneIDReportsRequestedPaneID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: PaneContentID("other-pane"))
    )

    _ = registry.prepareLocalTerminal(request)
    let first = registry.close(request.paneContentID, reason: .userRequested)
    let second = registry.close(request.paneContentID, reason: .userRequested)

    XCTAssertEqual(
      first,
      .failed(.init(code: .terminalHandleMismatch, paneContentID: request.paneContentID))
    )
    #expect(first == second)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

   @Test func testPrepareAfterFailedCloseReportsFailedStateAndFailureCode() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    let result = registry.prepareLocalTerminal(request)

    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalRuntimeUnavailable)
  }

   @Test func testDebugSnapshotIncludesRegistryStateFailureAndAdapterState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    adapter.snapshots[request.paneContentID] = TerminalRuntimeDebugSnapshot(
      paneContentID: request.paneContentID,
      state: .waitingForSize
    )

    let liveSnapshot = registry.debugSnapshot(for: request.paneContentID)

    #expect(liveSnapshot?.paneContentID == request.paneContentID)
    #expect(liveSnapshot?.state == .running)
    #expect(liveSnapshot?.adapterState == .waitingForSize)

    let failedRequest = launchRequest(paneContentID: PaneContentID("pane-failed"))
    adapter.prepareResults[failedRequest.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: failedRequest.paneContentID)
    )

    let failed = registry.prepareLocalTerminal(failedRequest)

    #expect(failed.state == .failed)
    #expect(failed.failureCode == .terminalRuntimeUnavailable)
    XCTAssertEqual(
      registry.debugSnapshot(for: failedRequest.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

   @Test func testTraceRecorderReceivesLifecycleEvents() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)
    registry.resize(request.paneContentID, to: CGSize(width: 400, height: 300), scale: 1)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.destroy(request.paneContentID)

    XCTAssertEqual(
      events.map(\.name),
      [
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_created",
        "terminal.lifecycle.focus",
        "terminal.lifecycle.resize",
        "terminal.lifecycle.blur",
        "terminal.lifecycle.close",
        "terminal.lifecycle.destroy",
      ]
    )
    #expect(events.map(\.paneContentID) == Array(repeating: request.paneContentID, count: 7))
    #expect(events.map(\.workspaceTabID) == Array(repeating: request.workspaceTabID, count: 7))
    #expect(events.map(\.requestedCWD) == Array(repeating: request.requestedCWD, count: 7))
  }

   @Test func testPrepareTraceMapsSurfaceLifecycleStates() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let pendingRequest = launchRequest(paneContentID: PaneContentID("pane-pending"))
    let runningRequest = launchRequest(paneContentID: PaneContentID("pane-running"))
    let failedRequest = launchRequest(paneContentID: PaneContentID("pane-failed"))
    adapter.prepareResults[pendingRequest.paneContentID] = .prepared(
      pendingRequest.paneContentID,
      state: .waitingForWindow
    )
    adapter.prepareResults[runningRequest.paneContentID] = .running(runningRequest.paneContentID)
    adapter.prepareResults[failedRequest.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: failedRequest.paneContentID)
    )

    _ = registry.prepareLocalTerminal(pendingRequest)
    _ = registry.prepareLocalTerminal(runningRequest)
    _ = registry.prepareLocalTerminal(failedRequest)

    XCTAssertEqual(
      events.map(\.name),
      [
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_pending",
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_created",
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_failed",
      ]
    )
    #expect(events[1].workspaceTabID == pendingRequest.workspaceTabID)
    #expect(events[1].requestedCWD == "/tmp/project")
    #expect(events[5].failureCode == .terminalRuntimeUnavailable)
  }

   @Test func testAdapterLifecycleCallbackUpdatesRegistryStateAndTrace() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    let prepared = registry.prepareLocalTerminal(request)
    #expect(prepared.state == .pendingSurface)
    #expect(!registry.isRunning(request.paneContentID))

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .running)

    #expect(registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    #expect(registry.prepareLocalTerminal(request).state == .running)
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_created"])
    #expect(events.first?.workspaceTabID == request.workspaceTabID)
    #expect(events.first?.paneContentID == request.paneContentID)
    #expect(events.first?.requestedCWD == request.requestedCWD)
    #expect(events.first?.state == .running)

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .pendingSurface)

    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .pendingSurface)
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_pending"])
    #expect(events.first?.state == .pendingSurface)
  }

   @Test func testAdapterLifecycleCallbackReportsSurfaceFailure() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    _ = registry.prepareLocalTerminal(request)

    events.removeAll()
    adapter.emitLifecycle(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalRuntimeUnavailable
    )

    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
    #expect(registry.prepareLocalTerminal(request).state == .failed)
    XCTAssertEqual(
      registry.prepareLocalTerminal(request).failureCode,
      .terminalRuntimeUnavailable
    )
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_failed"])
    #expect(events.first?.failureCode == .terminalRuntimeUnavailable)
  }

   @Test func testAdapterWorkingDirectoryCallbackReportsPaneCWD() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    var reports: [(PaneContentID, String)] = []

    registry.bindWorkingDirectoryHandler { paneContentID, cwd in
      reports.append((paneContentID, cwd))
    }
    _ = registry.prepareLocalTerminal(request)

    adapter.emitWorkingDirectory(request.paneContentID, cwd: "/tmp/project/subdir")

    XCTAssertEqual(
      reports.map { "\($0.0.rawValue)|\($0.1)" }, ["pane-terminal|/tmp/project/subdir"])
  }

   @Test func testTraceEventAttributesExcludeTerminalPayloads() {
    let request = launchRequest()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.lifecycle.prepare",
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.paneContentID,
      requestedCWD: request.requestedCWD,
      state: .running,
      failureCode: nil
    )

    #expect(event.workspaceTabID == request.workspaceTabID)
    #expect(event.paneContentID == request.paneContentID)
    #expect(event.requestedCWD == request.requestedCWD)
    #expect(event.attributes["terminal_output"] == nil)
    #expect(event.attributes["byte_stream"] == nil)
    #expect(event.attributes["environment"] == nil)
    #expect(event.attributes["GITHUB_TOKEN"] == nil)
  }

   @Test func testLiveMetadataSignalsReachBoundHandler() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var signals: [(PaneContentID, TerminalMetadataSignal)] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    registry.bindMetadataHandler { paneContentID, signal in
      signals.append((paneContentID, signal))
    }

    _ = registry.prepareLocalTerminal(request)
    adapter.emitMetadata(request.paneContentID, .title("zsh"))

    #expect(signals.count == 1)
    #expect(signals.first?.0 == request.paneContentID)
    #expect(signals.first?.1 == .title("zsh"))
  }

   @Test func testRegistryRoutesTitleProgressNotificationAndCommandFinishedMetadata() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var signals: [TerminalMetadataSignal] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    registry.bindMetadataHandler { _, signal in
      signals.append(signal)
    }

    _ = registry.prepareLocalTerminal(request)
    adapter.emitMetadata(request.paneContentID, .title("zsh"))
    adapter.emitMetadata(
      request.paneContentID,
      .progress(TerminalProgressMetadata(state: .set, percent: 42))
    )
    adapter.emitMetadata(
      request.paneContentID,
      .desktopNotification(TerminalDesktopNotificationReport(title: "Build", body: "Done"))
    )
    adapter.emitMetadata(
      request.paneContentID,
      .commandFinished(TerminalCommandFinishedReport(exitCode: 0, durationNanos: 99))
    )

    XCTAssertEqual(
      signals,
      [
        .title("zsh"),
        .progress(TerminalProgressMetadata(state: .set, percent: 42)),
        .desktopNotification(TerminalDesktopNotificationReport(title: "Build", body: "Done")),
        .commandFinished(TerminalCommandFinishedReport(exitCode: 0, durationNanos: 99)),
      ]
    )
  }

   @Test func testStaleMetadataSignalsAreIgnoredAndTraced() throws {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    var signals: [(PaneContentID, TerminalMetadataSignal)] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    registry.bindMetadataHandler { paneContentID, signal in
      signals.append((paneContentID, signal))
    }
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.destroy(request.paneContentID)
    events.removeAll()
    adapter.emitMetadata(request.paneContentID, .title("zsh"))

    #expect(signals.isEmpty)
    #expect(events.count == 1)
    let event = try #require(events.first)
    #expect(event.name == "terminal.metadata.stale")
    #expect(event.workspaceTabID == request.workspaceTabID)
    #expect(event.paneContentID == request.paneContentID)
    #expect(event.requestedCWD == request.requestedCWD)
    #expect(event.effectiveCWD == request.requestedCWD)
    #expect(event.state == .destroyed)
    #expect(event.attributes["terminal_metadata_signal"] == "title")
  }

   @Test func testDebugSnapshotIncludesMetadataSnapshot() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.updateMetadataSnapshot(for: request.paneContentID) { snapshot in
      snapshot.requestedCWD = "/repo"
      snapshot.reportedCWD = "/repo/app"
      snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "zsh")
      snapshot.titleSource = .program
    }

    let debugSnapshot = registry.debugSnapshot(for: request.paneContentID)

    #expect(debugSnapshot?.requestedCWD == "/repo")
    #expect(debugSnapshot?.reportedCWD == "/repo/app")
    #expect(debugSnapshot?.effectiveCWD == "/repo/app")
    #expect(debugSnapshot?.titleMetadata.programTitle == "zsh")
    #expect(debugSnapshot?.titleSource == .program)
    #expect(debugSnapshot?.hasUserTitleOverride == false)
    #expect(debugSnapshot?.isFocused == false)
  }

   @Test func testDebugSnapshotDerivesFocusFromRegistryFocusState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == false)

    registry.focus(request.paneContentID)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == true)

    registry.blur(request.paneContentID)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.isFocused == false)
  }

   @Test func testMetadataEmittedDuringPrepareSurvivesFinalEntryReplacement() {
    let adapter = RecordingTerminalRuntimeAdapter()
    adapter.metadataSignalsDuringPrepare = [.shellIntegrationStatus(.injected)]
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)

    let snapshot = registry.debugSnapshot(for: request.paneContentID)
    #expect(snapshot?.shellIntegrationStatus == .injected)
  }

   @Test func testDefaultAdapterProcessExitBindingPreservesReportSource() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    adapter.emitProcessExit(
      request.paneContentID,
      report: .ghosttyChildExited(code: 7, runtimeMilliseconds: 250)
    )

    let snapshot = registry.debugSnapshot(for: request.paneContentID)
    #expect(snapshot?.lastProcessExitSource == .ghosttyChildExited)
    #expect(snapshot?.lastProcessExitStatus == .exited(code: 7))
    #expect(snapshot?.lastProcessExitRuntimeDurationNanos == 250_000_000)
  }

   @Test func testPersistentMetadataUpdatePreservesTransientProgressAndNotifications() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.updateRuntimeMetadataSnapshot(for: request.paneContentID) { snapshot in
      snapshot.progressMetadata = TerminalProgressMetadata(state: .set, percent: 42)
      snapshot.notificationMetadata = TerminalNotificationMetadata(
        title: "Done",
        body: "OK",
        unreadCount: 3
      )
    }
    registry.updateMetadataSnapshot(for: request.paneContentID) { snapshot in
      snapshot.reportedCWD = "/repo/app"
      snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "zsh")
    }

    let snapshot = registry.debugSnapshot(for: request.paneContentID)

    #expect(snapshot?.reportedCWD == "/repo/app")
    #expect(snapshot?.titleMetadata.programTitle == "zsh")
    #expect(snapshot?.progressMetadata.state == .set)
    #expect(snapshot?.progressMetadata.percent == 42)
    #expect(snapshot?.notificationMetadata.title == "Done")
    #expect(snapshot?.notificationMetadata.body == "OK")
    #expect(snapshot?.notificationMetadata.unreadCount == 3)
  }

   @Test func testUnavailableAdapterFailsPrepareWithoutRunningShell() {
    let adapter = UnavailableTerminalRuntimeAdapter()
    let request = launchRequest()

    let result = adapter.prepare(request)

    XCTAssertEqual(
      result,
      .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    )
    #expect(!result.isRunning)
  }

   @Test func testUnavailableAdapterHostIsDeterministic() {
    let adapter = UnavailableTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-terminal")

    let firstHost = adapter.hostView(for: paneID)
    let secondHost = adapter.hostView(for: paneID)

    #expect(firstHost === secondHost)
    #expect(firstHost.accessibilityIdentifier() == "ibudo-terminal-unavailable-pane-terminal")
    #expect((firstHost as? NSTextField)?.stringValue == "Terminal runtime unavailable")
  }

   @Test func testRegistryDoesNotCountUnavailablePrepareAsRunning() {
    let registry = TerminalRuntimeRegistry(adapter: UnavailableTerminalRuntimeAdapter())
    let request = launchRequest()

    let result = registry.prepare(request)

    #expect(!result.isRunning)
    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
  }

   @Test func testGhosttyAdapterDoesNotUseProcessGlobalEnvironmentMutation() throws {
    let root = repositoryRoot()
    let adapterPath = root.appendingPathComponent(
      "IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift"
    )
    let contents = try String(contentsOf: adapterPath, encoding: .utf8)

    let bannedPatterns = [
      #"\bTerminalLaunchEnvironmentScope\b"#,
      #"\bsetenv\s*\("#,
      #"\bunsetenv\s*\("#,
      #"\bputenv\s*\("#,
    ]

    XCTAssertEqual(
      bannedPatterns.filter { pattern in
        contents.range(of: pattern, options: .regularExpression) != nil
      },
      []
    )
  }

  private func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  @Test func testPendingFocusRealizesOnlyLatestMatchingHostAfterAttachment() {
    let adapter = WindowFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let first = launchRequest(paneContentID: "pane-1")
    let second = launchRequest(paneContentID: "pane-2")
    _ = registry.prepareLocalTerminal(first)
    _ = registry.prepareLocalTerminal(second)
    let firstHost = registry.hostView(for: first.paneContentID)
    let secondHost = registry.hostView(for: second.paneContentID)
    let firstWindow = NSWindow()
    let secondWindow = NSWindow()
    var realized: [PaneContentID] = []
    registry.bindFocusRealizedHandler { paneID, _ in realized.append(paneID) }

    #expect(!registry.focus(
      first.paneContentID,
      intendedWindowID: String(firstWindow.windowNumber)
    ))
    #expect(!registry.focus(
      second.paneContentID,
      intendedWindowID: String(secondWindow.windowNumber)
    ))

    firstWindow.contentView = firstHost
    registry.hostDidAttach(first.paneContentID)
    #expect(registry.focusedPaneID == nil)

    firstWindow.contentView = secondHost
    registry.hostDidAttach(second.paneContentID)
    #expect(registry.focusedPaneID == nil)

    secondWindow.contentView = secondHost
    registry.hostDidAttach(second.paneContentID)
    #expect(registry.focusedPaneID == second.paneContentID)
    #expect(secondWindow.firstResponder === secondHost)
    #expect(realized == [second.paneContentID])
  }

  @Test func testMainWindowFocusRealizesOnlyInBoundMainWindow() {
    let adapter = WindowFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    _ = registry.prepareLocalTerminal(request)
    let host = registry.hostView(for: request.paneContentID)
    let mainWindow = NSWindow()
    let otherWindow = NSWindow()
    registry.bindMainWindow(mainWindow)

    #expect(!registry.focus(request.paneContentID, intendedWindowID: "main-window"))

    otherWindow.contentView = host
    registry.hostDidAttach(request.paneContentID)
    #expect(registry.focusedPaneID == nil)

    mainWindow.contentView = host
    registry.hostDidAttach(request.paneContentID)
    #expect(registry.focusedPaneID == request.paneContentID)
    #expect(mainWindow.firstResponder === host)
  }

  private func launchRequest(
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

  private func pasteResult(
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

@MainActor
private final class RecordingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalCloseCancellationAdapter,
  TerminalMetadataReportingAdapter,
  TerminalProcessExitReportingAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  var prepareCallCount = 0
  var closeCallCount = 0
  var hostCreationCount = 0
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var workingDirectoryHandler: (@MainActor (PaneContentID, String) -> Void)?
  var metadataHandler: TerminalMetadataHandler?
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
  var prepareResults: [PaneContentID: TerminalAdapterPrepareResult] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var snapshots: [PaneContentID: TerminalRuntimeDebugSnapshot] = [:]
  var focusedPaneContentIDs: [PaneContentID] = []
  var blurredPaneContentIDs: [PaneContentID] = []
  var resizeRequests: [ResizeRequest] = []
  var hostViewRequests: [PaneContentID] = []
  var closedPaneContentIDs: [PaneContentID] = []
  var cancelledPaneContentIDs: [PaneContentID] = []
  var destroyedPaneContentIDs: [PaneContentID] = []
  var deliveredPasteTexts: [String] = []
  var pasteSucceeds = true
  var clipboardTextProvider: (() -> String?)?
  private var hosts: [PaneContentID: NSView] = [:]
  private var failedPaneContentIDs: Set<PaneContentID> = []
  private var failedHosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    for signal in metadataSignalsDuringPrepare {
      metadataHandler?(request.paneContentID, signal)
    }
    return prepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    hostViewRequests.append(paneContentID)
    if failedPaneContentIDs.contains(paneContentID) {
      return failedHost(for: paneContentID)
    }
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    hosts[paneContentID] = host
    hostCreationCount += 1
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    resizeRequests.append(.init(paneContentID: paneContentID, size: size, scale: scale))
  }

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeCallCount += 1
    closedPaneContentIDs.append(paneContentID)
    let result = closeResults[paneContentID] ?? .closed(paneContentID)
    if case .failed = result {
      failedPaneContentIDs.insert(paneContentID)
    }
    return result
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    cancelledPaneContentIDs.append(paneContentID)
  }

  func emitLifecycle(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    if state == .failed {
      failedPaneContentIDs.insert(paneContentID)
    } else {
      failedPaneContentIDs.remove(paneContentID)
    }
    lifecycleHandler?(paneContentID, state, failureCode)
  }

  func emitWorkingDirectory(_ paneContentID: PaneContentID, cwd: String) {
    workingDirectoryHandler?(paneContentID, cwd)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    processExitHandler?(paneContentID, report)
  }

  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    if let text = clipboardTextProvider?() {
      deliveredPasteTexts.append(text)
    }
    return pasteSucceeds
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    snapshots[paneContentID]
  }

  private func failedHost(for paneContentID: PaneContentID) -> NSView {
    if let host = failedHosts[paneContentID] {
      return host
    }
    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-terminal-failed-\(paneContentID.rawValue)")
    failedHosts[paneContentID] = host
    return host
  }
}

@MainActor
private final class WindowFocusTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalFocusRealizingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }
    let host = FocusableTerminalHostView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    _ = realizeFocus(paneContentID)
  }

  func realizeFocus(_ paneContentID: PaneContentID) -> Bool {
    guard let host = hosts[paneContentID] else {
      return false
    }
    guard let window = host.window else {
      return false
    }
    guard window.makeFirstResponder(host), window.firstResponder === host else {
      return false
    }
    return true
  }

  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason _: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}

private final class FocusableTerminalHostView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private struct ResizeRequest: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}

@MainActor
private final class RecordingTerminalPasteboard: TerminalPasteboard {
  enum Operation: Equatable {
    case snapshot
    case canRestore(String?)
    case write(String)
    case restore(String?)
  }

  var string: String?
  var itemData: [RecordingPasteboardItemData]
  var snapshotSucceeds = true
  var writeSucceeds = true
  var restoreSucceeds = true
  var restoreFailureType: String?
  var operations: [Operation] = []

  init(initialText: String?, itemData: [RecordingPasteboardItemData] = []) {
    string = initialText
    self.itemData = itemData
  }

  func snapshot() -> TerminalPasteboardSnapshot? {
    operations.append(.snapshot)
    guard snapshotSucceeds else { return nil }
    let items = itemData.map {
      TerminalPasteboardItemSnapshot.snapshot(
        RecordingPasteboardReadableItem(declaredTypes: $0.declaredTypes, dataByType: $0.types)
      )
    }
    guard !items.contains(nil) else { return nil }
    return TerminalPasteboardSnapshot(string: string, items: items.compactMap(\.self))
  }

  func writeString(_ string: String) -> Bool {
    operations.append(.write(string))
    guard writeSucceeds else { return false }
    self.string = string
    itemData = []
    return true
  }

  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.canRestore(snapshot.string))
    guard restoreSucceeds else { return false }
    guard !snapshot.items.isEmpty else {
      return true
    }
    for item in snapshot.items {
      let writer = RecordingPasteboardWritableItem(failingType: restoreFailureType)
      guard item.restore(to: writer) else { return false }
    }
    return true
  }

  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    operations.append(.restore(snapshot.string))
    guard restoreSucceeds else { return false }
    guard !snapshot.items.isEmpty else {
      string = snapshot.string
      itemData = []
      return true
    }
    var restoredItemData: [RecordingPasteboardItemData] = []
    for item in snapshot.items {
      let writer = RecordingPasteboardWritableItem(failingType: restoreFailureType)
      guard item.restore(to: writer) else { return false }
      restoredItemData.append(
        RecordingPasteboardItemData(
          declaredTypes: writer.declaredTypes,
          types: writer.dataByType
        )
      )
    }
    string = snapshot.string
    itemData = restoredItemData
    return true
  }
}

private struct RecordingPasteboardItemData: Equatable {
  var declaredTypes: [String]
  var types: [String: Data]

  init(types: [String: Data]) {
    self.declaredTypes = types.keys.sorted()
    self.types = types
  }

  init(declaredTypes: [String], types: [String: Data]) {
    self.declaredTypes = declaredTypes
    self.types = types
  }
}

private final class RecordingPasteboardReadableItem: TerminalPasteboardItemReading {
  let declaredTypes: [String]
  let dataByType: [String: Data]

  init(declaredTypes: [String], dataByType: [String: Data]) {
    self.declaredTypes = declaredTypes
    self.dataByType = dataByType
  }

  var pasteboardTypeNames: [String] {
    declaredTypes
  }

  func data(forTypeName typeName: String) -> Data? {
    dataByType[typeName]
  }
}

private final class RecordingPasteboardWritableItem: TerminalPasteboardItemWriting {
  let failingType: String?
  private(set) var declaredTypes: [String] = []
  private(set) var dataByType: [String: Data] = [:]

  init(failingType: String? = nil) {
    self.failingType = failingType
  }

  func setData(_ data: Data, forTypeName typeName: String) -> Bool {
    guard typeName != failingType else {
      return false
    }
    declaredTypes.append(typeName)
    dataByType[typeName] = data
    return true
  }
}

private final class FailingPasteboardItem: NSPasteboardItem {
  let failingType: String

  init(failingType: String) {
    self.failingType = failingType
    super.init()
  }

  required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
    failingType = ""
    super.init(pasteboardPropertyList: propertyList, ofType: type)
  }

  override func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
    guard type.rawValue != failingType else {
      return false
    }
    return super.setData(data, forType: type)
  }
}

@MainActor
private final class RecordingTerminalBindingInvoker {
  private let result: Bool
  private(set) var actions: [String] = []

  init(result: Bool) {
    self.result = result
  }

  func performBindingAction(_ action: String) -> Bool {
    actions.append(action)
    return result
  }
}
