import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapFileTreeTests {
  func testUnchangedWatchReloadDoesNotInvalidateTreeAtStartOrCompletion() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)
    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let initialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initial = try XCTUnwrap(initialRequest)
    await loader.finish(initial, state: loadedState(for: initial, childName: "existing.txt"))
    _ = await initialLoad.value
    let originalState = model.state

    let start = FileTreePublicationProbe { _ = model.state }
    let reload = Task { @MainActor in await model.refreshForFileWatch(path: directory.path) }
    let reloadRequest = await loader.waitForRequest(directoryPath: directory.path)
    let request = try XCTUnwrap(reloadRequest)
    XCTAssertEqual(start.invalidations, 0, "Watch reload start invalidated tree state")
    XCTAssertEqual(model.state.refreshIdentities, originalState.refreshIdentities)

    let completion = FileTreePublicationProbe { _ = model.state }
    await loader.finish(request, state: loadedState(for: request, childName: "existing.txt"))
    let succeeded = await reload.value
    XCTAssertTrue(succeeded)
    XCTAssertEqual(completion.invalidations, 0, "Unchanged watch result invalidated tree state")
    XCTAssertEqual(
      model.state.directoryState.requestIdentity, originalState.directoryState.requestIdentity)
  }

  func testSameRootRefreshPreservesExpandedAndSelectedPathsThatStillExist() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, childName: "src", kind: .directory),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )
    model.retarget(
      FileTreeRuntimeTarget(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        sourcePaneContentID: "pane-1",
        sourcePaneTitle: nil,
        sourcePaneIndex: nil,
        rootPath: directory.path,
        providerGeneration: 1
      )
    )
    await model.loadRoot()
    model.toggleExpansion("src")
    model.toggleExpansion("src/nested")
    model.select("src/nested")

    await model.refresh(path: directory.path)

    XCTAssertEqual(model.state.expandedEntryIDs, ["src", "src/nested"])
    XCTAssertEqual(model.state.selectedEntryID, "src/nested")
  }

  func testRootRefreshKeepsAcceptedListingVisibleWhileLoaderIsSuspended() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let refresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertEqual(
      model.state.refreshIdentities[directory.path]?.requestID,
      refreshRequest.requestID
    )

    await loader.finish(
      refreshRequest,
      state: loadedState(for: refreshRequest, childName: "fresh.txt")
    )
    let refreshAccepted = await refresh.value
    XCTAssertTrue(refreshAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["fresh.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
  }

  func testHeaderRefreshRecoversVisibleExpandedChildFailureAfterRootSettles() async throws {
    let directory = try runtimeTemporaryDirectory()
    let childPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)

    let initialReconciliation = Task { @MainActor in
      await runtime.reconcileFileTreeRuntimes()
    }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    await initialReconciliation.value

    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    let failedWatcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: childPath)
    }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    let failedWatcherAccepted = await failedWatcherRefresh.value
    XCTAssertFalse(failedWatcherAccepted)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[childPath]),
      ["Cached.swift"]
    )
    XCTAssertNotNil(runtime.fileTreePanelPresentation().compactFailure)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "file_tree.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "file_tree.refresh"))
    )
    let receivedRootRetryRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRetryRequest = try XCTUnwrap(receivedRootRetryRequest)
    let prematureChildRetry = await loader.pendingRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    XCTAssertNil(prematureChildRetry)
    XCTAssertTrue(runtime.fileTreePanelPresentation().isRefreshing)

    await loader.finish(
      rootRetryRequest,
      state: loadedState(for: rootRetryRequest, childName: "Sources", kind: .directory)
    )
    let receivedChildRetryRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    let childRetryRequest = try XCTUnwrap(receivedChildRetryRequest)
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(
      model.state.refreshIdentities[childPath]?.requestID,
      childRetryRequest.requestID
    )
    XCTAssertNotNil(runtime.fileTreePanelPresentation().compactFailure)
    XCTAssertTrue(runtime.fileTreePanelPresentation().isRefreshing)

    await loader.finish(
      childRetryRequest,
      state: loadedState(for: childRetryRequest, childName: "Fresh.swift")
    )
    let settled = await waitUntil {
      model.state.refreshIdentities.isEmpty
    }

    XCTAssertTrue(settled)
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertNil(runtime.fileTreePanelPresentation().compactFailure)
    XCTAssertFalse(runtime.fileTreePanelPresentation().isRefreshing)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[childPath]),
      ["Fresh.swift"]
    )
  }

  func testSuccessfulRootRefreshSelectivelyPrunesFailureForRemovedExpandedDirectory()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    let childPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    let survivingChildPath = directory.appendingPathComponent("Tests", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)
    let childEntry = try FileTreeEntry(
      rootPath: directory.path,
      absolutePath: childPath,
      kind: .directory
    )
    let survivingChildEntry = try FileTreeEntry(
      rootPath: directory.path,
      absolutePath: survivingChildPath,
      kind: .directory
    )

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: [childEntry, survivingChildEntry])
    )
    let initialRootAccepted = await initialRootLoad.value
    XCTAssertTrue(initialRootAccepted)

    model.toggleExpansion("Sources")
    model.select("Sources/Cached.swift")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    model.toggleExpansion("Tests")
    let initialSurvivingChildLoad = Task {
      @MainActor in await model.refresh(path: survivingChildPath)
    }
    let receivedInitialSurvivingChildRequest = await loader.waitForRequest(
      directoryPath: survivingChildPath
    )
    let initialSurvivingChildRequest = try XCTUnwrap(receivedInitialSurvivingChildRequest)
    await loader.finish(
      initialSurvivingChildRequest,
      state: loadedState(
        for: initialSurvivingChildRequest,
        childName: "CachedTest.swift"
      )
    )
    let initialSurvivingChildAccepted = await initialSurvivingChildLoad.value
    XCTAssertTrue(initialSurvivingChildAccepted)

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    let failedChildAccepted = await failedChildRefresh.value
    XCTAssertTrue(failedChildAccepted)

    let failedSurvivingChildRefresh = Task {
      @MainActor in await model.refresh(path: survivingChildPath)
    }
    let receivedFailedSurvivingChildRequest = await loader.waitForRequest(
      directoryPath: survivingChildPath,
      excluding: initialSurvivingChildRequest.requestID
    )
    let failedSurvivingChildRequest = try XCTUnwrap(receivedFailedSurvivingChildRequest)
    await loader.finish(
      failedSurvivingChildRequest,
      state: .failed(
        .failedListing,
        try XCTUnwrap(failedSurvivingChildRequest.identity)
      )
    )
    let failedSurvivingChildAccepted = await failedSurvivingChildRefresh.value
    XCTAssertTrue(failedSurvivingChildAccepted)
    XCTAssertEqual(model.state.refreshFailures[childPath], .failed(.failedListing))
    XCTAssertEqual(
      model.state.refreshFailures[survivingChildPath],
      .failed(.failedListing)
    )
    XCTAssertNotNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    let rootRefresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let receivedRootRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRefreshRequest = try XCTUnwrap(receivedRootRefreshRequest)
    await loader.finish(
      rootRefreshRequest,
      state: loadedState(for: rootRefreshRequest, entries: [survivingChildEntry])
    )
    let rootRefreshAccepted = await rootRefresh.value
    XCTAssertTrue(rootRefreshAccepted)

    XCTAssertFalse(model.state.expandedEntryIDs.contains("Sources"))
    XCTAssertTrue(model.state.expandedEntryIDs.contains("Tests"))
    XCTAssertNil(model.state.selectedEntryID)
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertEqual(
      model.state.refreshFailures[survivingChildPath],
      .failed(.failedListing)
    )
    XCTAssertNotNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )
  }

  func testConcurrentRootAndChildRefreshesKeepListingsAndSettleIndependently() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, childName: "Sources", kind: .directory)
    )
    let rootLoadAccepted = await rootLoad.value
    XCTAssertTrue(rootLoadAccepted)

    let childLoad = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: child.path)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let childLoadAccepted = await childLoad.value
    XCTAssertTrue(childLoadAccepted)

    let rootRefresh = Task { @MainActor in await model.refresh(path: directory.path) }
    let childRefresh = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedRootRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRefreshRequest = try XCTUnwrap(receivedRootRefreshRequest)
    let receivedChildRefreshRequest = await loader.waitForRequest(
      directoryPath: child.path,
      excluding: initialChildRequest.requestID
    )
    let childRefreshRequest = try XCTUnwrap(receivedChildRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )
    XCTAssertEqual(Set(model.state.refreshIdentities.keys), [directory.path, child.path])

    await loader.finish(
      rootRefreshRequest,
      state: loadedState(for: rootRefreshRequest, childName: "Sources", kind: .directory)
    )
    let rootRefreshAccepted = await rootRefresh.value
    XCTAssertTrue(rootRefreshAccepted)
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(
      model.state.refreshIdentities[child.path]?.requestID,
      childRefreshRequest.requestID
    )
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )

    await loader.finish(
      childRefreshRequest,
      state: loadedState(for: childRefreshRequest, childName: "Fresh.swift")
    )
    let childRefreshAccepted = await childRefresh.value
    XCTAssertTrue(childRefreshAccepted)
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Fresh.swift"]
    )
  }

  func testWatcherChildRefreshRetainsRowsUpdatesOnlyChildAndSettlesPresentation() async throws {
    let directory = try runtimeTemporaryDirectory()
    let child = directory.appendingPathComponent("Sources", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedRootRequest = await loader.waitForRequest(directoryPath: directory.path)
    let rootRequest = try XCTUnwrap(receivedRootRequest)
    await loader.finish(
      rootRequest,
      state: loadedState(for: rootRequest, childName: "Sources", kind: .directory)
    )
    let rootLoadAccepted = await rootLoad.value
    XCTAssertTrue(rootLoadAccepted)

    let childLoad = Task { @MainActor in await model.refresh(path: child.path) }
    let receivedChildRequest = await loader.waitForRequest(directoryPath: child.path)
    let childRequest = try XCTUnwrap(receivedChildRequest)
    await loader.finish(
      childRequest,
      state: loadedState(for: childRequest, childName: "Cached.swift")
    )
    let childLoadAccepted = await childLoad.value
    XCTAssertTrue(childLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: child.path)
    }
    let receivedWatcherRequest = await loader.waitForRequest(
      directoryPath: child.path,
      excluding: childRequest.requestID
    )
    let watcherRequest = try XCTUnwrap(receivedWatcherRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Cached.swift"]
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertFalse(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).isRefreshing
    )

    await loader.finish(
      watcherRequest,
      state: loadedState(for: watcherRequest, childName: "Fresh.swift")
    )
    let watcherRefreshAccepted = await watcherRefresh.value
    XCTAssertTrue(watcherRefreshAccepted)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["Sources"])
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[child.path]),
      ["Fresh.swift"]
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertFalse(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).isRefreshing
    )
  }

  func testWatcherRefreshFailureKeepsAcceptedRowsAndReturnsFalse() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: directory.path)
    }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])

    await loader.finish(
      refreshRequest,
      state: .failed(.failedListing, try XCTUnwrap(refreshRequest.identity))
    )
    let watcherRefreshLoaded = await watcherRefresh.value
    XCTAssertFalse(watcherRefreshLoaded)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(model.state.refreshFailures[directory.path], .failed(.failedListing))
  }

  func testWatcherUnavailableRefreshKeepsAcceptedRowsAndReturnsFalse() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(directoryPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)

    let watcherRefresh = Task {
      @MainActor in await model.refreshForFileWatch(path: directory.path)
    }
    let receivedRefreshRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRequest.requestID
    )
    let refreshRequest = try XCTUnwrap(receivedRefreshRequest)

    await loader.finish(refreshRequest, state: .unavailable(.missing))
    let watcherRefreshLoaded = await watcherRefresh.value

    XCTAssertFalse(watcherRefreshLoaded)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertNil(model.state.refreshIdentities[directory.path])
    XCTAssertEqual(model.state.refreshFailures[directory.path], .unavailable(.missing))
  }

  func testInitialLoadFailureStillReplacesEmptyContent() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedRequest = await loader.waitForRequest(directoryPath: directory.path)
    let request = try XCTUnwrap(receivedRequest)
    await loader.finish(
      request,
      state: .failed(.failedListing, try XCTUnwrap(request.identity))
    )

    let initialLoadAccepted = await initialLoad.value
    XCTAssertTrue(initialLoadAccepted)
    XCTAssertEqual(
      model.state.directoryState,
      .failed(.failedListing, try XCTUnwrap(request.identity))
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    XCTAssertTrue(model.state.refreshFailures.isEmpty)
  }
}

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  await fileTreeWaitUntil(predicate)
}
