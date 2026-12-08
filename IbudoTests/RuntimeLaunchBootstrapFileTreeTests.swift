import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapFileTreeTests: XCTestCase {
  override func setUp() {
    super.setUp()
    FileWatchRefreshCoordinator.defaultThrottleForTesting = .milliseconds(15)
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = .milliseconds(10)
  }

  override func tearDown() {
    FileWatchRefreshCoordinator.defaultThrottleForTesting = nil
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = nil
    super.tearDown()
  }

  func testFilesPresentationRejectsMismatchedSearchRoot() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let snapshot = try presentationSearchSnapshot(
      rootPath: "/other",
      status: .ready(.init(indexedCount: 1)),
      query: FileSearchQuery(rawText: "read"),
      results: [presentationSearchResult(rootPath: "/other", absolutePath: "/other/README.md")]
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: snapshot,
      searchWorkIdentities: []
    )

    XCTAssertNil(presentation.searchSnapshot)
  }

  func testFilesPresentationRejectsStaleSearchIdentityForSamePath() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let snapshot = FileTreePanelSearchSnapshot(
      identity: FileTreePanelSearchIdentity(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/repo",
        sourcePaneContentID: "old-pane",
        rootGeneration: .initial
      ),
      status: .ready(.init(indexedCount: 0)),
      query: FileSearchQuery(rawText: "read"),
      results: []
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: snapshot,
      searchWorkIdentities: []
    )

    XCTAssertNil(presentation.searchSnapshot)
  }

  func testFilesPresentationRejectsIncompleteSearchIdentityForSamePath() throws {
    XCTAssertNil(
      FileTreePanelSearchIdentity.validated(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/repo",
        sourcePaneContentID: nil,
        rootGeneration: .initial
      )
    )
  }

  func testFilesPresentationAggregatesOnlyActiveRootWork() throws {
    var treeState = try presentationPanelState(rootPath: "/repo")
    treeState.refreshIdentities["/repo/Sources"] = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/repo",
      directoryPath: "/repo/Sources",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )
    let activeIdentity = FileSearchPresentationWorkIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let active = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: [activeIdentity]
    )
    treeState.refreshIdentities = [:]
    let settled = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    XCTAssertTrue(active.isRefreshing)
    XCTAssertFalse(settled.isRefreshing)
  }

  func testFilesPresentationIgnoresObsoleteRootSearchWork() throws {
    let treeState = try presentationPanelState(rootPath: "/new")
    let oldWork = FileSearchPresentationWorkIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/old",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )

    let presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: nil,
      searchWorkIdentities: [oldWork]
    )

    XCTAssertFalse(presentation.isRefreshing)
  }

  func testFilesPresentationUsesCompactFailureOnlyWithRetainedContent() throws {
    let cachedFile = try FileTreeEntry(
      rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    var cachedState = try presentationPanelState(rootPath: "/repo", entries: [cachedFile])
    cachedState.refreshFailures["/repo"] = .failed(.failedListing)
    let cached = makeFileTreePanelPresentation(
      treeState: cachedState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    let identity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/repo",
      directoryPath: "/repo",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-2"
    )
    var uncachedState = try presentationPanelState(rootPath: "/repo", entries: [])
    uncachedState.directoryState = .failed(.failedListing, identity)
    let uncached = makeFileTreePanelPresentation(
      treeState: uncachedState,
      searchSnapshot: nil,
      searchWorkIdentities: []
    )

    XCTAssertNotNil(cached.compactFailure)
    let cachedSearchResult = try presentationSearchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Search.md"
    )
    let recoveredSearch = makeFileTreePanelPresentation(
      treeState: cachedState,
      searchSnapshot: try presentationSearchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "search"),
        results: [cachedSearchResult]
      ),
      searchWorkIdentities: []
    )
    XCTAssertNotNil(recoveredSearch.compactFailure)
    XCTAssertNil(uncached.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: uncached).content,
      .message(title: "Unable to load files", detail: "Listing failed")
    )
  }

  func testAcceptedEmptySearchFailureRetainsNoResultsUntilRecovery() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let query = FileSearchQuery(rawText: "missing")
    let identity = FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let failed = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .failed(.failedQuery, nil),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let failedPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: failed,
      searchWorkIdentities: []
    )
    let state = FileTreePanelViewState(searchQuery: "missing")

    XCTAssertNotNil(failedPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: failedPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )

    let recovered = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .ready(.init(indexedCount: 1)),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let recoveredPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: recovered,
      searchWorkIdentities: []
    )
    XCTAssertNil(recoveredPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: recoveredPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )
  }

  func testAcceptedSearchPresentationSurvivesStoredSnapshotFailure() throws {
    let treeState = try presentationPanelState(rootPath: "/repo")
    let identity = FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
    let query = FileSearchQuery(rawText: "read")
    let result = try presentationSearchResult(
      rootPath: "/repo",
      absolutePath: "/repo/README.md"
    )
    let acceptedRows = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [result],
      hasAcceptedQueryPresentation: true
    )
    let rowsPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: acceptedRows,
      searchWorkIdentities: []
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertNotNil(rowsPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: rowsPresentation).searchContent(for: state),
      .results(limited: false, totalResultCount: 1)
    )

    let acceptedEmpty = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: true
    )
    let emptyPresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: acceptedEmpty,
      searchWorkIdentities: []
    )
    XCTAssertNotNil(emptyPresentation.compactFailure)
    XCTAssertEqual(
      FileTreePanelModel(presentation: emptyPresentation).searchContent(for: state),
      .message(title: "No results", detail: nil)
    )

    let firstFailure = FileTreePanelSearchSnapshot(
      identity: identity,
      status: .unavailable(.storageUnavailable),
      query: query,
      results: [],
      hasAcceptedQueryPresentation: false
    )
    let firstFailurePresentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: firstFailure,
      searchWorkIdentities: []
    )
    XCTAssertNil(firstFailurePresentation.compactFailure)
  }
}

private func presentationPanelState(
  rootPath: String,
  entries: [FileTreeEntry] = []
) throws -> FileTreePanelState {
  let context = try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    rootPath: rootPath,
    sourcePaneContentID: "pane-1"
  )
  let identity = try FileTreeRequestIdentity(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    panelMode: .files,
    rootPath: rootPath,
    directoryPath: rootPath,
    sourcePaneContentID: "pane-1",
    contextGeneration: .initial,
    requestID: "presentation-request"
  )
  let directoryState = FileTreeDirectoryState.loaded(
    FileTreeDirectoryListing(
      entries: entries,
      isLimited: false,
      totalEntryCount: entries.count
    ),
    identity
  )
  return FileTreePanelState(
    rootContext: context,
    directoryState: directoryState,
    directoryStates: [rootPath: directoryState]
  )
}

private func presentationSearchSnapshot(
  rootPath: String,
  status: FileSearchIndexStatus,
  query: FileSearchQuery,
  results: [FileSearchResult]
) throws -> FileTreePanelSearchSnapshot {
  FileTreePanelSearchSnapshot(
    identity: FileTreePanelSearchIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: rootPath,
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    ),
    status: status,
    query: query,
    results: results
  )
}

private func presentationSearchResult(
  rootPath: String,
  absolutePath: String
) throws -> FileSearchResult {
  try FileSearchResult(
    record: FileSearchRecord(
      rootPath: rootPath,
      absolutePath: absolutePath,
      kind: .file
    ),
    score: 100
  )
}
