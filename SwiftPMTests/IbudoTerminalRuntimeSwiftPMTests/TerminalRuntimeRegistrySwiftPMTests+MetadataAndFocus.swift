import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension TerminalRuntimeRegistryTests {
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

    #expect(
      !registry.focus(
        first.paneContentID,
        intendedWindowID: String(firstWindow.windowNumber)
      ))
    #expect(
      !registry.focus(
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

  // Managed SSH panes are created and focused before the server connection prepares the terminal.
  @Test func testFocusRequestedBeforePrepareRealizesAfterHostAttachment() {
    let adapter = WindowFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    let window = NSWindow()
    var realized: [PaneContentID] = []
    registry.bindFocusRealizedHandler { paneID, _ in realized.append(paneID) }

    #expect(
      !registry.focus(request.paneContentID, intendedWindowID: String(window.windowNumber)))

    _ = registry.prepareLocalTerminal(request)
    let host = registry.hostView(for: request.paneContentID)
    window.contentView = host
    registry.hostDidAttach(request.paneContentID)

    #expect(registry.focusedPaneID == request.paneContentID)
    #expect(window.firstResponder === host)
    #expect(realized == [request.paneContentID])
  }

  @Test func testFocusRequestedBeforePrepareYieldsToTextInputTakenMeanwhile() {
    let adapter = WindowFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    let window = NSWindow()
    let container = NSView()
    let textView = NSTextView()
    window.contentView = container
    container.addSubview(textView)

    #expect(
      !registry.focus(request.paneContentID, intendedWindowID: String(window.windowNumber)))
    #expect(window.makeFirstResponder(textView))

    _ = registry.prepareLocalTerminal(request)
    let host = registry.hostView(for: request.paneContentID)
    container.addSubview(host)
    registry.hostDidAttach(request.paneContentID)

    #expect(registry.focusedPaneID == nil)
    #expect(window.firstResponder === textView)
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
}
