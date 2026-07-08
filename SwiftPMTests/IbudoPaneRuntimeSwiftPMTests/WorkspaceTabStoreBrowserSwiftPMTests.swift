import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

@MainActor
struct WorkspaceTabStoreBrowserSwiftPMTests {
  @Test func createsFocusedBrowserPaneInSelectedTab() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace",
      now: Date(timeIntervalSince1970: 10)
    )
    let selectedTabID = try #require(store.selectedTab?.id)
    let terminalPaneID = try #require(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    let context = BrowserPaneContext(
      currentURL: URL(string: "https://example.com/docs")!,
      title: "Docs"
    )

    let result = store.createBrowserPane(
      context: context,
      now: Date(timeIntervalSince1970: 20)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected browser pane creation, got \(result)")
      return
    }

    let tab = try #require(store.selectedTab)
    let pane = try #require(tab.paneContents.first { $0.id == paneID })
    #expect(tab.id == selectedTabID)
    #expect(pane.kind == .browser)
    #expect(pane.browserContext == context)
    #expect(pane.terminalContext == nil)
    #expect(pane.sshTerminalContext == nil)
    #expect(pane.filePreviewContext == nil)
    #expect(pane.effectiveTitle == "Docs")
    #expect(tab.layoutState.slotRecords.flatMap(\.contentIDs).contains(paneID))
    #expect(tab.focusState.selectedPaneContentID == paneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == terminalPaneID)
    #expect(tab.focusState.focusHistory.first == paneID)
  }

  @Test func appendsBrowserPaneToSelectedSplitSlot() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let helpers = WorkspaceTabStoreSwiftPMTests()
    let firstSlotPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      helpers.oneSlotStackSnapshot(secondPaneID: firstSlotPane.paneContent.id),
      appendingPaneContent: firstSlotPane.paneContent
    )
    let secondSlotPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      helpers.twoSlotStackSnapshot(
        selectedSlotID: secondSlotPane.slotID,
        firstSlotSecondPaneID: firstSlotPane.paneContent.id,
        secondSlotID: secondSlotPane.slotID,
        secondSlotPaneID: secondSlotPane.paneContent.id
      ),
      appendingPaneContent: secondSlotPane.paneContent
    )

    let result = store.createBrowserPane(
      context: BrowserPaneContext(currentURL: URL(string: "https://example.com")!),
      now: Date(timeIntervalSince1970: 30)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected browser pane creation, got \(result)")
      return
    }
    let selectedSlot = try #require(
      store.selectedTab?.layoutState.slotRecords.first { $0.id == secondSlotPane.slotID }
    )
    #expect(selectedSlot.contentIDs == [secondSlotPane.paneContent.id, paneID])
    #expect(selectedSlot.selectedContentID == paneID)
    #expect(store.selectedTab?.layoutState.selectedSlotID == secondSlotPane.slotID)
    #expect(store.selectedTab?.focusState.selectedPaneContentID == paneID)
  }

  @Test func updatesTargetedBrowserContextWithoutMutatingOtherContexts() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let originalContext = BrowserPaneContext(
      currentURL: URL(string: "https://example.com")!,
      title: "Home"
    )
    let created = store.createBrowserPane(context: originalContext)
    guard case .created(let paneID) = created else {
      Issue.record("Expected browser pane creation, got \(created)")
      return
    }
    let terminalBefore = try #require(
      store.selectedTab?.paneContents.first { $0.kind == .terminal }?.terminalContext
    )
    let updatedContext = BrowserPaneContext(
      currentURL: URL(string: "https://example.com/settings")!,
      title: "Settings",
      lastCommittedURL: URL(string: "https://example.com")!
    )

    #expect(store.updateBrowserPaneContext(updatedContext, for: paneID))

    let tab = try #require(store.selectedTab)
    let browserPane = try #require(tab.paneContents.first { $0.id == paneID })
    let terminalPane = try #require(tab.paneContents.first { $0.kind == .terminal })
    #expect(browserPane.browserContext == updatedContext)
    #expect(browserPane.effectiveTitle == "Settings")
    #expect(terminalPane.terminalContext == terminalBefore)
    #expect(terminalPane.sshTerminalContext == nil)
    #expect(terminalPane.filePreviewContext == nil)
    #expect(terminalPane.browserContext == nil)
  }

  @Test func browserPaneEffectiveTitleFallsBackThroughHostURLAndFallback() throws {
    let titled = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .browser,
      browserContext: BrowserPaneContext(
        currentURL: URL(string: "https://example.com/path")!,
        title: "Page"
      ),
      fallbackTitle: "Browser 1"
    )
    let override = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .browser,
      browserContext: BrowserPaneContext(
        currentURL: URL(string: "https://example.com/path")!,
        title: "Page"
      ),
      titleOverride: "Pinned",
      fallbackTitle: "Browser 2"
    )
    let host = PaneContentRecord(
      id: "pane-3",
      displayIndex: 3,
      kind: .browser,
      browserContext: BrowserPaneContext(
        currentURL: URL(string: "https://developer.apple.com/documentation")!
      ),
      fallbackTitle: "Browser 3"
    )
    let url = PaneContentRecord(
      id: "pane-4",
      displayIndex: 4,
      kind: .browser,
      browserContext: BrowserPaneContext(
        currentURL: URL(string: "file:///Users/asyl/README.md")!
      ),
      fallbackTitle: "Browser 4"
    )
    let fallback = PaneContentRecord(
      id: "pane-5",
      displayIndex: 5,
      kind: .browser,
      browserContext: BrowserPaneContext(),
      fallbackTitle: "Browser 5"
    )

    expectEqual(titled.effectiveTitle, "Page")
    expectEqual(override.effectiveTitle, "Pinned")
    expectEqual(host.effectiveTitle, "developer.apple.com")
    expectEqual(url.effectiveTitle, "file:///Users/asyl/README.md")
    expectEqual(fallback.effectiveTitle, "Browser 5")
  }

  @Test func focusesExistingTargetedBrowserPaneWithoutCreatingDuplicate() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let created = store.createBrowserPane(
      context: BrowserPaneContext(currentURL: URL(string: "https://example.com")!),
      now: Date(timeIntervalSince1970: 4)
    )
    guard case .created(let paneID) = created else {
      Issue.record("Expected browser pane creation, got \(created)")
      return
    }
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let focused = store.createBrowserPane(
      context: BrowserPaneContext(currentURL: URL(string: "https://example.com/new")!),
      targeting: paneID
    )

    #expect(focused == .focusedExisting(paneID))
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .browser }.count == 1)
    #expect(store.selectedTab?.paneContents.first { $0.id == paneID }?.browserContext?.currentURL?.absoluteString == "https://example.com/new")
    #expect(store.selectedTab?.focusState.selectedPaneContentID == paneID)
  }

  @Test func reportsMissingTabInvalidBrowserContextAndMissingTarget() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    #expect(
      store.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "mailto:user@example.com")!),
        in: "missing-tab"
      ) == .tabNotFound("missing-tab")
    )
    #expect(
      store.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "mailto:user@example.com")!),
        in: "tab-1"
      ) == .invalidContext
    )
    let emptyResult = store.createBrowserPane(
      context: BrowserPaneContext(currentURL: URL(string: "about:blank")!),
      in: "tab-1"
    )
    guard case .created(let emptyPaneID) = emptyResult else {
      Issue.record("Expected about:blank browser pane creation, got \(emptyResult)")
      return
    }
    #expect(
      store.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://example.com")!),
        targeting: "missing-pane",
        in: "tab-1"
      ) == .layoutRejected("browser_target_missing")
    )
    #expect(store.tabs.flatMap(\.paneContents).filter { $0.kind == .browser }.map(\.id) == [emptyPaneID])
  }

  @Test func closingBrowserPaneRecordsLifecycleAndRestoresTerminalFocus() throws {
    let recorder = WorkspaceTabStoreSwiftPMTests.RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace",
      paneLifecycleRecorder: recorder
    )
    let created = store.createBrowserPane(
      context: BrowserPaneContext(currentURL: URL(string: "https://example.com")!),
      now: Date(timeIntervalSince1970: 4)
    )
    guard case .created(let paneID) = created else {
      Issue.record("Expected browser pane creation, got \(created)")
      return
    }

    let result = store.closePaneContent(paneID, in: "tab-1", now: Date(timeIntervalSince1970: 5))

    expectEqual(result, .closed(closedPaneContentID: paneID, selectedPaneContentID: "pane-1"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(
      recorder.events,
      [
        .focused(paneID, Date(timeIntervalSince1970: 4)),
        .focused("pane-1", Date(timeIntervalSince1970: 5)),
        .closed(paneID, Date(timeIntervalSince1970: 5)),
      ]
    )
    expectEqual(recorder.contexts.map(\.paneKind), [.browser, .terminal, .browser])
  }
}
