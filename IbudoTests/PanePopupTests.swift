import AppKit
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import XCTest

@testable import IbudoAppShell
@testable import IbudoPaneRuntime

@MainActor
final class PanePopupTests: XCTestCase {
  private var runtime: IbudoRuntime!
  private var pane: PaneContentID!
  private var mainWindow: NSWindow!
  private var adapter: AttachmentFocusTerminalRuntimeAdapter!

  private var registry: TerminalRuntimeRegistry { runtime.terminalRuntimeRegistry }

  private var popup: PanePopup {
    get throws { try XCTUnwrap(runtime.panePopup.current) }
  }

  override func setUp() async throws {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    self.adapter = adapter
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-popup",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    // Every runtime names its first pane the same, so another test's message can still be here.
    PaneStatusStore.shared.setNotification(nil, for: pane)
    PaneStatusStore.shared.setRecords([], for: pane)
    mainWindow = NSWindow()
    runtime.focusTransitionCoordinator.bindMainWindow(mainWindow)
    registry.bindMainWindow(mainWindow)
    mountSlot()
  }

  override func tearDown() async throws {
    for popup in runtime.panePopup.popups { popup.putBack() }
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
  }

  /// The pane's place in the main window, as SwiftUI mounts it.
  private func mountSlot() {
    mainWindow.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: pane, isFocused: false)
  }

  private func dispatch(_ actionID: ActionID) -> ActionDispatchResult {
    // The palette passes no context to actions that stay on this app.
    runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID), context: ActionContextSnapshot())
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<2_500 where !predicate() {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(predicate())
  }

  func testTheSameTerminalViewMovesIntoThePopupAndBack() async throws {
    let terminal = registry.hostView(for: pane)
    XCTAssertTrue(terminal.window === mainWindow)

    guard case .succeeded = dispatch("popup.open") else { return XCTFail("Open in Popup failed") }
    let panel = try popup.panel
    try await waitUntil { terminal.window === panel }

    XCTAssertTrue(registry.hostView(for: pane) === terminal)
    XCTAssertTrue(panel.firstResponder === terminal)
    XCTAssertNil(registry.focusedPaneID)
    guard case .unavailable = dispatch("popup.open") else {
      return XCTFail("The popup's pane cannot be opened again")
    }

    guard case .succeeded = dispatch("popup.put_back") else { return XCTFail("Put Back failed") }
    mountSlot()

    XCTAssertEqual(registry.popup.paneIDs, [])
    XCTAssertFalse(panel.isVisible)
    XCTAssertTrue(terminal.window === mainWindow)
    try await waitUntil { mainWindow.firstResponder === terminal }
    guard case .unavailable = dispatch("popup.put_back") else {
      return XCTFail("There is no popup to put back")
    }
  }

  func testMinimisingKeepsTheTerminalsViewAndSizeAndThePopupsFrame() async throws {
    let terminal = registry.hostView(for: pane)
    guard case .succeeded = dispatch("popup.open") else { return XCTFail("Open in Popup failed") }
    let panel = try popup.panel
    let row = try popup.row
    try await waitUntil { terminal.window === panel }
    let size = terminal.frame.size
    let open = panel.frame

    guard case .succeeded = dispatch("popup.minimise") else { return XCTFail("Minimise failed") }

    XCTAssertTrue(row.isVisible)
    XCTAssertEqual(row.frame.size, NSSize(width: 280, height: 29))
    XCTAssertFalse(row.canBecomeKey)
    XCTAssertFalse(panel.isVisible)
    // From the pane header's menu.
    runtime.panePopup.open(pane)
    XCTAssertTrue(panel.isVisible)
    XCTAssertEqual(runtime.panePopup.popups.count, 1)
    guard case .succeeded = dispatch("popup.minimise") else { return XCTFail("Minimise failed") }
    // The frame saved for the next popup.
    XCTAssertEqual(panel.frame, open)
    XCTAssertEqual(registry.popup.paneIDs, [pane])
    XCTAssertTrue(terminal.window === panel)
    XCTAssertEqual(terminal.frame.size, size)
    XCTAssertEqual(adapter.renderingVisible[pane], false)
    // SwiftUI can update the hidden terminal, which must not start it drawing again.
    let host = try XCTUnwrap(terminal.superview as? TerminalHostContainerView)
    host.update(paneContentID: pane, isFocused: true)
    XCTAssertEqual(adapter.renderingVisible[pane], false)
    try await waitUntil { adapter.screenRequests > 0 }

    row.setFrameOrigin(NSPoint(x: row.frame.minX - 20, y: row.frame.minY))
    // A click on the row, away from its buttons.
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      row.sendEvent(
        try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 60, y: 25), modifierFlags: [], timestamp: 0,
            windowNumber: row.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: 1)))
    }

    XCTAssertFalse(row.isVisible)
    XCTAssertTrue(panel.isVisible)
    XCTAssertEqual(panel.frame, open.offsetBy(dx: -20, dy: 0))
    XCTAssertEqual(terminal.frame.size, size)
    XCTAssertTrue(panel.firstResponder === terminal)
    XCTAssertEqual(adapter.renderingVisible[pane], true)

    guard case .succeeded = dispatch("popup.minimise") else { return XCTFail("Minimise failed") }
    guard case .succeeded = dispatch("popup.put_back") else { return XCTFail("Put Back failed") }
    mountSlot()
    XCTAssertFalse(row.isVisible)
    XCTAssertTrue(terminal.window === mainWindow)
    XCTAssertEqual(adapter.renderingVisible[pane], true)
    guard case .unavailable = dispatch("popup.minimise") else {
      return XCTFail("There is no popup to minimise")
    }
  }

  func testCommandsActOnThePopupUsedLast() throws {
    let tabs = runtime.selectedWorkspaceTabStore
    let tabID = try XCTUnwrap(tabs.selectedTab?.id)
    for paneID in ["second", "third"] as [PaneContentID] {
      _ = tabs.createLocalTerminalPane(in: tabID, paneID: paneID)
    }
    let controller = runtime.panePopup
    for paneID in [pane!, "second", "third"] { controller.open(paneID) }
    let (first, second, third) = (
      controller.popups[0], controller.popups[1], controller.popups[2]
    )

    XCTAssertEqual(registry.popup.paneIDs, [pane, "second", "third"])
    for (popup, last) in [(second, first), (third, second)] {
      XCTAssertEqual(popup.panel.frame.size, last.panel.frame.size)
      XCTAssertEqual(abs(popup.panel.frame.minX - last.panel.frame.minX), 36)
      XCTAssertEqual(abs(popup.panel.frame.minY - last.panel.frame.minY), 36)
    }

    first.panel.becomeKey()
    guard case .succeeded = dispatch("popup.minimise") else { return XCTFail("Minimise failed") }
    XCTAssertTrue(first.isMinimised)
    XCTAssertFalse(second.isMinimised || third.isMinimised)

    guard case .succeeded = dispatch("popup.put_back") else { return XCTFail("Put Back failed") }
    XCTAssertEqual(registry.popup.paneIDs, ["second", "third"])

    // The slot of a pane in a popup puts back that one.
    registry.popup.putBack?("second")
    XCTAssertEqual(registry.popup.paneIDs, ["third"])
    XCTAssertTrue(controller.current === third)
  }

  func testFinishedPaneInAKeyPopupIsAcknowledgedWhileTheAppIsInactive() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    let registry = fixture.runtime.terminalRuntimeRegistry
    let popup = KeyWindow()
    popup.contentView = registry.hostView(for: fixture.pane)
    registry.popup.paneIDs = [fixture.pane]

    fixture.finish(at: 100)
    try await fixture.waitForAcknowledgements(1)

    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 100)])
  }

  func testClosingThePaneClosesThePopup() async throws {
    let tabID = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.id)
    runtime.panePopup.open(pane)
    let panel = try popup.panel

    _ = runtime.selectedWorkspaceTabStore.closePaneContent(
      pane, in: tabID, allowingLastPane: true, now: Date())
    runtime.layoutChanges.fire()

    try await waitUntil { runtime.panePopup.popups.isEmpty }
    XCTAssertEqual(registry.popup.paneIDs, [])
    XCTAssertFalse(panel.isVisible)
  }

  func testThePopupRedrawsForItsPaneInAWorkspaceThatIsNotOnScreen() throws {
    let tabs = runtime.selectedWorkspaceTabStore
    runtime.panePopup.open(pane)
    _ = runtime.workspaceStore.createWorkspace(name: "other")
    runtime.refreshActionContextProjection()
    XCTAssertFalse(runtime.selectedWorkspaceTabStore === tabs)

    let popup = try popup
    var redrawn = false
    withObservationTracking {
      _ = popup.pane
    } onChange: {
      MainActor.assumeIsolated { redrawn = true }
    }
    XCTAssertTrue(tabs.recordTerminalReportedCWD("/tmp/ibudo-popup/moved", for: pane))

    XCTAssertTrue(redrawn)
    XCTAssertEqual(popup.pane?.terminalContext?.reportedCWD, "/tmp/ibudo-popup/moved")
  }

  func testOnlyALinkClickFollowsTheKeyPopup() {
    let popup = KeyWindow()
    popup.contentView = registry.hostView(for: pane)
    registry.popup.show = { _ in }
    registry.popup.paneIDs = [pane]

    XCTAssertEqual(registry.popupFocusGuard?(), true)
    XCTAssertFalse(runtime.terminalLinkFocusGuard(in: "hidden-tab")())
  }

  func testAnEventInThePopupRoutesAsThePopups() throws {
    runtime.panePopup.open(pane)
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: try popup.panel.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))

    let context = AppShellRouteContextProvider.freshRouteContext(for: event)

    XCTAssertTrue(context.popupFocused)
    XCTAssertTrue(context.terminalFocused)
  }
}

private final class KeyWindow: NSWindow {
  override var isKeyWindow: Bool { true }
}
