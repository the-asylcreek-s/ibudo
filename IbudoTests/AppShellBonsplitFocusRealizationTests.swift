import AppKit
import Bonsplit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitFocusRealizationTests: XCTestCase {
  func testDiffRendererHostReverifiesOnlyForANewerFocusRevision() {
    let container = DiffRendererHostContainerView()
    var focusCount = 0

    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 1,
      focusRuntime: { focusCount += 1 })
    container.layout()
    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 1,
      focusRuntime: { focusCount += 1 })
    container.layout()
    XCTAssertEqual(focusCount, 1)

    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 2,
      focusRuntime: { focusCount += 1 })
    XCTAssertEqual(focusCount, 1)
    container.layout()
    XCTAssertEqual(focusCount, 2)
  }

  func testAuthorizedFileFocusInSelectedSlotReleasesExistingNativeResponder() throws {
    let surface = makeSurface()
    let bonsplitPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let filePaneID = PaneContentID("pane-file")
    let fileTabID = try XCTUnwrap(
      surface.controller.createTab(
        title: "README.md",
        kind: PaneKind.filePreview.rawValue,
        inPane: bonsplitPaneID
      ))
    surface.tabIDMap[fileTabID] = filePaneID
    surface.contentByID[filePaneID] = PaneContentRecord(
      id: filePaneID,
      displayIndex: 2,
      kind: .filePreview,
      fallbackTitle: "README.md"
    )

    let hostingView = NSHostingView(rootView: BonsplitPaneLayoutView(surface: surface))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    defer { window.orderOut(nil) }
    let contentView = try XCTUnwrap(window.contentView)
    hostingView.frame = contentView.bounds
    hostingView.autoresizingMask = [.width, .height]
    contentView.addSubview(hostingView)

    let composerResponder = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    contentView.addSubview(composerResponder)
    window.makeKeyAndOrderFront(nil)
    contentView.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    XCTAssertTrue(window.makeFirstResponder(composerResponder))

    XCTAssertEqual(surface.performFocus(paneContentID: filePaneID), .succeeded)
    XCTAssertTrue(surface.realizeInteractionFocus(paneContentID: filePaneID))
    contentView.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))

    XCTAssertFalse(window.firstResponder === composerResponder)
  }

  private func makeSurface() -> BonsplitWorkspaceTabSurface {
    let initialLayoutState = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )
    return BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: initialLayoutState,
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          fallbackTitle: "Terminal 1"
        )
      ],
      reservePane: { _ in
        ReservedPanePlaceholder(
          slotID: "slot-2",
          paneContent: PaneContentRecord(
            id: "pane-2",
            displayIndex: 2,
            kind: .terminal,
            fallbackTitle: "Terminal 2"
          )
        )
      },
      applySnapshot: { _, _ in .applied("tab-1") },
      focusPaneContent: { .focused($0) },
      preflightClosePaneContent: {
        .closed(closedPaneContentID: $0, selectedPaneContentID: nil)
      },
      closePaneContent: {
        .closed(closedPaneContentID: $0, selectedPaneContentID: nil)
      },
      recordIgnoredFocusCallback: { _, _ in },
      dispatchAction: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "dispatch_unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      }
    )
  }
}
