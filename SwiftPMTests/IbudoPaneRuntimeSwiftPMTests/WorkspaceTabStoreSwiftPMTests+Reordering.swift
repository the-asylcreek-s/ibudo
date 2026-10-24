import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func reorderKeepsContentDraftSidebarAndSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.renameTab("tab-1", title: "Server")
    store.updateComposerState(draft: "keep this draft", isExpanded: true, for: "tab-1")
    store.showSidebarMode(.git, for: "tab-1")
    _ = store.createTab()
    _ = store.createTab()
    _ = store.selectTab("tab-2")
    let before = Dictionary(uniqueKeysWithValues: store.tabs.map { ($0.id, $0) })

    #expect(store.reorderTab("tab-1", before: nil) == .reordered("tab-1"))
    #expect(store.tabs.map(\.id) == ["tab-2", "tab-3", "tab-1"])
    #expect(store.tabs.map(\.displayIndex) == [1, 2, 3])
    #expect(store.selectedTabID == "tab-2")
    for tab in store.tabs {
      #expect(tab.paneContents == before[tab.id]?.paneContents)
      #expect(tab.layoutState == before[tab.id]?.layoutState)
      #expect(tab.composerState == before[tab.id]?.composerState)
      #expect(tab.sidebarState == before[tab.id]?.sidebarState)
      #expect(tab.focusState == before[tab.id]?.focusState)
      #expect(tab.userTitleOverride == before[tab.id]?.userTitleOverride)
    }
    #expect(store.reorderTab("tab-1", before: "tab-2") == .reordered("tab-1"))
    #expect(store.tabs.map(\.id) == ["tab-1", "tab-2", "tab-3"])
    #expect(store.reorderTab("tab-1", before: "tab-3") == .reordered("tab-1"))
    #expect(store.tabs.map(\.id) == ["tab-2", "tab-1", "tab-3"])
  }

  @Test func invalidAndNoOpReordersDoNotMutateRecords() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let onlyTab = store.tabs
    #expect(store.reorderTab("tab-1", before: nil) == .unchanged)
    #expect(store.tabs == onlyTab)
    _ = store.createTab()
    let original = store.tabs
    #expect(store.reorderTab("tab-1", before: "tab-1") == .unchanged)
    #expect(store.reorderTab("tab-1", before: "tab-2") == .unchanged)
    #expect(store.reorderTab("tab-2", before: nil) == .unchanged)
    #expect(store.reorderTab("missing", before: "tab-1") == .notFound("missing"))
    #expect(store.reorderTab("tab-1", before: "missing") == .notFound("missing"))
    #expect(store.tabs == original)
    #expect(store.selectedTabID == "tab-2")
  }
}
