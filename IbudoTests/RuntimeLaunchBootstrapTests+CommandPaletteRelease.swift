import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testSSHPaletteDoesNotSearchRetainedLocalIndex() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try Data().write(to: rootURL.appendingPathComponent("NeedleFile.swift"))
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path)
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let paneID = try XCTUnwrap(context.lastTerminalLikePane?.id ?? context.selectedPane?.id)
    let snapshot = await settleCommandPaletteFileSearchSnapshot(runtime: runtime, tabID: tabID)
    XCTAssertNotNil(snapshot)

    let palette = runtime.commandPaletteController
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
    palette.close()

    var sshContext = context
    sshContext.selectedPane = PaneActionContext(
      id: paneID, index: 0, kind: .sshTerminal, title: "Coder")
    sshContext.lastTerminalLikePane = TerminalLikeActionContext(id: paneID)
    palette.open(context: sshContext, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.isEmpty)
    XCTAssertEqual(palette.renderModel.feedback, "File search is unavailable for this remote folder.")
  }

  func testPaletteSearchesLocalFilesWhenALocalPaneIsFocusedAfterAnSSHPane() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try Data().write(to: rootURL.appendingPathComponent("NeedleFile.swift"))
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path)
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let paneID = try XCTUnwrap(context.lastTerminalLikePane?.id ?? context.selectedPane?.id)
    let snapshot = await settleCommandPaletteFileSearchSnapshot(runtime: runtime, tabID: tabID)
    XCTAssertNotNil(snapshot)

    // The SSH pane is still the last terminal, but a local diff is focused.
    var diffContext = context
    diffContext.selectedPane = PaneActionContext(
      id: "diff-pane", index: 1, kind: .diff, title: "Diff")
    diffContext.lastTerminalLikePane = TerminalLikeActionContext(
      id: paneID, remoteCWD: "/home/dev/project")
    let palette = runtime.commandPaletteController
    palette.open(context: diffContext, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
  }

  /// A local-control `search` addressed to a pane fills `deliveryTargetPane` and never moves focus.
  func testAddressedSearchLooksAtTheAddressedTerminalNotTheFocusedOne() {
    var context = ActionContextSnapshot()
    context.selectedPane = PaneActionContext(
      id: "focused", index: 0, kind: .terminal, title: "A", localCWD: "/focused")
    context.deliveryTargetPane = PaneActionContext(
      id: "addressed", index: 1, kind: .terminal, title: "B", localCWD: "/addressed")

    XCTAssertEqual(AddressedFileSource(context), .terminal("addressed", cwd: "/addressed"))
  }

  func testAddressedSSHPaneSearchesNoLocalFolderWhileALocalPaneIsFocused() {
    var context = ActionContextSnapshot()
    context.selectedPane = PaneActionContext(
      id: "focused", index: 0, kind: .terminal, title: "A", localCWD: "/focused")
    context.deliveryTargetPane = PaneActionContext(
      id: "ssh", index: 1, kind: .sshTerminal, title: "SSH", remoteCWD: "/srv/app")

    XCTAssertEqual(AddressedFileSource(context), .none)
    context.deliveryTargetPane = PaneActionContext(
      id: "focused-diff", index: 2, kind: .diff, title: "Diff")
    XCTAssertEqual(AddressedFileSource(context), .none)
    context.selectedPane = context.deliveryTargetPane
    XCTAssertEqual(AddressedFileSource(context), .focusedPanel)
  }

  func testPaletteBuildsTheFileIndexOnlyInTheFilesScope() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try Data().write(to: rootURL.appendingPathComponent("NeedleFile.swift"))
    let (runtime, context, model) = try await Self.reconciledFileSearchRuntime(root: rootURL)
    let palette = runtime.commandPaletteController

    palette.open(context: context)
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(model.status, .idle, "Opening the palette must not scan the root.")

    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(model.status, .idle, "An unscoped search must not scan the root.")
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })
    palette.close()

    // Entering the scope on a cold index builds it; the query typed meanwhile finds the file.
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    for _ in 0..<100 where model.status.isAwaitingIndex {
      try await Task.sleep(for: .milliseconds(20))
    }
    palette.refreshResultsIfOpen()
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
  }

  func testNonFileScopeDoesNotWaitForAnIndexNothingBuilds() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let (runtime, context, model) = try await Self.reconciledFileSearchRuntime(root: rootURL)
    let palette = runtime.commandPaletteController

    palette.open(context: context, scope: PaletteScopes.scope(id: "commands"))
    palette.updateQuery("zzqqxxnomatch")
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(model.status, .idle, "A commands search must not scan the root.")
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "No matching commands")
  }

  private static func reconciledFileSearchRuntime(root rootURL: URL) async throws -> (
    IbudoRuntime, ActionContextSnapshot, FileSearchRuntimeModel
  ) {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path
    )
    await runtime.reconcileFileTreeRuntimes()
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    return (runtime, context, try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: tabID)))
  }

  func testPaletteReportsLimitedFileSearchEvenWithoutMatches() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("NeedleFile.swift")
    try Data().write(to: fileURL)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixtureWithFeed,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path
    )
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let store = runtime.fileSearchRuntimeStore
    let settled = await settleCommandPaletteFileSearchSnapshot(runtime: runtime, tabID: tabID)
    let snapshot = try XCTUnwrap(settled)
    let model = try XCTUnwrap(store.model(for: tabID))
    let records = await store.recordsForTesting(tabID)
    let palette = runtime.commandPaletteController

    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
    XCTAssertNil(palette.renderModel.feedback)

    model.publishStored(
      root: snapshot.root,
      status: .limited(FileSearchIndexSummary(indexedCount: 1, limitReasons: [.recordCount])),
      records: records)
    palette.refreshResultsIfOpen()
    await palette.waitForPendingSearchForTesting()
    let note = "Searched 1 items in \((rootURL.path as NSString).abbreviatingWithTildeInPath), "
      + "nearest folders first. Open a project folder to search everything."
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
    XCTAssertEqual(palette.renderModel.feedback, note)
    XCTAssertEqual(
      palette.renderModel.selecting(0, feedback: "File unavailable.").feedback,
      "\(note) File unavailable.")

    palette.close()
    palette.open(context: context)
    palette.updateQuery("NeedleFile")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })
    XCTAssertNil(palette.renderModel.feedback, "The unscoped list says nothing about files.")
    palette.close()

    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("zzzz-nonexistent-file")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.isEmpty)
    XCTAssertEqual(palette.renderModel.feedback, note)

    for query in ["", " \n "] {
      palette.updateQuery("NeedleFile")
      palette.updateQuery(query)
      XCTAssertNil(palette.renderModel.feedback)
      await palette.waitForPendingSearchForTesting()
      XCTAssertNil(palette.renderModel.feedback)
    }
  }

  func testOpenPaletteFileSearchObservationReleasesRuntimeStore() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let harness = FileSearchRuntimeHarness()
    let context = actionContext(localCWD: rootURL.path)
    let rootContext = try fileTreeRootContext(rootPath: rootURL.path)
    let record = try searchRecord(
      rootPath: rootURL.path,
      path: rootURL.appendingPathComponent("Tracked.swift").path
    )
    harness.storedSnapshots[rootURL.path] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )

    weak var releasedStore: FileSearchRuntimeStore?
    weak var releasedController: CommandPaletteController?
    var store: FileSearchRuntimeStore? = harness.store()
    var controller: CommandPaletteController? = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { _, _, publish in _ = publish([], "complete") },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )

    do {
      let activeStore = try XCTUnwrap(store)
      let activeController = try XCTUnwrap(controller)
      await activeStore.reconcileSelectedTab(
        context: context,
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: [rootContext.workspaceTabID]
      )
      activeStore.requestIndex(tabID: rootContext.workspaceTabID)
      let model = try XCTUnwrap(activeStore.model(for: rootContext.workspaceTabID))
      for _ in 0..<100 where model.recordCount == 0 {
        try? await Task.sleep(for: .milliseconds(10))
      }
      let indexedRecords = await activeStore.recordsForTesting(rootContext.workspaceTabID)
      XCTAssertEqual(indexedRecords, [record])
      FileSearchPaletteObservation(
        controller: activeController,
        fileSearchRuntimeStore: activeStore
      ).start()
      activeController.open(context: context)
      await Task.yield()

      releasedStore = activeStore
      releasedController = activeController
    }
    store = nil
    controller = nil

    for _ in 0..<100 where releasedStore != nil || releasedController != nil {
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertNil(releasedStore)
    XCTAssertNil(releasedController)
  }

  func testEmptyPaletteWaitsForLocalFileIndexToFinish() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path)
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let store = runtime.fileSearchRuntimeStore
    await runtime.reconcileFileTreeRuntimes()
    store.requestIndex(tabID: tabID)
    let model = try XCTUnwrap(store.model(for: tabID))
    for _ in 0..<100 {
      if case .ready = model.status { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard case .ready = model.status else { return XCTFail("Fixture index did not settle") }
    let identity = try XCTUnwrap(model.rootIdentity)
    model.publishStored(root: identity, status: .indexing(.init()), records: [])

    let palette = runtime.commandPaletteController
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("zzzz-nonexistent-file")
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Searching…")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Searching…")

    model.publishStored(root: identity, status: .ready(.init()), records: [])
    for _ in 0..<100 {
      if palette.renderModel.emptyResultsMessage == "No matching files" { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "No matching files")

    // The palette asks a failed index to scan again, so the folder has to be gone.
    try FileManager.default.removeItem(at: rootURL)
    let unsearched = "This folder could not be searched."
    model.publishStored(root: identity, status: .failed(.failedIndexing, nil), records: [])
    for _ in 0..<100 {
      if palette.renderModel.emptyResultsMessage == unsearched { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, unsearched)
  }

  func testFileIndexTickKeepsActionRowsWhileADraftChangeRebuildsThem() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: rootURL.path)
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    await runtime.reconcileFileTreeRuntimes()
    runtime.fileSearchRuntimeStore.requestIndex(tabID: tabID)
    let model = try XCTUnwrap(runtime.fileSearchRuntimeStore.model(for: tabID))
    for _ in 0..<200 {
      if case .ready = model.status { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let identity = try XCTUnwrap(model.rootIdentity)
    let palette = runtime.commandPaletteController
    palette.open(context: context)
    let revision = palette.searchRowsRevision

    let record = try searchRecord(
      rootPath: rootURL.path, path: rootURL.appendingPathComponent("Tick.swift").path)
    let mirrorRevision = model.mirrorRevision
    model.publishStored(root: identity, status: .ready(.init()), records: [record])
    for _ in 0..<500 where model.mirrorRevision == mirrorRevision {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertNotEqual(model.mirrorRevision, mirrorRevision)
    for _ in 0..<5 { await Task.yield() }
    XCTAssertEqual(palette.searchRowsRevision, revision)

    _ = runtime.selectedWorkspaceTabStore.updateComposerDraftBody("draft", for: tabID)
    for _ in 0..<500 where palette.searchRowsRevision == revision {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertGreaterThan(palette.searchRowsRevision, revision)
  }

  func testLocalRootQueryPublishesOneAsyncPhaseAndIsNotSearching() async throws {
    let slowPublications = LockedCounter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: { line in
        if line.contains("\"name\":\"palette.search.publication\""),
          line.contains("\"search.result\":\"published\""),
          !line.contains("\"search.phase\":\"ready\"")
        {
          slowPublications.increment()
        }
      }),
      copyToPasteboard: { _ in })
    let palette = runtime.commandPaletteController
    palette.open(context: runtime.currentActionContext())
    palette.updateQuery("zzzz-nonexistent-action")
    XCTAssertFalse(palette.renderModel.isSearching)
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(slowPublications.value, 1)
  }

  func testPaletteQueryOnAMissingRootSettlesInsteadOfLoopingScans() async throws {
    let searches = LockedCounter()
    let missing = "/ibudo-missing-root-\(UUID().uuidString)"
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: { line in
        if line.contains("\"name\":\"palette.search\"") { searches.increment() }
      }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: missing)
    await runtime.reconcileFileTreeRuntimes()
    let context = runtime.currentActionContext()
    let tabID = try XCTUnwrap(context.workspaceTab?.id)
    let store = runtime.fileSearchRuntimeStore
    let model = try XCTUnwrap(store.model(for: tabID))
    // The missing path must be the search root; with no root the store never scans.
    XCTAssertEqual(model.rootIdentity?.rootPath, missing)

    let palette = runtime.commandPaletteController
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("close")
    try await Task.sleep(for: .milliseconds(800))
    await palette.waitForPendingSearchForTesting()

    guard case .unavailable = model.status else { return XCTFail("Status was \(model.status)") }
    XCTAssertLessThan(searches.value, 20, "Each scan used to trigger the next search.")
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
