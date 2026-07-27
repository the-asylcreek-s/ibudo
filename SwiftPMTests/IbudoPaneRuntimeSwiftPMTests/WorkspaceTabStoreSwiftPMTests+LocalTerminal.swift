import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func testCreateLocalTerminalPaneAppendsToSelectedSlotAndInheritsLocalCWD() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/default"
    )
    #expect(store.recordTerminalReportedCWD("/repo", for: "pane-1"))
    let secondSlotPane = store.reservePlaceholderPaneIdentity(inheritingFrom: "pane-1")
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(
        selectedSlotID: secondSlotPane.slotID,
        secondPaneID: secondSlotPane.paneContent.id
      ),
      appendingPaneContent: secondSlotPane.paneContent
    )
    guard
      case .created(let browserPaneID) = store.createBrowserPane(
        context: BrowserPaneContext(),
        now: Date(timeIntervalSince1970: 20)
      )
    else {
      Issue.record("Expected browser pane creation")
      return
    }

    let result = store.createLocalTerminalPane(
      inheritingFrom: browserPaneID,
      now: Date(timeIntervalSince1970: 30)
    )

    guard case .created(let terminalPaneID) = result else {
      Issue.record("Expected local terminal creation, got \(result)")
      return
    }
    let tab = try #require(store.selectedTab)
    let selectedSlot = try #require(
      tab.layoutState.slotRecords.first { $0.id == secondSlotPane.slotID }
    )
    let terminalPane = try #require(
      tab.paneContents.first { $0.id == terminalPaneID }
    )
    #expect(
      selectedSlot.contentIDs == [secondSlotPane.paneContent.id, browserPaneID, terminalPaneID])
    #expect(selectedSlot.selectedContentID == terminalPaneID)
    #expect(tab.layoutState.selectedSlotID == secondSlotPane.slotID)
    #expect(tab.focusState.selectedPaneContentID == terminalPaneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == terminalPaneID)
    #expect(terminalPane.kind == .terminal)
    #expect(terminalPane.terminalContext?.requestedCWD == "/repo")
  }
}
