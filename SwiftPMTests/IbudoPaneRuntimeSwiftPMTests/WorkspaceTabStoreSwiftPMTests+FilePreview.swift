import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

@MainActor
struct WorkspaceTabStoreFilePreviewSwiftPMTests {
  @Test func createsFocusedLocalFilePreviewPaneInSelectedTab() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace",
      now: Date(timeIntervalSince1970: 10)
    )
    let selectedTabID = try #require(store.selectedTab?.id)
    let terminalPaneID = try #require(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    let location = try LocalFileLocation(path: "Sources/App.swift", rootPath: "/workspace")

    let result = store.createOrFocusLocalFilePreviewPane(
      location: location,
      now: Date(timeIntervalSince1970: 20)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected preview pane creation, got \(result)")
      return
    }

    let tab = try #require(store.selectedTab)
    let pane = try #require(tab.paneContents.first { $0.id == paneID })
    #expect(tab.id == selectedTabID)
    #expect(pane.kind == .filePreview)
    #expect(pane.filePreviewContext?.location.path == "/workspace/Sources/App.swift")
    #expect(pane.terminalContext == nil)
    #expect(pane.sshTerminalContext == nil)
    #expect(pane.effectiveTitle == "App.swift")
    #expect(tab.layoutState.slotRecords.flatMap(\.contentIDs).contains(paneID))
    #expect(tab.focusState.selectedPaneContentID == paneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == terminalPaneID)
    #expect(tab.focusState.focusHistory.first == paneID)
  }

  @Test func focusesExistingLocalFilePreviewPaneForSameNormalizedPath() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let originalContext = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/workspace/Sources/../Sources/App.swift"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 8, column: 2, verticalOffset: 40),
      selection: FilePreviewSelection(range: 4..<12),
      metadata: FilePreviewPersistedMetadata(
        displayName: "App.swift",
        detectedType: .text,
        byteCount: 128,
        contentTypeIdentifier: "public.swift-source"
      )
    )
    let replacementContext = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "Sources/App.swift", rootPath: "/workspace"),
      mode: .metadata,
      scroll: FilePreviewScrollPosition(line: 1, column: 0, verticalOffset: 8),
      selection: nil,
      metadata: FilePreviewPersistedMetadata(
        displayName: "Renamed.swift",
        detectedType: .binary,
        byteCount: 512,
        contentTypeIdentifier: "public.data"
      )
    )
    let created = store.createOrFocusLocalFilePreviewPane(context: originalContext)
    guard case .created(let paneID) = created else {
      Issue.record("Expected preview pane creation, got \(created)")
      return
    }
    let createdPaneID = paneID
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let focused = store.createOrFocusLocalFilePreviewPane(context: replacementContext)

    #expect(focused == .focusedExisting(createdPaneID))
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count == 1)
    #expect(
      store.selectedTab?.paneContents.first { $0.id == createdPaneID }?.filePreviewContext
        == originalContext
    )
    #expect(store.selectedTab?.focusState.selectedPaneContentID == createdPaneID)
  }

  @Test func appendsLocalFilePreviewPaneToSelectedSplitSlot() throws {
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

    let result = store.createOrFocusLocalFilePreviewPane(
      location: try LocalFileLocation(path: "/workspace/README.md"),
      now: Date(timeIntervalSince1970: 30)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected preview pane creation, got \(result)")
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

  @Test func createsSeparateLocalFilePreviewPaneForDifferentNormalizedPath() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    _ = store.createOrFocusLocalFilePreviewPane(
      location: try LocalFileLocation(path: "/workspace/Sources/App.swift")
    )

    let result = store.createOrFocusLocalFilePreviewPane(
      location: try LocalFileLocation(path: "/workspace/README.md")
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected second preview pane creation, got \(result)")
      return
    }
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count == 2)
    #expect(store.selectedTab?.focusState.selectedPaneContentID == paneID)
  }

  @Test func reportsMissingTabWithoutCreatingLocalFilePreviewPane() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let result = store.createOrFocusLocalFilePreviewPane(
      location: try LocalFileLocation(path: "/workspace/README.md"),
      in: "missing-tab"
    )

    #expect(result == .tabNotFound("missing-tab"))
    #expect(store.tabs.flatMap(\.paneContents).allSatisfy { $0.kind != .filePreview })
  }
}
