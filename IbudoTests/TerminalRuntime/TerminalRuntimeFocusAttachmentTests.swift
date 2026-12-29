import AppKit
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class TerminalRuntimeFocusAttachmentTests: XCTestCase {
  func testClosingTabCannotReplaceSurvivingTerminalsPendingFocus() {
    let registry = TerminalRuntimeRegistry(adapter: AttachmentFocusTerminalRuntimeAdapter())
    let closing: PaneContentID = "closing"
    let surviving: PaneContentID = "surviving"
    for paneID in [closing, surviving] {
      _ = registry.prepareLocalTerminal(
        LocalTerminalLaunchRequest(
          workspaceTabID: WorkspaceTabID(paneID.rawValue), paneContentID: paneID,
          paneIndex: 1, requestedCWD: "/"))
    }
    let window = NSWindow()
    registry.bindMainWindow(window)
    let outgoing = TerminalHostContainerView(
      registry: registry, paneContentID: closing, isFocused: true)
    window.contentView = outgoing
    XCTAssertTrue(registry.isFocusRealized(closing))

    registry.detachFromLayout(closing)
    XCTAssertFalse(registry.focus(surviving, intendedWindowID: "main-window"))
    // The old tab gets one last SwiftUI update before the new host enters the window.
    outgoing.update(paneContentID: closing, isFocused: true)
    window.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: surviving, isFocused: false)

    XCTAssertIdentical(window.firstResponder, registry.hostView(for: surviving))
    XCTAssertEqual(registry.focusedPaneID, surviving)
  }

  func testPendingFocusForRestoredPaneSurvivesReconnectButNotRemoval() {
    for removed in [false, true] {
      let registry = TerminalRuntimeRegistry(adapter: AttachmentFocusTerminalRuntimeAdapter())
      let paneID: PaneContentID = "restored"
      let window = NSWindow()
      registry.bindMainWindow(window)
      let container = TerminalHostContainerView(
        registry: registry, paneContentID: paneID, isFocused: false)
      window.contentView = container
      XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))

      if removed {
        registry.detachFromLayout(paneID)
      } else {
        registry.detachRenderer(paneID)
      }
      _ = registry.prepareLocalTerminal(
        LocalTerminalLaunchRequest(
          workspaceTabID: "tab", paneContentID: paneID, paneIndex: 1, requestedCWD: "/"))
      container.repairHost()

      XCTAssertEqual(registry.isFocusRealized(paneID, in: window), !removed)
    }
  }

  func testPopupPaneFocusStaysInThePopupWindow() {
    let registry = TerminalRuntimeRegistry(adapter: AttachmentFocusTerminalRuntimeAdapter())
    let other: PaneContentID = "other"
    let popped: PaneContentID = "popped"
    for paneID in [other, popped] {
      _ = registry.prepareLocalTerminal(
        LocalTerminalLaunchRequest(
          workspaceTabID: "tab", paneContentID: paneID, paneIndex: 1, requestedCWD: "/"))
    }
    let mainWindow = NSWindow()
    registry.bindMainWindow(mainWindow)
    mainWindow.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: other, isFocused: true)
    registry.popup.paneIDs = [popped]
    let popupWindow = NSWindow()
    popupWindow.contentView = TerminalHostContainerView(
      registry: registry, paneContentID: popped, isFocused: true, hasOwnWindow: true)

    XCTAssertIdentical(popupWindow.firstResponder, registry.hostView(for: popped))
    registry.adapterObservedFocusChanged(popped, focused: true)
    XCTAssertEqual(registry.focusedPaneID, other)

    // Selecting the pane's slot takes the keyboard from the main window's terminal.
    XCTAssertTrue(registry.focus(popped, intendedWindowID: "main-window"))
    XCTAssertIdentical(mainWindow.firstResponder, mainWindow)
    XCTAssertNil(registry.focusedPaneID)
    XCTAssertIdentical(popupWindow.firstResponder, registry.hostView(for: popped))
  }

  /// An SSH reconnect replaces the terminal's view, also while another window has the keyboard.
  func testAReplacedTerminalViewTakesThePopupsKeyboard() {
    let registry = TerminalRuntimeRegistry(adapter: AttachmentFocusTerminalRuntimeAdapter())
    registry.popup.paneIDs = ["popped"]
    let container = TerminalHostContainerView(
      registry: registry, paneContentID: "popped", isFocused: true, hasOwnWindow: true)
    let popupWindow = NSWindow()
    popupWindow.contentView = container

    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab", paneContentID: "popped", paneIndex: 1, requestedCWD: "/"))
    container.repairHost()

    XCTAssertFalse(popupWindow.isKeyWindow)
    XCTAssertIdentical(popupWindow.firstResponder, registry.hostView(for: "popped"))
  }

  func testRealizedFocusRequiresExpectedHostWindowIdentity() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: false
    )
    let owningWindow = NSWindow()
    let otherWindow = NSWindow()
    registry.bindMainWindow(owningWindow)
    XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))
    owningWindow.contentView = container

    XCTAssertTrue(registry.isFocusRealized(paneID, in: owningWindow))
    XCTAssertFalse(registry.isFocusRealized(paneID, in: otherWindow))
  }

  func testPendingFocusAcceptedOnAttachmentSurvivesStaleInactivePresentation() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: false
    )
    let host = registry.hostView(for: paneID)
    let window = NSWindow()
    registry.bindMainWindow(window)
    XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))

    window.contentView = container

    XCTAssertIdentical(window.firstResponder, host)
    XCTAssertEqual(registry.focusedPaneID, paneID)
  }

  func testActiveChildAttachmentPreservesMainWindowFocusIntent() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: true
    )
    let host = registry.hostView(for: paneID)
    let mainWindow = NSWindow()
    let childWindow = NSWindow()
    registry.bindMainWindow(mainWindow)
    XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))

    childWindow.contentView = container

    XCTAssertNotIdentical(childWindow.firstResponder, host)
    XCTAssertNil(registry.focusedPaneID)

    mainWindow.contentView = container

    XCTAssertIdentical(mainWindow.firstResponder, host)
    XCTAssertEqual(registry.focusedPaneID, paneID)
  }

  func testRepairReattachmentRealizesFocusRequestedWhileHostWasDetached() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: false
    )
    let host = registry.hostView(for: paneID)
    let window = NSWindow()
    registry.bindMainWindow(window)
    window.contentView = container
    let stealingContainer = NSView()
    stealingContainer.addSubview(host)
    XCTAssertNil(host.window)
    XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))

    container.repairHost()

    XCTAssertIdentical(host.superview, container)
    XCTAssertIdentical(window.firstResponder, host)
    XCTAssertEqual(registry.focusedPaneID, paneID)
  }

  func testFocusedHostReclaimsKeyboardAfterTransientCopyUnmounts() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let host = registry.hostView(for: paneID)
    let window = NSWindow()
    let root = NSView()
    window.contentView = root
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: true
    )
    root.addSubview(container)
    XCTAssertTrue(registry.focus(paneID))
    XCTAssertIdentical(window.firstResponder, host)

    // SwiftUI mounts a copy of the host mid-update, which takes the terminal, then unmounts it.
    let copy = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: true
    )
    root.addSubview(copy)
    XCTAssertIdentical(host.superview, copy)
    copy.removeFromSuperview()
    XCTAssertIdentical(window.firstResponder, window)

    container.repairHost()

    XCTAssertIdentical(host.superview, container)
    XCTAssertIdentical(window.firstResponder, host)
  }

  func testRepairPreservesRealizedFocusWithoutRestoringExplicitlyBlurredFocus() {
    let adapter = AttachmentFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-focus-attachment"
      )
    )
    let container = TerminalHostContainerView(
      registry: registry,
      paneContentID: paneID,
      isFocused: false
    )
    let host = registry.hostView(for: paneID)
    let window = NSWindow()
    registry.bindMainWindow(window)
    XCTAssertFalse(registry.focus(paneID, intendedWindowID: "main-window"))
    window.contentView = container
    XCTAssertIdentical(window.firstResponder, host)
    container.update(paneContentID: paneID, isFocused: true)

    container.repairHost()

    XCTAssertIdentical(window.firstResponder, host)
    XCTAssertEqual(registry.focusedPaneID, paneID)

    container.update(paneContentID: paneID, isFocused: false)

    XCTAssertNotIdentical(window.firstResponder, host)
    XCTAssertNil(registry.focusedPaneID)

    container.repairHost()

    XCTAssertNotIdentical(window.firstResponder, host)
    XCTAssertNil(registry.focusedPaneID)
  }
}

@MainActor
final class AttachmentFocusTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalFocusRealizingAdapter, TerminalRenderingVisibilityAdapter, TerminalScreenReadingAdapter,
  TerminalKeyInputDeliveringAdapter
{
  private(set) var renderingVisible: [PaneContentID: Bool] = [:]
  private(set) var screenRequests = 0
  private(set) var sentKeys: [PaneContentID: [String]] = [:]

  func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID)
    -> TerminalKeyDeliveryResult
  {
    sentKeys[paneContentID, default: []].append(key.normalized)
    return .delivered(paneContentID)
  }

  func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID) {
    renderingVisible[paneContentID] = visible
  }

  func requestScreen(
    for _: PaneContentID, deliver _: @escaping @MainActor (TerminalScreen) -> Void
  ) {
    screenRequests += 1
  }

  private var hosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }
    let host = AttachmentFocusableTerminalView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    _ = realizeFocus(paneContentID)
  }

  func realizeFocus(_ paneContentID: PaneContentID) -> Bool {
    guard let host = hosts[paneContentID], let window = host.window else {
      return false
    }
    return window.makeFirstResponder(host) && window.firstResponder === host
  }

  func blur(_ paneContentID: PaneContentID) {
    guard let host = hosts[paneContentID], let window = host.window,
      window.firstResponder === host
    else {
      return
    }
    window.makeFirstResponder(nil)
  }

  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}

private final class AttachmentFocusableTerminalView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
