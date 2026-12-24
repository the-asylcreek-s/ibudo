import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileTreePanelViewTests {
  func testEmptyQueryKeepsExistingTreeRows() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let indexedFile = try searchResult(rootPath: "/repo", absolutePath: "/repo/Sources/App.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo", status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "app"),
        results: [
          indexedFile
        ])
    )
    let state = FileTreePanelViewState(searchQuery: "")

    XCTAssertEqual(model.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(model.searchContent(for: state), .inactive)
  }

  func testNonEmptyQueryRendersIndexedResultsAndPreviewPayloads() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let readme = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/README.md",
      byteSize: 42
    )
    let source = try searchResult(rootPath: "/repo", absolutePath: "/repo/Sources/App.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "app"),
        results: [readme, source]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "app")

    XCTAssertEqual(model.searchContent(for: state), .results(limited: false, totalResultCount: 2))
    XCTAssertEqual(model.visibleSearchRows(for: state).map(\.basename), ["README.md", "App.swift"])
    XCTAssertEqual(
      model.visibleSearchRows(for: state).map(\.relativePath), ["README.md", "Sources/App.swift"])
    XCTAssertEqual(model.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(
      model.openPreviewRequest(for: try XCTUnwrap(model.visibleSearchRows(for: state).first)),
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/repo/README.md"), "root_path": .string("/repo")]
      )
    )
  }

  func testSearchSelectionMovesDownAndClampsAtLastResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(searchQuery: "swift")
    let rows = model.visibleSearchRows(for: state)

    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[0].id)
    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[1].id)
    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[1].id)
  }

  func testSearchProjectionExcludesContainerResults() throws {
    let file = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    let directory = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Folder",
      kind: .directory
    )
    let package = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Bundle.app",
      kind: .package
    )
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 3)),
        query: FileSearchQuery(rawText: "file"),
        results: [directory, file, package]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "file")

    XCTAssertEqual(model.visibleSearchRows(for: state).map(\.id), [file.record.id])
    XCTAssertEqual(
      model.searchContent(for: state),
      .results(limited: false, totalResultCount: 1)
    )
  }

  func testSearchRowPrimaryAndFileActionsTargetSourceNvimPane() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    var presentation = FileTreePanelPresentation(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "file"),
        results: [result]
      ),
      isRefreshing: false, compactFailure: nil)
    presentation.nvimOpenPayload = ["registration_id": .string("reg-1")]
    let model = FileTreePanelModel(presentation: presentation)
    let row = try XCTUnwrap(
      model.visibleSearchRows(for: FileTreePanelViewState(searchQuery: "file")).first
    )

    XCTAssertEqual(
      model.primaryOpenRequest(for: row),
      ActionRequest(
        id: "tool.remote.nvim.open",
        payload: [
          "registration_id": .string("reg-1"),
          "remote_path": .string("/repo/File.swift"),
          "open_mode": .string("current_window"),
        ]
      )
    )
    XCTAssertEqual(
      model.openInNvimRequest(for: row, mode: .verticalSplit)?.payload["open_mode"],
      .string("vertical_split")
    )
    XCTAssertEqual(
      model.copyPathRequest(for: row),
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string("/repo/File.swift")])
    )
    XCTAssertEqual(
      model.copyRelativePathRequest(for: row),
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string("/repo/File.swift"), "root_path": .string("/repo")]
      )
    )
    XCTAssertEqual(
      model.revealInFinderRequest(for: row),
      ActionRequest(
        id: "file_tree.reveal_in_finder", payload: ["path": .string("/repo/File.swift")])
    )
    XCTAssertEqual(
      model.openExternallyRequest(for: row),
      ActionRequest(id: "file_tree.open_externally", payload: ["path": .string("/repo/File.swift")])
    )
  }

  func testSearchRowPrimaryFallsBackToPreviewWithoutNvim() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "file"),
        results: [result]
      )
    )
    let row = try XCTUnwrap(
      model.visibleSearchRows(for: FileTreePanelViewState(searchQuery: "file")).first
    )

    XCTAssertEqual(model.primaryOpenRequest(for: row), model.openPreviewRequest(for: row))
  }

  func testRemoteSearchRowPreviewsThroughTheTreeAndKeepsNvimPrimary() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    var tree = try panelState(rootPath: "/repo")
    tree.rootContext?.isRemote = true
    tree.rootContext?.remoteRootID = "remote-root"
    var presentation = FileTreePanelPresentation(
      state: tree,
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "file"),
        results: [result]
      ),
      isRefreshing: false, compactFailure: nil)
    let model = FileTreePanelModel(presentation: presentation)
    let state = FileTreePanelViewState(searchQuery: "file")
    let row = try XCTUnwrap(model.visibleSearchRows(for: state).first)

    XCTAssertTrue(model.showsSearchField)
    XCTAssertEqual(
      model.primaryOpenRequest(for: row),
      ActionRequest(
        id: "file_tree.open_preview",
        payload: [
          "path": .string("/repo/File.swift"), "root_path": .string("/repo"),
          "remote_root_id": .string("remote-root"),
        ]
      )
    )
    presentation.nvimOpenPayload = ["registration_id": .string("reg-1")]
    let withNvim = FileTreePanelModel(presentation: presentation)
    XCTAssertEqual(withNvim.primaryOpenRequest(for: row).id, "tool.remote.nvim.open")
    XCTAssertEqual(withNvim.openPreviewRequest(for: row).id, "file_tree.open_preview")
  }

  func testRemoteTreeWithoutARootKeepsItsMessageInsteadOfASearchField() {
    let model = FileTreePanelModel(
      state: FileTreePanelState(directoryState: .unavailable(.remoteUnavailable)))

    XCTAssertTrue(model.allowsSearch)
    XCTAssertFalse(model.showsSearchField)
  }

  func testSearchSelectionMovesUpFromNoSelectionToLastResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(searchQuery: "swift")

    XCTAssertEqual(
      state.moveSearchSelection(by: -1, model: model),
      model.visibleSearchRows(for: state).last?.id
    )
  }

  func testSearchSelectionReconcilePreservesExistingIDOrFallsBackToFirstResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let initialModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(
      selectedSearchResultID: second.record.id,
      searchQuery: "swift"
    )

    XCTAssertEqual(state.reconcileSearchSelection(model: initialModel), second.record.id)

    let refreshedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first]
      )
    )

    XCTAssertEqual(state.reconcileSearchSelection(model: refreshedModel), first.record.id)
  }

  func testClearingSearchSelectionPreservesTreeSelectionAndReturnBuildsPreviewRequest() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/Tree.swift", kind: .file)
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/Result.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "result"),
        results: [result]
      )
    )
    var state = FileTreePanelViewState(
      selectedEntryID: treeFile.id,
      selectedSearchResultID: result.record.id,
      searchQuery: "result"
    )

    XCTAssertEqual(
      state.selectedSearchResultPrimaryAction(model: model),
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/repo/Result.swift"), "root_path": .string("/repo")]
      )
    )

    state.searchQuery = ""
    XCTAssertNil(state.reconcileSearchSelection(model: model))
    XCTAssertNil(state.selectedSearchResultID)
    XCTAssertEqual(state.selectedEntryID, treeFile.id)
  }

  func testSearchQueryHonorsCurrentTreeFilterFlags() throws {
    let state = FileTreePanelViewState(searchQuery: "read")
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: false, showStaticNoise: true)
      )
    )

    XCTAssertEqual(
      state.searchQueryRequest(model: model),
      FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: true)
    )

    let hiddenModel = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false)
      )
    )

    XCTAssertEqual(
      state.searchQueryRequest(model: hiddenModel),
      FileSearchQuery(rawText: "read", includeHidden: true, includeStaticNoise: false)
    )
  }

  func testActiveSearchSynchronizationWaitsForCompatibleTargetAndIgnoresStatusChanges() throws {
    let state = FileTreePanelViewState(searchQuery: "read")
    let initiallyCompatibleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .queued,
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )
    let incompatibleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")]
      )
    )
    let sameRootOtherTabModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        workspaceTabID: "other-tab",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")]
      )
    )
    let newlyCompatibleQueuedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .queued,
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )
    let newlyCompatibleReadyModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )

    XCTAssertNotNil(initiallyCompatibleModel.searchReissueToken(for: state))
    XCTAssertNil(incompatibleModel.searchReissueToken(for: state))
    XCTAssertTrue(incompatibleModel.visibleSearchRows(for: state).isEmpty)
    XCTAssertNil(sameRootOtherTabModel.searchReissueToken(for: state))
    XCTAssertTrue(sameRootOtherTabModel.visibleSearchRows(for: state).isEmpty)
    XCTAssertNotNil(newlyCompatibleQueuedModel.searchReissueToken(for: state))
    XCTAssertEqual(
      newlyCompatibleQueuedModel.searchReissueToken(for: state),
      newlyCompatibleReadyModel.searchReissueToken(for: state)
    )
    XCTAssertNotEqual(
      newlyCompatibleReadyModel.searchReissueToken(for: state),
      newlyCompatibleReadyModel.searchReissueToken(
        for: FileTreePanelViewState(searchQuery: "other")
      )
    )
    XCTAssertNil(
      newlyCompatibleReadyModel.searchReissueToken(for: FileTreePanelViewState(searchQuery: "")))
  }

  func testLimitedAndFailedIndexStatesAreVisibleWithoutBlankingTreeRows() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")
    let limitedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .limited(.init(indexedCount: 1, limitReasons: [.recordCount])),
        query: FileSearchQuery(rawText: "read"),
        results: [result]
      )
    )
    let failedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .failed(.failedQuery, .init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [result],
        hasAcceptedQueryPresentation: true
      )
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(
      limitedModel.searchContent(for: state), .results(limited: true, totalResultCount: 1))
    XCTAssertEqual(
      failedModel.searchContent(for: state),
      .results(limited: false, totalResultCount: 1))
    XCTAssertEqual(failedModel.searchStatusLabel(for: state), "Failed")
    XCTAssertEqual(failedModel.visibleSearchRows(for: state).map(\.relativePath), ["README.md"])
    XCTAssertEqual(limitedModel.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(failedModel.visibleRows.map(\.entry.id), [treeFile.id])
  }

  func testStaleEmptyIndexStateDoesNotRenderReadyEmptyMessage() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let readyModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 0)),
        query: FileSearchQuery(rawText: "missing"),
        results: []
      )
    )
    let staleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .stale(.init(indexedCount: 7)),
        query: FileSearchQuery(rawText: "missing"),
        results: []
      )
    )
    let state = FileTreePanelViewState(searchQuery: "missing")

    XCTAssertEqual(readyModel.searchContent(for: state), .message(title: "No results", detail: nil))
    XCTAssertEqual(
      staleModel.searchContent(for: state),
      .message(title: "Stale results", detail: "Index refresh pending"))
    XCTAssertEqual(staleModel.searchStatusLabel(for: state), "Stale")
    XCTAssertEqual(staleModel.visibleRows.map(\.entry.id), [treeFile.id])
  }

  func testPendingReadyIndexSearchRendersSearchingUntilEmptyResultCompletes() throws {
    let state = FileTreePanelViewState(searchQuery: "missing")
    let pendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let completedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: true
      )
    )
    let limitedPendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .limited(.init(indexedCount: 4, limitReasons: [.recordCount])),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let indexingCompletedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .indexing(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: true
      )
    )
    let indexingPendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .indexing(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )

    XCTAssertEqual(
      pendingModel.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertEqual(
      completedModel.searchContent(for: state),
      .message(title: "No results", detail: nil)
    )
    XCTAssertEqual(
      limitedPendingModel.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertEqual(
      indexingCompletedModel.searchContent(for: state),
      .message(title: "Indexing files", detail: nil)
    )
    XCTAssertEqual(
      indexingPendingModel.searchContent(for: state),
      .message(title: "Indexing files", detail: nil)
    )
  }

  func testSameQueryPendingGenerationHidesStaleRowsAndActionsUntilAccepted() throws {
    let staleResult = try searchResult(
      rootPath: "/repo", absolutePath: "/repo/Stale.swift")
    let pendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "same"),
        results: [staleResult],
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let acceptedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "same"),
        results: [staleResult],
        hasAcceptedQueryPresentation: true
      )
    )
    var state = FileTreePanelViewState(
      selectedSearchResultID: staleResult.record.id,
      searchQuery: "same"
    )

    XCTAssertEqual(pendingModel.visibleSearchRows(for: state), [])
    XCTAssertNil(state.selectedSearchResultPrimaryAction(model: pendingModel))
    XCTAssertNil(state.reconcileSearchSelection(model: pendingModel))
    XCTAssertEqual(acceptedModel.visibleSearchRows(for: state).map(\.id), [staleResult.record.id])
    state.selectedSearchResultID = staleResult.record.id
    XCTAssertNotNil(state.selectedSearchResultPrimaryAction(model: acceptedModel))
  }

  func testMismatchedSearchSnapshotQueryAndFiltersHideOldRows() throws {
    let oldResult = try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")
    let queryMismatchModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [oldResult]
      )
    )
    let filterMismatchModel = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false)
      ),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: false),
        results: [oldResult]
      )
    )
    let changedQueryState = FileTreePanelViewState(searchQuery: "app")
    let changedFilterState = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(queryMismatchModel.visibleSearchRows(for: changedQueryState), [])
    XCTAssertEqual(
      queryMismatchModel.searchContent(for: changedQueryState),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(queryMismatchModel.visibleSearchRows(for: changedQueryState).first)

    XCTAssertEqual(filterMismatchModel.visibleSearchRows(for: changedFilterState), [])
    XCTAssertEqual(
      filterMismatchModel.searchContent(for: changedFilterState),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(filterMismatchModel.visibleSearchRows(for: changedFilterState).first)
  }

  func testMismatchedSearchSnapshotRootHidesOldRowsWhileSearching() throws {
    let oldResult = try searchResult(rootPath: "/other", absolutePath: "/other/README.md")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [oldResult]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(model.visibleSearchRows(for: state), [])
    XCTAssertEqual(
      model.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(model.visibleSearchRows(for: state).first)
  }

}
