import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class PaneContentRendererTests: XCTestCase {
  func testDiffPaneUsesOnlyDedicatedRenderer() throws {
    var terminalRequests: [PaneContentRenderRequest] = []
    var fileRequests: [PaneContentRenderRequest] = []
    var browserRequests: [PaneContentRenderRequest] = []
    var diffRequests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer(
      render: { request in
        terminalRequests.append(request)
        return AnyView(EmptyView())
      },
      renderFilePreview: { request in
        fileRequests.append(request)
        return AnyView(EmptyView())
      },
      renderBrowser: { request in
        browserRequests.append(request)
        return AnyView(EmptyView())
      },
      renderDiff: { request in
        diffRequests.append(request)
        return AnyView(EmptyView())
      }
    )
    let surface = PaneContentRendererHarness(kind: .diff).makeSurface(
      paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)

    XCTAssertEqual(diffRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertTrue(terminalRequests.isEmpty)
    XCTAssertTrue(fileRequests.isEmpty)
    XCTAssertTrue(browserRequests.isEmpty)
  }

  func testBonsplitTabIconNamesPreserveTerminalBehaviorAndUsePaneSpecificIcons() {
    XCTAssertEqual(
      BonsplitWorkspaceTabSurface.tabIconName(
        for: PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          fallbackTitle: "Terminal"
        )
      ),
      "terminal"
    )
    XCTAssertEqual(
      BonsplitWorkspaceTabSurface.tabIconName(
        for: PaneContentRecord(
          id: "pane-2",
          displayIndex: 2,
          kind: .sshTerminal,
          fallbackTitle: "SSH"
        )
      ),
      "desktopcomputer"
    )
    XCTAssertEqual(
      BonsplitWorkspaceTabSurface.tabIconName(
        for: PaneContentRecord(
          id: "pane-3",
          displayIndex: 3,
          kind: .browser,
          fallbackTitle: "Browser"
        )
      ),
      "globe"
    )
    XCTAssertEqual(
      BonsplitWorkspaceTabSurface.tabIconName(
        for: PaneContentRecord(
          id: "pane-4",
          displayIndex: 4,
          kind: .filePreview,
          fallbackTitle: "README.md"
        )
      ),
      "doc.text"
    )
  }

  func testPaneContentUpdateRefreshesBonsplitTabIcon() throws {
    let surface = PaneContentRendererHarness(kind: .terminal).makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)

    surface.updatePaneContent(
      PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .browser,
        fallbackTitle: "Browser"
      )
    )

    XCTAssertEqual(surface.controller.tab(tabID)?.icon, "globe")
    XCTAssertEqual(surface.controller.tab(tabID)?.kind, PaneKind.browser.rawValue)
  }

  func testInjectedTerminalRendererReceivesFocusedRenderRequest() throws {
    var requests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer { request in
      requests.append(request)
      return AnyView(Text("Injected terminal host").accessibilityIdentifier("terminal-host"))
    }
    let surface = PaneContentRendererHarness(kind: .terminal).makeSurface(
      paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)

    XCTAssertEqual(
      requests,
      [
        PaneContentRenderRequest(
          workspaceTabID: "tab-1",
          paneContentID: "pane-1",
          displayIndex: 1,
          title: "Terminal 1",
          kind: .terminal,
          paneContent: PaneContentRecord(
            id: "pane-1",
            displayIndex: 1,
            kind: .terminal,
            fallbackTitle: "Terminal 1"
          ),
          isKeyboardFocused: true
        )
      ]
    )
    XCTAssertEqual(requests.first?.isKeyboardFocused, true)
  }

  func testSelectedTerminalRenderRequestIsNotFocusedWithoutPaneKeyboardOwner() throws {
    let surface = PaneContentRendererHarness(kind: .terminal).makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    surface.setKeyboardFocusedPaneContentID(nil)

    XCTAssertEqual(
      surface.renderRequest(for: tabID, in: paneID),
      PaneContentRenderRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-1",
        displayIndex: 1,
        title: "Terminal 1",
        kind: .terminal,
        paneContent: PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          fallbackTitle: "Terminal 1"
        ),
        isKeyboardFocused: false
      )
    )
  }

  func testMultiTerminalRenderRequestsOnlyMarkKeyboardOwnerFocused() throws {
    let surface = PaneContentRendererHarness(kind: .terminal).makeSurface()
    let now = Date(timeIntervalSince1970: 1)
    let splitLayout = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1", axis: .horizontal, ratio: 0.5,
          first: .leaf(slotID: "slot-1"), second: .leaf(slotID: "slot-2"))),
      selectedSlotID: "slot-2",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1", contentIDs: ["pane-1"], selectedContentID: "pane-1",
          createdAt: now, updatedAt: now),
        PaneSlotRecord(
          id: "slot-2", contentIDs: ["pane-2"], selectedContentID: "pane-2",
          createdAt: now, updatedAt: now),
      ])
    surface.installRestoredTab(
      WorkspaceTabRecord(
        id: "tab-1", displayIndex: 1, fallbackTitle: "Terminal 1", layoutState: splitLayout,
        paneContents: [
          PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
          PaneContentRecord(id: "pane-2", displayIndex: 2, kind: .terminal, fallbackTitle: "Terminal 2"),
        ],
        focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-2"),
        createdAt: now, updatedAt: now))

    let firstPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let firstTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let secondTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    let secondPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))

    surface.setKeyboardFocusedPaneContentID("pane-2")

    XCTAssertEqual(
      surface.renderRequest(for: firstTabID, in: firstPaneID)?.isKeyboardFocused,
      false
    )
    XCTAssertEqual(
      surface.renderRequest(for: secondTabID, in: secondPaneID)?.isKeyboardFocused,
      true
    )
  }

  func testDefaultRendererKeepsNonTerminalPlaceholderMetadata() throws {
    let surface = PaneContentRendererHarness(kind: .browser, fallbackTitle: "Browser").makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)

    XCTAssertEqual(
      surface.placeholderItem(for: tabID),
      PanePlaceholderItem(
        id: "pane-1",
        displayIndex: 1,
        title: "Browser",
        kind: .browser
      )
    )
    XCTAssertEqual(
      surface.renderRequest(for: tabID, in: paneID),
      PaneContentRenderRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-1",
        displayIndex: 1,
        title: "Browser",
        kind: .browser,
        paneContent: PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .browser,
          fallbackTitle: "Browser"
        ),
        isKeyboardFocused: true
      )
    )
  }

  func testInjectedTerminalRendererDoesNotReplaceBrowserPlaceholder() throws {
    var requests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer { request in
      requests.append(request)
      return AnyView(Text("Injected terminal host"))
    }
    let surface = PaneContentRendererHarness(kind: .browser, fallbackTitle: "Browser").makeSurface(
      paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)
    XCTAssertEqual(requests, [])
  }

  func testInjectedBrowserRendererReceivesBrowserContext() throws {
    let context = BrowserPaneContext(
      currentURL: URL(string: "https://example.com/docs"),
      title: "Docs"
    )
    var terminalRequests: [PaneContentRenderRequest] = []
    var previewRequests: [PaneContentRenderRequest] = []
    var browserRequests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer(
      render: { request in
        terminalRequests.append(request)
        return AnyView(Text("Injected terminal host"))
      },
      renderFilePreview: { request in
        previewRequests.append(request)
        return AnyView(Text("Injected file preview"))
      },
      renderBrowser: { request in
        browserRequests.append(request)
        return AnyView(Text("Injected browser host"))
      }
    )
    let surface = PaneContentRendererHarness(
      kind: .browser,
      fallbackTitle: "Browser",
      browserContext: context
    ).makeSurface(paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)

    XCTAssertEqual(terminalRequests, [])
    XCTAssertEqual(previewRequests, [])
    XCTAssertEqual(
      browserRequests,
      [
        PaneContentRenderRequest(
          workspaceTabID: "tab-1",
          paneContentID: "pane-1",
          displayIndex: 1,
          title: "Docs",
          kind: .browser,
          paneContent: PaneContentRecord(
            id: "pane-1",
            displayIndex: 1,
            kind: .browser,
            browserContext: context,
            fallbackTitle: "Browser"
          ),
          isKeyboardFocused: true
        )
      ]
    )
  }

  func testInjectedRendererRendersSSHTerminalHost() throws {
    var requests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer { request in
      requests.append(request)
      return AnyView(Text("Injected terminal host"))
    }
    let surface = PaneContentRendererHarness(kind: .sshTerminal, fallbackTitle: "ssh").makeSurface(
      paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)
    XCTAssertEqual(
      requests,
      [
        PaneContentRenderRequest(
          workspaceTabID: "tab-1",
          paneContentID: "pane-1",
          displayIndex: 1,
          title: "ssh",
          kind: .sshTerminal,
          paneContent: PaneContentRecord(
            id: "pane-1",
            displayIndex: 1,
            kind: .sshTerminal,
            fallbackTitle: "ssh"
          ),
          isKeyboardFocused: true
        )
      ]
    )
  }

  func testInjectedFilePreviewRendererReceivesPreviewContext() throws {
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/workspace/README.md"),
      metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text)
    )
    var terminalRequests: [PaneContentRenderRequest] = []
    var previewRequests: [PaneContentRenderRequest] = []
    let renderer = PaneContentRenderer(
      render: { request in
        terminalRequests.append(request)
        return AnyView(Text("Injected terminal host"))
      },
      renderFilePreview: { request in
        previewRequests.append(request)
        return AnyView(Text("Injected file preview"))
      }
    )
    let surface = PaneContentRendererHarness(
      kind: .filePreview,
      fallbackTitle: "Preview",
      filePreviewContext: context
    ).makeSurface(paneContentRenderer: renderer)
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    _ = surface.renderContent(for: tabID, in: paneID)

    XCTAssertEqual(terminalRequests, [])
    XCTAssertEqual(
      previewRequests,
      [
        PaneContentRenderRequest(
          workspaceTabID: "tab-1",
          paneContentID: "pane-1",
          displayIndex: 1,
          title: "README.md",
          kind: .filePreview,
          paneContent: PaneContentRecord(
            id: "pane-1",
            displayIndex: 1,
            kind: .filePreview,
            filePreviewContext: context,
            fallbackTitle: "Preview"
          ),
          isKeyboardFocused: true
        )
      ]
    )
  }

  func testSSHTerminalRepairRequestsUseInjectedTerminalRenderer() throws {
    var repairRequests: [[PaneContentRenderRequest]] = []
    let renderer = PaneContentRenderer(
      render: { _ in AnyView(Text("Injected terminal host")) },
      repairVisibleContent: { requests in
        repairRequests.append(requests)
      }
    )
    let surface = PaneContentRendererHarness(kind: .sshTerminal, fallbackTitle: "ssh").makeSurface(
      paneContentRenderer: renderer)
    repairRequests.removeAll()

    surface.repairVisibleTerminalHostsAfterLayout()

    XCTAssertEqual(
      repairRequests,
      [
        [
          PaneContentRenderRequest(
            workspaceTabID: "tab-1",
            paneContentID: "pane-1",
            displayIndex: 1,
            title: "ssh",
            kind: .sshTerminal,
            paneContent: PaneContentRecord(
              id: "pane-1",
              displayIndex: 1,
              kind: .sshTerminal,
              fallbackTitle: "ssh"
            ),
            isKeyboardFocused: true
          )
        ]
      ]
    )
  }

}

@MainActor
private final class PaneContentRendererHarness {
  private let kind: PaneKind
  private let fallbackTitle: String
  private let filePreviewContext: FilePreviewPaneContext?
  private let browserContext: BrowserPaneContext?

  init(
    kind: PaneKind,
    fallbackTitle: String = "Terminal 1",
    filePreviewContext: FilePreviewPaneContext? = nil,
    browserContext: BrowserPaneContext? = nil
  ) {
    self.kind = kind
    self.fallbackTitle = fallbackTitle
    self.filePreviewContext = filePreviewContext
    self.browserContext = browserContext
  }

  func makeSurface(paneContentRenderer: PaneContentRenderer? = nil) -> BonsplitWorkspaceTabSurface {
    BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: kind,
          filePreviewContext: filePreviewContext,
          browserContext: browserContext,
          fallbackTitle: fallbackTitle
        )
      ],
      applySnapshot: { _ in .applied("tab-1") },
      paneContentRenderer: paneContentRenderer
    )
  }
}
