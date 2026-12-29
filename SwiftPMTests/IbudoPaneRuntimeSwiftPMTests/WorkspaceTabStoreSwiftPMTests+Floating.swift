import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func floatingTabIsLeftOutOfTheNumbersAndIsNeverSelected() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()
    store.floatingTabID = "tab-2"

    #expect(store.visibleTabs.map(\.id) == ["tab-1", "tab-3"])
    #expect(store.visibleTabs.map(\.displayIndex) == [1, 2])
    #expect(store.selectTab("tab-2") == .notFound("tab-2"))
    // The floating tab is the nearest one before the closing tab, and then the nearest after it.
    _ = store.selectTab("tab-3")
    _ = store.removeSessionTab("tab-3")
    #expect(store.selectedTabID == "tab-1")
    _ = store.createTab()
    _ = store.selectTab("tab-1")
    _ = store.removeSessionTab("tab-1")
    #expect(store.selectedTabID == "tab-4")

    store.floatingTabID = nil
    #expect(store.tabs.map(\.displayIndex) == [1, 2])
  }

  @Test func floatingStepSaysWhatBecameOfThePane() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let pane = try #require(store.tabs.last?.paneContents.first?.id)
    #expect(store.floatingStep(pane) == .gone)
    store.floatingTabID = "tab-2"
    #expect(store.floatingStep(pane) == .keep)

    _ = store.createLocalTerminalPane(in: "tab-2", paneID: "beside")
    #expect(store.floatingStep(pane) == .moveOut(["beside"]))
    _ = store.closePaneContent(pane, in: "tab-2")
    #expect(store.floatingStep(pane) == .replaced)
    _ = store.removeSessionTab("tab-1")
    #expect(store.floatingStep("beside") == .becomesOrdinary)
  }
}
