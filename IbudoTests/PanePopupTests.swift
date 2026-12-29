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

  private var registry: TerminalRuntimeRegistry { runtime.terminalRuntimeRegistry }

  override func setUp() async throws {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }, defaultTerminalCWD: "/tmp/ibudo-popup",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    pane = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?.id)
    mainWindow = NSWindow()
    runtime.focusTransitionCoordinator.bindMainWindow(mainWindow)
    registry.bindMainWindow(mainWindow)
    mountSlot()
  }

  override func tearDown() async throws {
    runtime.panePopup.putBack()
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
    for _ in 0..<500 where !predicate() {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(predicate())
  }

  func testTheSameTerminalViewMovesIntoThePopupAndBack() async throws {
    let terminal = registry.hostView(for: pane)
    XCTAssertTrue(terminal.window === mainWindow)

    guard case .succeeded = dispatch("popup.open") else { return XCTFail("Open in Popup failed") }
    let panel = runtime.panePopup.panel
    try await waitUntil { terminal.window === panel }

    XCTAssertTrue(registry.hostView(for: pane) === terminal)
    XCTAssertTrue(panel.firstResponder === terminal)
    XCTAssertNil(registry.focusedPaneID)
    guard case .unavailable = dispatch("popup.open") else {
      return XCTFail("The popup's pane cannot be opened again")
    }

    guard case .succeeded = dispatch("popup.put_back") else { return XCTFail("Put Back failed") }
    mountSlot()

    XCTAssertNil(registry.popup.paneID)
    XCTAssertFalse(panel.isVisible)
    XCTAssertTrue(terminal.window === mainWindow)
    try await waitUntil { mainWindow.firstResponder === terminal }
    guard case .unavailable = dispatch("popup.put_back") else {
      return XCTFail("There is no popup to put back")
    }
  }

  func testFinishedPaneInAKeyPopupIsAcknowledgedWhileTheAppIsInactive() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    let registry = fixture.runtime.terminalRuntimeRegistry
    let popup = KeyWindow()
    popup.contentView = registry.hostView(for: fixture.pane)
    registry.popup.paneID = fixture.pane

    fixture.finish(at: 100)
    try await fixture.waitForAcknowledgements(1)

    let acknowledgements = await fixture.owner.programStatusAcknowledgements
    XCTAssertEqual(acknowledgements, [.init(paneID: fixture.pane.rawValue, throughUpdatedAt: 100)])
  }

  func testClosingThePaneClosesThePopup() async throws {
    let tabID = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab?.id)
    runtime.panePopup.open(pane)

    _ = runtime.selectedWorkspaceTabStore.closePaneContent(
      pane, in: tabID, allowingLastPane: true, now: Date())
    runtime.layoutChanges.fire()

    try await waitUntil { self.runtime.panePopup.paneID == nil }
    XCTAssertNil(registry.popup.paneID)
    XCTAssertFalse(runtime.panePopup.panel.isVisible)
  }

  func testThePopupRedrawsForItsPaneInAWorkspaceThatIsNotOnScreen() throws {
    let tabs = runtime.selectedWorkspaceTabStore
    runtime.panePopup.open(pane)
    _ = runtime.workspaceStore.createWorkspace(name: "other")
    runtime.refreshActionContextProjection()
    XCTAssertFalse(runtime.selectedWorkspaceTabStore === tabs)

    let popup = runtime.panePopup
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
    registry.popup.paneID = pane

    XCTAssertEqual(registry.popupFocusGuard?(), true)
    XCTAssertFalse(runtime.terminalLinkFocusGuard(in: "hidden-tab")())
  }

  func testAnEventInThePopupRoutesAsThePopups() throws {
    runtime.panePopup.open(pane)
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: runtime.panePopup.panel.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))

    let context = AppShellRouteContextProvider.freshRouteContext(for: event)

    XCTAssertTrue(context.popupFocused)
    XCTAssertTrue(context.terminalFocused)
  }
}

private final class KeyWindow: NSWindow {
  override var isKeyWindow: Bool { true }
}
