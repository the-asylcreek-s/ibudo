import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

extension WorkspaceTabStoreSwiftPMTests {
  @Test
  @MainActor
  func testRestoredInitializerPreservesStableIDsAndSelection() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-a",
      slotID: "slot-a",
      displayIndex: 1,
      now: now
    )

    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    expectEqual(store.selectedTabID, "tab-a")
    expectEqual(store.tabs.map(\.id), ["tab-a"])
    expectEqual(store.tabs[0].paneContents.map(\.id), ["pane-a"])
  }

  @Test
  @MainActor
  func testRestoredInitializerAllocatesFreshIDsAboveRestoredIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-9",
      slotID: "slot-7",
      displayIndex: 1,
      now: now
    )

    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let reservation = store.reservePlaceholderPaneIdentity(for: "tab-a")

    expectEqual(reservation.paneContent.id, "pane-10")
    expectEqual(reservation.slotID, "slot-8")
  }

  @Test
  @MainActor
  func testRestoredInitializerAllocatesFreshTabIDsAboveRestoredIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-9",
      paneID: "pane-1",
      slotID: "slot-1",
      displayIndex: 1,
      now: now
    )
    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-9",
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let result = store.createTab(now: now)

    expectEqual(result, .created("tab-10"))
    expectEqual(store.tabs.map(\.id), ["tab-9", "tab-10"])
  }

  @Test
  @MainActor
  func testRestoredInitializerFallsBackWhenCustomGeneratorCollides() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabStore.makeRestoredTestTab(
      tabID: "tab-a",
      paneID: "pane-1",
      slotID: "slot-1",
      displayIndex: 1,
      now: now
    )
    let store = WorkspaceTabStore(
      restoredTabs: [tab],
      selectedTabID: "tab-a",
      idGenerator: WorkspaceTabIDGenerator(makeID: { _ in "tab-a" }),
      defaultTerminalCWD: "/Users/example",
      now: now
    )

    let result = store.createTab(now: now)

    guard case .created(let createdID) = result else {
      Issue.record("Expected a created tab")
      return
    }
    #expect(createdID != "tab-a")
    expectEqual(Set(store.tabs.map(\.id)).count, store.tabs.count)
  }
}

private extension WorkspaceTabStore {
  @MainActor
  static func makeRestoredTestTab(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    slotID: PaneSlotID,
    displayIndex: Int,
    now: Date
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: tabID,
      displayIndex: displayIndex,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
          fallbackTitle: "Terminal 1"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
