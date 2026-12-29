import AppKit
import IbudoCommands
import IbudoCore
import IbudoServices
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
  private var adapter: AttachmentFocusTerminalRuntimeAdapter!

  private var registry: TerminalRuntimeRegistry { runtime.terminalRuntimeRegistry }
  private var floating: FloatingPaneController { runtime.floatingPane }
  private var tabs: WorkspaceTabStore { runtime.selectedWorkspaceTabStore }

  override func setUp() async throws {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    self.adapter = adapter
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .terminalPane, shortcut: Shortcut("cmd-k"),
        value: .action("input.send_key", payload: ["key": .string("option-z")]))
    ])
    var config = IbudoConfig.defaults
    config.terminal.programs = [
      TerminalProgram(id: "top", name: "Top", command: "top", openIn: .floating)
    ]
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: ConfigurationBootstrapResult(
        config: config, keymap: keymap,
        paths: ConfigurationPaths(
          configURL: URL(fileURLWithPath: "/dev/null"),
          keymapURL: URL(fileURLWithPath: "/dev/null")),
        createdFiles: [], configState: .loaded, keymapState: .defaulted, diagnostics: []),
      database: StorageTestFixture.migratedDatabase(),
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
    runtime.panePopup.current?.putBack()
    floating.panel?.dismiss()
    mainWindow.close()
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
  }

  private func dispatch(_ actionID: ActionID = "terminal.new_floating_pane")
    -> ActionDispatchResult
  {
    runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID), context: ActionContextSnapshot())
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<2_500 where !predicate() {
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
    panel.layoutIfNeeded()
    // The window leaves out its content under the pane.
    XCTAssertEqual(FloatingPaneHole.shared.frame?.size, CGSize(width: 900, height: 630))

    mainWindow.makeFirstResponder(nil)
    guard case .succeeded = dispatch("terminal.close_floating_pane") else {
      return XCTFail("Close Floating Pane failed")
    }
    try await waitUntil { floating.paneID == nil }

    XCTAssertEqual(server.closedTabs, [tabID.rawValue])
    XCTAssertNil(floating.panel)
    XCTAssertFalse(panel.isVisible)
    XCTAssertNil(FloatingPaneHole.shared.frame)
    XCTAssertNil(registry.floatingPaneID)
    XCTAssertNil(tabs.floatingTabID)
    try await waitUntil { mainWindow.firstResponder === below }
  }

  func testACardAlreadyOnTheWindowStaysInFrontOfTheFloatingPane() async throws {
    let card = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.borderless],
      backing: .buffered, defer: false)
    mainWindow.addChildWindow(card, ordered: .above)
    defer { mainWindow.removeChildWindow(card) }

    _ = try await open()

    XCTAssertEqual(mainWindow.childWindows, [try XCTUnwrap(floating.panel), card])
  }

  func testTheShadowFollowsItsSettingAndTheThemeWhileThePaneFloats() async throws {
    let preference = FloatingPanePreference.shared
    let original = (preference.blur, preference.shadow)
    defer { preference.apply(blur: original.0, shadow: original.1) }
    _ = try await open()
    let panel = try XCTUnwrap(floating.panel)
    let shadow = { () -> Float in
      panel.layoutIfNeeded()
      return panel.contentView?.layer?.sublayers?.map(\.shadowOpacity).max() ?? 0
    }
    panel.appearance = NSAppearance(named: .darkAqua)
    XCTAssertEqual(shadow(), 1)

    preference.apply(blur: 0, shadow: 0.5)
    try await waitUntil { shadow() == 0.5 }

    panel.appearance = NSAppearance(named: .aqua)
    XCTAssertEqual(shadow(), 0.2, accuracy: 0.001)
  }

  func testAKeyMappedToAnotherKeyReachesThePaneOfItsOwnWindowOnce() async throws {
    let (paneID, _) = try await open()
    runtime.panePopup.open(pane)

    for panel in [
      try XCTUnwrap(floating.panel), try XCTUnwrap(runtime.panePopup.current).panel,
    ] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
          windowNumber: panel.windowNumber, context: nil, characters: "k",
          charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
      // AppKit can offer the same event twice.
      for _ in 0..<2 {
        CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
          event: event, keyEvent: try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event)),
          runtime: runtime.commandRoutingRuntime,
          routeContext: AppShellRouteContextProvider.freshRouteContext(for: event))
      }
    }

    XCTAssertEqual(adapter.sentKeys, [paneID: ["option-z"], pane: ["option-z"]])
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

  func testAProgramThatFloatsOpensInTheFloatingPaneOnce() async throws {
    let request = ActionRequest(id: "program.open", payload: ["program": .string("top")])
    func openProgram() async throws -> ActionDispatchResult {
      try await runtime.actionDispatcher.dispatchAsync(
        request, context: runtime.currentActionContext(focusedWindowID: nil))
    }
    let first = try await openProgram()
    XCTAssertEqual(first, .succeeded(ActionDispatchReceipt(actionID: "program.open")))
    try await waitUntil { floating.paneID != nil }
    XCTAssertEqual(server.tabPrograms, ["top"])

    guard case .unavailable(let refusal) = try await openProgram() else {
      return XCTFail("One floating pane at a time")
    }
    XCTAssertEqual(refusal.diagnosticCode, "floating_pane_open")
  }

  func testDockingKeepsTheTerminalViewAndGivesItTheKeyboard() async throws {
    let places = [
      ("New Pane", "sameSlot"), ("Split Right", "splitRight"), ("Split Down", "splitBelow"),
      ("New Tab", nil),
    ]
    for (title, placement) in places {
      let (paneID, tabID) = try await open()
      let view = registry.hostView(for: paneID)
      try await waitUntil { floating.panel?.firstResponder === view }
      let behind = try XCTUnwrap(tabs.selectedTab)
      let target = try XCTUnwrap(behind.focusState.selectedPaneContentID)
      let moves = server.moves.count
      // As the layout does once the pane is in the tab on screen.
      mainWindow.contentView = TerminalHostContainerView(
        registry: registry, paneContentID: paneID, isFocused: false)
      mainWindow.makeFirstResponder(nil)

      for case .action(title, _, _, _, _, let choose) in floating.dockItems { choose() }
      try await waitUntil { floating.paneID == nil && mainWindow.firstResponder === view }

      XCTAssertTrue(registry.hostView(for: paneID) === view, title)
      XCTAssertNil(tabs.floatingTabID, title)
      XCTAssertNil(floating.panel, title)
      XCTAssertEqual(server.closedTabs, [], title)
      if let placement {
        XCTAssertEqual(
          Array(server.moves.dropFirst(moves)),
          [["paneID": paneID.rawValue, "targetPaneID": target.rawValue, "placement": placement]])
        XCTAssertEqual(tabs.selectedTabID, behind.id, title)
      } else {
        XCTAssertEqual(server.moves.count, moves, title)
        XCTAssertEqual(tabs.selectedTabID, tabID, title)
      }
    }
  }

  func testARefusedDockLeavesThePaneFloatingAndSaysWhy() async throws {
    let (paneID, tabID) = try await open()
    server.refusal = "slot_not_found"
    var said: [String] = []
    GestureFailurePresenter.$override.withValue(
      GestureFailurePresenter { said.append($1) }
    ) {
      floating.dock(.splitRight)
    }
    try await waitUntil { !said.isEmpty }

    XCTAssertEqual(floating.paneID, paneID)
    XCTAssertEqual(tabs.floatingTabID, tabID)
    XCTAssertNotNil(floating.panel)
  }

  func testAFailedOpenFromThePaletteSaysWhyAndGivesTheKeyboardBack() async throws {
    server.refusal = "program_folder_missing"
    mainWindow.makeFirstResponder(nil)
    var said: [String] = []
    let opened = GestureFailurePresenter.$override.withValue(
      GestureFailurePresenter { said.append($1) }
    ) {
      GestureFailurePresenter.$silence.withValue(.untilReturn) { dispatch() }
    }
    guard case .succeeded = opened else { return XCTFail("New Floating Pane failed") }

    try await waitUntil { mainWindow.firstResponder === registry.hostView(for: pane) }
    try await waitUntil { said == ["The program's folder no longer exists."] }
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

  func testAServerThatDoesNotAnswerDoesNotHoldUpTheQuit() async throws {
    _ = try await open()
    server.holdsReplies = true
    floating.quitCloseLimit = .milliseconds(20)
    let start = ContinuousClock.now

    let asked = await floating.closeForQuit()

    XCTAssertEqual(asked, false)
    XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
  }

  func testAPaneBehindTheFloatingPaneIsNotOnScreen() async throws {
    XCTAssertTrue(runtime.isPaneDisplayed(pane))

    let (paneID, _) = try await open()

    XCTAssertTrue(runtime.isPaneDisplayed(paneID))
    XCTAssertFalse(runtime.isPaneDisplayed(pane))
  }

  func testAPaneBehindTheFloatingPaneStaysUnreadUntilTheUserSeesIt() async throws {
    let owner = OwnerPaneService(
      rows: try SessionRestoreFixture.validTwoTabRows(), serverID: "local")
    let coordinator = runtime.terminalMetadataCoordinator
    var isActive = true
    coordinator.isAppActive = { isActive }
    coordinator.observeNotifications(
      service: ServerActivityService(client: .init(transport: owner), owner: owner.identity),
      ownerID: owner.identity.serverID, workspaceStore: runtime.workspaceStore,
      isDisplayed: { [unowned runtime = runtime!] in runtime.showsLocalWorkspace })
    defer { coordinator.stopObservingNotifications() }
    let unread = { coordinator.unreadNotificationCount(for: self.pane) }
    let cover = { (name: String, active: Bool) in
      _ = self.runtime.revealPane(self.pane)
      try await self.waitUntil { unread() == 0 }
      let paneID = try await self.open().0
      await owner.addNotification(name, terminal: self.pane.rawValue, active: active)
      try await self.waitUntil { unread() == 1 }
      return paneID
    }

    for place in [FloatingPaneDock.tab, .pane] {
      let docked = try await cover("docked as \(place)", true)
      floating.dock(place)
      try await waitUntil {
        floating.paneID == nil
          && tabs.selectedTab?.focusState.selectedPaneContentID == docked
      }
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertEqual(unread(), 1, "\(place)")
    }

    _ = try await cover("closed in the background", true)
    isActive = false
    floating.close()
    try await waitUntil { floating.paneID == nil && registry.focusedPaneID == pane }
    // From a tmux pane that is not its window's active one, which only focusing the pane reads.
    await owner.addNotification("arrived in the background", terminal: pane.rawValue, active: false)
    try await waitUntil { unread() == 2 }

    isActive = true
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    try await waitUntil { unread() == 0 }

    _ = try await cover("closed in front", true)
    floating.close()
    try await waitUntil { unread() == 0 }
  }
}

@MainActor
extension ForwardedFilesOwnershipTests {
  func testAForwardedFloatingPaneIsMadeAndClosedByTheOwner() async throws {
    let (viewer, graph) = try await makeRuntime(programs: [
      TerminalProgram(id: "top", name: "Top", command: "top", openIn: .floating)
    ])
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

    let dispatched = try await RemoteServersRuntime.$actionTarget.withValue(
      viewer.remoteServers.workspaceActionTarget
    ) {
      try await viewer.actionDispatcher.dispatchAsync(
        ActionRequest(id: "program.open", payload: ["program": .string("top")]),
        context: graph.actionContext())
    }
    guard case .succeeded = dispatched else { return XCTFail("\(dispatched)") }
    try await waitForPaneArrival { viewer.floatingPane.paneID != nil }

    XCTAssertEqual(server.tabPrograms, ["top"])
    XCTAssertEqual(graph.terminalRuntimeRegistry.floatingPaneID, viewer.floatingPane.paneID)
    XCTAssertNil(viewer.terminalRuntimeRegistry.floatingPaneID)
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.visibleTabs.count, 1)

    viewer.floatingPane.close()
    try await waitForPaneArrival { viewer.floatingPane.paneID == nil }
    XCTAssertEqual(server.closedTabs.count, 1)
  }
}
