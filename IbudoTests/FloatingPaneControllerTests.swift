import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoPaneRuntime

@MainActor
final class FloatingPaneControllerTests: XCTestCase {
  private var runtime: IbudoRuntime!
  private var server: PaneCreateServer!
  private var pane: PaneContentID!
  private var mainWindow: NSWindow!

  private var registry: TerminalRuntimeRegistry { runtime.terminalRuntimeRegistry }
  private var floating: FloatingPaneController { runtime.floatingPane }
  private var tabs: WorkspaceTabStore { runtime.selectedWorkspaceTabStore }

  override func setUp() async throws {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-floating",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    pane = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)
    server = runtime.paneCreateServer
    server.changed = { [unowned runtime = runtime!] in runtime.layoutChanges.fire() }
    mainWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    mainWindow.isReleasedWhenClosed = false
    runtime.focusTransitionCoordinator.bindMainWindow(mainWindow)
    registry.bindMainWindow(mainWindow)
    mainWindow.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: pane, isFocused: false)
  }

  override func tearDown() async throws {
    floating.panel?.dismiss()
    mainWindow.close()
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
  }

  private func dispatch() -> ActionDispatchResult {
    runtime.actionDispatcher.dispatch(
      ActionRequest(id: "terminal.new_floating_pane"), context: ActionContextSnapshot())
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<500 where !predicate() {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(predicate(), file: file, line: line)
  }

  /// Opens the floating pane and returns its pane and tab.
  private func open() async throws -> (PaneContentID, WorkspaceTabID) {
    guard case .succeeded = dispatch() else {
      XCTFail("New Floating Pane failed")
      throw CancellationError()
    }
    try await waitUntil { floating.paneID != nil }
    return (try XCTUnwrap(floating.paneID), try XCTUnwrap(tabs.floatingTabID))
  }

  func testTheNewTerminalShowsOverTheWindowAndClosingGivesTheKeyboardBack() async throws {
    let below = registry.hostView(for: pane)
    guard case .succeeded = dispatch() else { return XCTFail("New Floating Pane failed") }
    // Marked before the server answers, so the strip never shows the tab.
    XCTAssertNotNil(tabs.floatingTabID)
    guard case .unavailable = dispatch() else { return XCTFail("One floating pane at a time") }
    try await waitUntil { floating.paneID != nil }
    let paneID = try XCTUnwrap(floating.paneID)
    let tabID = try XCTUnwrap(tabs.floatingTabID)
    let panel = try XCTUnwrap(floating.panel)

    XCTAssertEqual(tabs.tabs.count, 2)
    XCTAssertEqual(tabs.visibleTabs.count, 1)
    XCTAssertNotEqual(tabs.selectedTabID, tabID)
    XCTAssertTrue(panel.parent === mainWindow)
    XCTAssertEqual(panel.frame, mainWindow.frame)
    try await waitUntil { registry.hostView(for: paneID).window === panel }
    try await waitUntil { panel.firstResponder === registry.hostView(for: paneID) }
    mainWindow.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 700), display: false)
    XCTAssertEqual(panel.frame, mainWindow.frame)

    mainWindow.makeFirstResponder(nil)
    panel.requestClose()
    try await waitUntil { floating.paneID == nil }

    XCTAssertEqual(server.closedTabs, [tabID.rawValue])
    XCTAssertNil(floating.panel)
    XCTAssertFalse(panel.isVisible)
    XCTAssertNil(registry.floatingPaneID)
    XCTAssertNil(tabs.floatingTabID)
    try await waitUntil { mainWindow.firstResponder === below }
  }

  func testAPaneThatArrivesInTheFloatingTabIsMovedAndShownBehindIt() async throws {
    let (paneID, tabID) = try await open()

    _ = tabs.createLocalTerminalPane(in: tabID, paneID: "beside")
    runtime.layoutChanges.fire()
    try await waitUntil { tabs.selectedTab?.focusState.selectedPaneContentID == "beside" }

    XCTAssertEqual(
      server.moves, [["paneID": "beside", "targetPaneID": pane.rawValue, "placement": "sameSlot"]])
    XCTAssertEqual(floating.paneID, paneID)
  }

  func testAFailedOpenGivesTheKeyboardBack() async throws {
    server.refusal = "source_pane_not_found"
    mainWindow.makeFirstResponder(nil)
    guard case .succeeded = dispatch() else { return XCTFail("New Floating Pane failed") }

    try await waitUntil { mainWindow.firstResponder === registry.hostView(for: pane) }
    XCTAssertNil(tabs.floatingTabID)
    XCTAssertNil(floating.paneID)
  }

  func testAPaneThatCouldNotBeMovedOutKeepsTheTab() async throws {
    let (paneID, tabID) = try await open()
    server.refusal = "slot_not_found"
    _ = tabs.createLocalTerminalPane(in: tabID, paneID: "beside")
    runtime.layoutChanges.fire()
    try await waitUntil { server.moves.count == 1 }
    server.refusal = nil

    _ = tabs.closePaneContent(paneID, in: tabID)
    runtime.layoutChanges.fire()
    try await waitUntil { floating.paneID == nil }

    XCTAssertEqual(server.closedTabs, [])
    XCTAssertEqual(tabs.visibleTabs.map(\.id).last, tabID)
  }

  func testAReplacedShellClosesTheTab() async throws {
    let (paneID, tabID) = try await open()

    _ = tabs.createLocalTerminalPane(in: tabID, paneID: "replacement")
    _ = tabs.closePaneContent(paneID, in: tabID)
    runtime.layoutChanges.fire()
    try await waitUntil { floating.paneID == nil }

    XCTAssertEqual(server.closedTabs, [tabID.rawValue])
    XCTAssertEqual(server.moves, [])
  }

  func testTheLastTabBehindGoingLeavesAnOrdinaryTab() async throws {
    let (_, tabID) = try await open()

    _ = tabs.removeSessionTab(tabs.visibleTabs[0].id)
    runtime.layoutChanges.fire()
    try await waitUntil { floating.paneID == nil }

    XCTAssertNil(tabs.floatingTabID)
    XCTAssertEqual(tabs.visibleTabs.map(\.id), [tabID])
    XCTAssertEqual(tabs.selectedTabID, tabID)
    XCTAssertEqual(server.closedTabs, [])
  }

  func testABusyPaneIsAskedAboutBeforeClosingAndOnceAtQuit() async throws {
    let (paneID, tabID) = try await open()
    server.tabCloseAsks = true
    var prompts: [String] = []
    floating.confirmClose = { prompt in
      prompts.append(prompt.title)
      return false
    }
    floating.close()
    try await waitUntil { !prompts.isEmpty }
    XCTAssertEqual(prompts, ["Close Pane?"])
    XCTAssertEqual(floating.paneID, paneID)

    var questions: [String] = []
    floating.confirmQuit = { message in
      questions.append(message)
      return false
    }
    let quits = await runtime.applicationWillTerminate(confirmQuit: {
      XCTFail("The floating pane's question is the only one")
      return false
    }).value
    XCTAssertFalse(quits)
    XCTAssertEqual(floating.paneID, paneID)
    XCTAssertEqual(server.closedTabs, [])

    floating.confirmQuit = { message in
      questions.append(message)
      return true
    }
    let asked = await floating.closeForQuit()
    XCTAssertEqual(asked, true)
    XCTAssertEqual(server.closedTabs, [tabID.rawValue])
    XCTAssertEqual(questions.count, 2)
    XCTAssertTrue(
      questions[0].hasSuffix("is still running in the floating pane. Quitting ends it."))
  }
}

@MainActor
extension ForwardedFilesOwnershipTests {
  func testAForwardedFloatingPaneIsMadeAndClosedByTheOwner() async throws {
    let (viewer, graph) = try await makeRuntime()
    let server = graph.standInPaneCreateServer()
    server.changed = { graph.layoutChanges.fire() }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    viewer.terminalRuntimeRegistry.bindMainWindow(window)
    defer {
      viewer.floatingPane.panel?.dismiss()
      window.close()
    }

    let dispatched = RemoteServersRuntime.$actionTarget.withValue(
      viewer.remoteServers.workspaceActionTarget
    ) {
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "terminal.new_floating_pane"), context: ActionContextSnapshot())
    }
    guard case .succeeded = dispatched else { return XCTFail("\(dispatched)") }
    try await waitForPaneArrival { viewer.floatingPane.paneID != nil }

    XCTAssertEqual(graph.terminalRuntimeRegistry.floatingPaneID, viewer.floatingPane.paneID)
    XCTAssertNil(viewer.terminalRuntimeRegistry.floatingPaneID)
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.visibleTabs.count, 1)

    viewer.floatingPane.close()
    try await waitForPaneArrival { viewer.floatingPane.paneID == nil }
    XCTAssertEqual(server.closedTabs.count, 1)
  }
}
