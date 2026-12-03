import AppKit
import Bonsplit
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

/// A Diff pane's renderer closure runs inside the SwiftUI body update. A pending focus must not
/// realize there: realizing writes observable pane-focus state while the graph is mid-update.
@MainActor
final class DiffPaneRenderFocusHostedTests: XCTestCase {
  func testRenderingADiffPaneWithPendingFocusDoesNotMutateFocusStateInsideTheBodyUpdate() async throws {
    _ = NSApplication.shared
    let surface = makeSurface()
    let slot = try XCTUnwrap(surface.controller.focusedPaneId)
    let terminalTab = try XCTUnwrap(surface.controller.tabs(inPane: slot).first?.id)
    let diffTab = try XCTUnwrap(
      surface.controller.createTab(title: "Diff", kind: PaneKind.diff.rawValue, inPane: slot))
    let diffID = PaneContentID("pane-diff")
    surface.tabIDMap[diffTab] = diffID
    surface.contentByID[diffID] = PaneContentRecord(
      id: diffID, displayIndex: 2, kind: .diff, fallbackTitle: "Diff")
    surface.controller.selectTab(terminalTab)

    let handle = DiffRendererRuntimeHandle(
      paneID: diffID.rawValue, sessionFactory: StubDiffSessions())
    var realizedInsideBody = false
    var insideBody = false
    handle.setFocusRealizedHandler { _, _ in
      realizedInsideBody = realizedInsideBody || insideBody
      surface.setKeyboardFocusedPaneContentID(diffID)
    }
    surface.paneContentRenderer = PaneContentRenderer(
      render: { _ in AnyView(Color.clear) },
      renderFilePreview: { _ in AnyView(Color.clear) },
      renderBrowser: { _ in AnyView(Color.clear) },
      renderDiff: { request in
        insideBody = true
        defer { insideBody = false }
        handle.setVisible(request.isVisible)
        return AnyView(Color.clear)
      })

    let trigger = HintTrigger()
    let hosting = NSHostingView(rootView: Host(trigger: trigger, surface: surface))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.orderOut(nil) }
    hosting.frame = try XCTUnwrap(window.contentView).bounds
    hosting.autoresizingMask = [.width, .height]
    try XCTUnwrap(window.contentView).addSubview(hosting)
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(100))

    // A render while hidden gives the handle a session and a pending focus.
    try await handle.render(Self.document, requestID: "r1")
    XCTAssertFalse(handle.reverifyFocus(intendedWindowID: "w"))
    XCTAssertTrue(handle.hasPendingFocus)

    // Becoming visible is the transition that retries the pending focus, from inside the next body.
    surface.controller.selectTab(diffTab)
    // The hint monitor writes a @Published from an NSEvent monitor, which flushes SwiftUI synchronously.
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
      withAnimation(.easeInOut(duration: 0.14)) { trigger.hint = false }
      return event
    }
    defer { NSEvent.removeMonitor(monitor as Any) }
    let flags = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: 58))
    NSApp.sendEvent(flags)
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertFalse(realizedInsideBody, "pending focus realized inside the body update")
    XCTAssertTrue(handle.isFocusRealized(intendedWindowID: "w"), "pending focus never realized")
    await handle.release()
  }

  private static let document = DiffDocument(
    documentID: "d", sourceKey: "d", generation: 1, files: [],
    summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
    renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 262_144),
    capabilities: DiffRendererCapabilities(
      navigation: true, copy: true, fileAction: false, discardHunk: false, commentChip: true))

  private func makeSurface() -> BonsplitWorkspaceTabSurface {
    BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
      ],
      reservePane: { _ in
        ReservedPanePlaceholder(
          slotID: "slot-2",
          paneContent: PaneContentRecord(
            id: "pane-2", displayIndex: 2, kind: .terminal, fallbackTitle: "Terminal 2"))
      },
      applySnapshot: { _, _ in .applied("tab-1") },
      focusPaneContent: { .focused($0) },
      preflightClosePaneContent: { .closed(closedPaneContentID: $0, selectedPaneContentID: nil) },
      closePaneContent: { .closed(closedPaneContentID: $0, selectedPaneContentID: nil) },
      recordIgnoredFocusCallback: { _, _ in },
      dispatchAction: { _, _ in
        .unavailable(ActionUnavailable(reason: "dispatch_unavailable", diagnosticCode: "dispatch_unavailable"))
      })
  }
}

@MainActor
private final class HintTrigger: ObservableObject {
  @Published var hint = true
}

private struct Host: View {
  @ObservedObject var trigger: HintTrigger
  let surface: BonsplitWorkspaceTabSurface

  var body: some View {
    BonsplitPaneLayoutView(surface: surface)
      .overlay(alignment: .topTrailing) { if trigger.hint { Color.clear.frame(width: 1, height: 1) } }
  }
}

@MainActor
private final class StubDiffSessions: DiffRendererRuntimeSessionCreating {
  func makeSession(paneID: String) -> any DiffRendererRuntimeSession { StubDiffSession() }
}

@MainActor
private final class StubDiffSession: DiffRendererRuntimeSession {
  let hostView = NSView()
  var contentProcessTerminationHandler: (@MainActor () -> Void)?
  func render(_: DiffDocument, identity _: DiffRendererIdentity) async throws {}
  func setVisible(_: Bool) {}
  func focus() -> DiffRendererFocusOutcome { .focused }
  func release() async {}
}
