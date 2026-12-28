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
  func testAFolderThatFailedToListIsReadAgainWithItsRoot() async throws {
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: "/project", loader: loader)
    let path = "/project/Sources"
    func finishRoot() async throws {
      let pending = await loader.waitForRequest(directoryPath: "/project")
      let root = try XCTUnwrap(pending)
      await loader.finish(
        root, state: loadedState(for: root, childName: "Sources", kind: .directory))
    }
    let rootLoad = Task { @MainActor in await model.loadRoot() }
    try await finishRoot()
    _ = await rootLoad.value
    model.toggleExpansion("Sources")
    let childLoad = Task { @MainActor in await model.loadOpenedDirectory(path: path) }
    let firstChild = await loader.waitForRequest(directoryPath: path)
    let failed = try XCTUnwrap(firstChild)
    await loader.finish(failed, state: .failed(.failedListing, try XCTUnwrap(failed.identity)))
    await childLoad.value

    let refresh = Task { @MainActor in await model.revalidateRootAndExpandedDirectories() }
    try await finishRoot()
    let retried = await loader.waitForRequest(directoryPath: path)
    let child = try XCTUnwrap(retried)
    await loader.finish(child, state: loadedState(for: child, childName: "Sources/a.txt"))
    _ = await refresh.value

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[path]), ["a.txt"])
  }

  func testRestoringRootLoadsInvalidatedExpandedListing() async throws {
    let loader = SuspendedFileTreeLoader()
    let target = fileTreeTarget(rootPath: "/project")
    let model = fileTreeRuntimeModel(rootPath: target.rootPath, loader: loader)
    let path = "/project/Sources"

    let rootLoad = Task { @MainActor in await model.loadRoot() }
    let firstRoot = await loader.waitForRequest(directoryPath: target.rootPath)
    let rootRequest = try XCTUnwrap(firstRoot)
    await loader.finish(
      rootRequest, state: loadedState(for: rootRequest, childName: "Sources", kind: .directory))
    _ = await rootLoad.value
    model.toggleExpansion("Sources")
    let childLoad = Task { @MainActor in await model.loadOpenedDirectory(path: path) }
    let firstChild = await loader.waitForRequest(directoryPath: path)
    let childRequest = try XCTUnwrap(firstChild)
    await loader.finish(childRequest, state: loadedState(for: childRequest, childName: "Sources/old.txt"))
    await childLoad.value

    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: target.workspaceID, workspaceTabID: target.workspaceTabID,
      rootPath: target.rootPath, sourcePaneContentID: target.sourcePaneContentID)
    model.invalidateDirectoryListings(for: try LocalFileWatchEvent(
      scope: scope, kind: .directoryChanges, changedPaths: [target.rootPath, path],
      invalidatedDirectories: [path], generation: .initial))
    let oldReload = Task { @MainActor in await model.refreshForFileWatch(path: path) }
    let pendingReload = await loader.waitForRequest(directoryPath: path)
    let oldRequest = try XCTUnwrap(pendingReload)
    _ = model.retarget(fileTreeTarget(rootPath: "/other"))
    _ = model.retarget(target)
    await loader.finish(oldRequest, state: loadedState(for: oldRequest, childName: "Sources/stale.txt"))
    _ = await oldReload.value
    XCTAssertEqual(model.state.expandedEntryIDs, ["Sources"])
    XCTAssertNil(model.state.directoryStates[path])

    let restore = Task { @MainActor in await model.revalidateRootAndExpandedDirectories() }
    let pendingRoot = await loader.waitForRequest(directoryPath: target.rootPath)
    let restoredRoot = try XCTUnwrap(pendingRoot)
    await loader.finish(
      restoredRoot, state: loadedState(for: restoredRoot, childName: "Sources", kind: .directory))
    if let restoredChild = await loader.waitForRequest(directoryPath: path) {
      await loader.finish(
        restoredChild, state: loadedState(for: restoredChild, childName: "Sources/new.txt"))
    }
    _ = await restore.value
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[path]), ["new.txt"])
  }

  func testReopeningFolderSupersedesListingStartedBeforeCollapse() async throws {
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: "/project", loader: loader)
    let child = "/project/Sources"
    model.toggleExpansion("Sources")
    let oldLoad = Task { @MainActor in await model.refresh(path: child) }
    let oldPending = await loader.waitForRequest(directoryPath: child)
    let oldRequest = try XCTUnwrap(oldPending)
    model.toggleExpansion("Sources")
    model.toggleExpansion("Sources")
    let reopened = Task { @MainActor in await model.loadOpenedDirectory(path: child) }
    let newRequest = await loader.waitForRequest(directoryPath: child, excluding: oldRequest.requestID)
    if let newRequest {
      await loader.finish(newRequest, state: loadedState(for: newRequest, childName: "Sources/new.txt"))
    }
    await reopened.value
    await loader.finish(oldRequest, state: loadedState(for: oldRequest, childName: "Sources/old.txt"))
    let acceptedOldLoad = await oldLoad.value
    XCTAssertNotNil(newRequest)
    XCTAssertFalse(acceptedOldLoad)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[child]), ["new.txt"])
  }

  func testRestoredRootKeepsTheCurrentNoiseNames() async throws {
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: "/project", loader: loader)
    let load = Task { @MainActor in await model.loadRoot() }
    let pending = await loader.waitForRequest(rootPath: "/project")
    let request = try XCTUnwrap(pending)
    await loader.finish(request, state: loadedState(for: request, childName: "a.txt"))
    _ = await load.value

    _ = model.retarget(fileTreeTarget(rootPath: "/other"))
    model.noiseNamesDidChange(["out"])
    _ = model.retarget(fileTreeTarget(rootPath: "/project"))

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["a.txt"])
    XCTAssertEqual(model.state.filters.noise, ["out"])
    // The change's own revalidation runs after the return.
    if let again = await loader.waitForRequest(
      directoryPath: "/project", excluding: request.requestID)
    {
      await loader.finish(again, state: loadedState(for: again, childName: "a.txt"))
    }
  }

  func testReturningToVisitedRootRestoresAcceptedRowsBeforeReloadCompletes() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "first-cached.txt")
    )
    let firstLoadAccepted = await firstLoad.value
    XCTAssertTrue(firstLoadAccepted)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)
    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "second-cached.txt")
    )
    let secondLoadAccepted = await secondLoad.value
    XCTAssertTrue(secondLoadAccepted)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    guard case .loaded(_, let restoredIdentity) = model.state.directoryState else {
      return XCTFail("Expected cached root presentation")
    }
    XCTAssertEqual(restoredIdentity.sourcePaneContentID, "pane-1")
    XCTAssertEqual(restoredIdentity.contextGeneration, model.state.rootContext?.contextGeneration)
    XCTAssertNotEqual(restoredIdentity.requestID, firstRequest.requestID)
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
    let revalidation = Task { @MainActor in await model.loadRoot() }
    let receivedRevalidationRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: firstRequest.requestID
    )
    let revalidationRequest = try XCTUnwrap(receivedRevalidationRequest)

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["first-cached.txt"])
    XCTAssertEqual(
      model.state.refreshIdentities[firstDirectory.path]?.requestID,
      revalidationRequest.requestID
    )

    await loader.finish(
      revalidationRequest,
      state: loadedState(for: revalidationRequest, childName: "first-fresh.txt")
    )
    let revalidationAccepted = await revalidation.value
    XCTAssertTrue(revalidationAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["first-fresh.txt"])
  }

  func testCollapsedChildListingIsNotRestoredWhenReturningToVisitedRoot() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let sourcesPath = firstDirectory.appendingPathComponent("Sources", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    _ = await initialRootLoad.value

    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Stale.swift")
    )
    _ = await initialChildLoad.value

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    _ = await failedChildRefresh.value
    XCTAssertEqual(model.state.refreshFailures[sourcesPath], .failed(.failedListing))
    model.toggleExpansion("Sources")

    XCTAssertNil(model.state.refreshFailures[sourcesPath])
    XCTAssertNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    _ = await secondRootLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[sourcesPath]))
    XCTAssertNil(model.state.refreshFailures[sourcesPath])

    model.toggleExpansion("Sources")
    let freshChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedFreshChildRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: failedChildRequest.requestID
    )
    let freshChildRequest = try XCTUnwrap(receivedFreshChildRequest)
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[sourcesPath]))

    await loader.finish(
      freshChildRequest,
      state: loadedState(for: freshChildRequest, childName: "Fresh.swift")
    )
    let freshChildAccepted = await freshChildLoad.value
    XCTAssertTrue(freshChildAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[sourcesPath]), ["Fresh.swift"])
  }

  func testHiddenExpandedDescendantIsNotRestoredOrRevalidatedAfterAncestorCollapse()
    async throws
  {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let parentPath = firstDirectory.appendingPathComponent("Parent", isDirectory: true).path
    let childPath = firstDirectory.appendingPathComponent("Parent/Child", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let parentEntry = try FileTreeEntry(
      rootPath: firstDirectory.path,
      absolutePath: parentPath,
      kind: .directory
    )
    let childEntry = try FileTreeEntry(
      rootPath: firstDirectory.path,
      absolutePath: childPath,
      kind: .directory
    )
    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: [parentEntry])
    )
    _ = await initialRootLoad.value

    model.toggleExpansion("Parent")
    let parentLoad = Task { @MainActor in await model.refresh(path: parentPath) }
    let receivedParentRequest = await loader.waitForRequest(directoryPath: parentPath)
    let parentRequest = try XCTUnwrap(receivedParentRequest)
    await loader.finish(
      parentRequest,
      state: loadedState(for: parentRequest, entries: [childEntry])
    )
    _ = await parentLoad.value

    model.toggleExpansion("Parent/Child")
    let childLoad = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedChildRequest = await loader.waitForRequest(directoryPath: childPath)
    let childRequest = try XCTUnwrap(receivedChildRequest)
    await loader.finish(
      childRequest,
      state: loadedState(for: childRequest, childName: "Stale.swift")
    )
    _ = await childLoad.value

    let failedChildRefresh = Task { @MainActor in await model.refresh(path: childPath) }
    let receivedFailedChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: childRequest.requestID
    )
    let failedChildRequest = try XCTUnwrap(receivedFailedChildRequest)
    await loader.finish(
      failedChildRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedChildRequest.identity))
    )
    _ = await failedChildRefresh.value
    model.toggleExpansion("Parent")

    XCTAssertTrue(model.state.expandedEntryIDs.contains("Parent/Child"))
    XCTAssertFalse(model.state.expandedEntryIDs.contains("Parent"))
    XCTAssertNil(model.state.refreshFailures[childPath])
    XCTAssertNil(
      makeFileTreePanelPresentation(
        treeState: model.state,
        searchSnapshot: nil,
        searchWorkIdentities: []
      ).compactFailure
    )

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    _ = await secondRootLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))
    XCTAssertTrue(model.state.expandedEntryIDs.contains("Parent/Child"))
    XCTAssertFalse(model.state.expandedEntryIDs.contains("Parent"))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryStates[childPath]))
    XCTAssertNil(model.state.refreshFailures[childPath])

    let restoredRootRevalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRestoredRootRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: initialRootRequest.requestID
    )
    let restoredRootRequest = try XCTUnwrap(receivedRestoredRootRequest)
    await loader.finish(
      restoredRootRequest,
      state: loadedState(for: restoredRootRequest, entries: [parentEntry])
    )
    let unexpectedHiddenChildRequest = await loader.awaitTaskCompletingWithoutRequest(
      restoredRootRevalidation,
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    ) { loadedState(for: $0, childName: "Unexpected.swift") }
    XCTAssertNil(unexpectedHiddenChildRequest)

    model.toggleExpansion("Parent")
    XCTAssertNil(model.state.directoryStates[parentPath])
    let freshParentLoad = Task { @MainActor in await model.refresh(path: parentPath) }
    let receivedFreshParentRequest = await loader.waitForRequest(
      directoryPath: parentPath,
      excluding: parentRequest.requestID
    )
    let freshParentRequest = try XCTUnwrap(receivedFreshParentRequest)
    await loader.finish(
      freshParentRequest,
      state: loadedState(for: freshParentRequest, entries: [childEntry])
    )
    _ = await freshParentLoad.value
    XCTAssertNil(model.state.directoryStates[childPath])
  }

  func testUnseenRootShowsOnlyItsInitialLoadingState() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "first.txt")
    )
    _ = await firstLoad.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)

    XCTAssertEqual(model.state.rootContext?.rootPath, secondDirectory.path)
    XCTAssertEqual(model.state.directoryState, .loading(try XCTUnwrap(secondRequest.identity)))
    XCTAssertNil(loadedEntryNames(in: model.state.directoryState))
    XCTAssertNil(model.state.directoryStates[firstDirectory.path])

    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "second.txt")
    )
    _ = await secondLoad.value
  }

  func testRootRetargetRejectsLateResultFromThePreviousRoot() async throws {
    let directory = try runtimeTemporaryDirectory()
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: directory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: otherDirectory.path,
          providerGeneration: 2
        )
      )
    )
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(rootPath: otherDirectory.path)
    let secondRequest = try XCTUnwrap(receivedSecondRequest)

    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: "late.txt")
    )
    let firstAccepted = await firstLoad.value
    XCTAssertFalse(firstAccepted)
    XCTAssertEqual(model.state.rootContext?.sourcePaneContentID, "pane-2")
    XCTAssertNotEqual(loadedEntryNames(in: model.state.directoryState), ["late.txt"])

    await loader.finish(
      secondRequest,
      state: loadedState(for: secondRequest, childName: "accepted.txt")
    )
    let secondAccepted = await secondLoad.value
    XCTAssertTrue(secondAccepted)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["accepted.txt"])
    XCTAssertEqual(
      model.state.directoryState.requestIdentity?.contextGeneration,
      model.state.rootContext?.contextGeneration
    )
  }

  func testRootSnapshotRestoresSelectionFiltersAndRefreshFailure() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: firstDirectory.path, loader: loader)

    let firstLoad = Task { @MainActor in await model.loadRoot() }
    let receivedFirstRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let firstRequest = try XCTUnwrap(receivedFirstRequest)
    await loader.finish(
      firstRequest,
      state: loadedState(for: firstRequest, childName: ".selected.txt")
    )
    _ = await firstLoad.value
    model.select(".selected.txt")
    model.toggleDotfiles()
    model.toggleStaticNoise()

    let failedRefresh = Task { @MainActor in await model.refresh(path: firstDirectory.path) }
    let receivedFailedRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: firstRequest.requestID
    )
    let failedRequest = try XCTUnwrap(receivedFailedRequest)
    await loader.finish(
      failedRequest,
      state: .failed(.failedListing, try XCTUnwrap(failedRequest.identity))
    )
    _ = await failedRefresh.value

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: secondDirectory.path)))
    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: firstDirectory.path)))

    XCTAssertEqual(model.state.selectedEntryID, ".selected.txt")
    XCTAssertEqual(
      model.state.filters,
      FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)
    )
    XCTAssertEqual(
      model.state.refreshFailures[firstDirectory.path],
      .failed(.failedListing)
    )
  }

  func testRestoredExpandedDirectoryRevalidatesAfterAcceptedRoot() async throws {
    let firstDirectory = try runtimeTemporaryDirectory()
    let secondDirectory = try runtimeTemporaryDirectory()
    let sourcesPath = firstDirectory.appendingPathComponent("Sources", isDirectory: true).path
    defer {
      try? FileManager.default.removeItem(at: firstDirectory)
      try? FileManager.default.removeItem(at: secondDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: firstDirectory.path,
      localFileTreeLoader: { request in await loader.load(request) }
    )
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    let initialRootLoad = Task { @MainActor in await runtime.reconcileFileTreeRuntimes() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: firstDirectory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    await initialRootLoad.value

    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    model.toggleExpansion("Sources")
    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    let initialChildAccepted = await initialChildLoad.value
    XCTAssertTrue(initialChildAccepted)

    runtime.recordToolCWD(
      localProvider(workingDirectory: secondDirectory.path), for: paneID)
    let receivedSecondRootRequest = await loader.waitForRequest(rootPath: secondDirectory.path)
    let secondRootRequest = try XCTUnwrap(receivedSecondRootRequest)
    await loader.finish(
      secondRootRequest,
      state: loadedState(for: secondRootRequest, childName: "second.txt")
    )
    let secondRootAccepted = await waitUntil {
      loadedEntryNames(in: model.state.directoryState) == ["second.txt"]
    }
    XCTAssertTrue(secondRootAccepted)

    runtime.recordToolCWD(
      localProvider(workingDirectory: firstDirectory.path), for: paneID)
    let receivedRestoredRootRequest = await loader.waitForRequest(
      directoryPath: firstDirectory.path,
      excluding: initialRootRequest.requestID
    )
    let restoredRootRequest = try XCTUnwrap(receivedRestoredRootRequest)

    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]),
      ["Cached.swift"]
    )
    let childRequestBeforeRootAcceptance = await loader.pendingRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    XCTAssertNil(childRequestBeforeRootAcceptance)

    await loader.finish(
      restoredRootRequest,
      state: loadedState(
        for: restoredRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    let receivedChildRevalidationRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let childRevalidationRequest = try XCTUnwrap(receivedChildRevalidationRequest)
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]),
      ["Cached.swift"]
    )

    await loader.finish(
      childRevalidationRequest,
      state: loadedState(for: childRevalidationRequest, childName: "Fresh.swift")
    )
    let childRevalidationAccepted = await waitUntil {
      loadedEntryNames(in: model.state.directoryStates[sourcesPath]) == ["Fresh.swift"]
    }
    XCTAssertTrue(childRevalidationAccepted)
  }

  func testObsoleteExpandedRevalidationStopsBeforeStartingAnotherChild() async throws {
    let directory = try runtimeTemporaryDirectory()
    // Revalidation reads four folders at once, in name order, so the fifth waits for a free slot.
    let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo"]
    let childPaths = names.map { directory.appendingPathComponent($0, isDirectory: true).path }
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootEntries = try childPaths.map {
      try FileTreeEntry(rootPath: directory.path, absolutePath: $0, kind: .directory)
    }
    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(for: initialRootRequest, entries: rootEntries)
    )
    _ = await initialRootLoad.value

    var initialRequestIDs: [String: FileTreeRequestID] = [:]
    for (name, path) in zip(names, childPaths) {
      model.toggleExpansion(FileTreeEntryID(name))
      let initialLoad = Task { @MainActor in await model.refresh(path: path) }
      let received = await loader.waitForRequest(directoryPath: path)
      let initialRequest = try XCTUnwrap(received)
      initialRequestIDs[path] = initialRequest.requestID
      await loader.finish(initialRequest, state: loadedState(for: initialRequest, childName: "\(name).swift"))
      _ = await initialLoad.value
    }

    let obsoleteRevalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRootRevalidationRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRevalidationRequest = try XCTUnwrap(receivedRootRevalidationRequest)
    await loader.finish(
      rootRevalidationRequest,
      state: loadedState(for: rootRevalidationRequest, entries: rootEntries)
    )
    var inFlight: [LocalFileTreeListRequest] = []
    for path in childPaths.prefix(4) {
      let received = await loader.waitForRequest(
        directoryPath: path, excluding: try XCTUnwrap(initialRequestIDs[path]))
      inFlight.append(try XCTUnwrap(received))
    }

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: otherDirectory.path,
          providerGeneration: 2
        )
      )
    )
    for request in inFlight {
      await loader.finish(request, state: loadedState(for: request, childName: "Late.swift"))
    }

    let fifthPath = childPaths[4]
    let unexpectedFifthRequest = await loader.awaitTaskCompletingWithoutRequest(
      obsoleteRevalidation,
      directoryPath: fifthPath,
      excluding: try XCTUnwrap(initialRequestIDs[fifthPath])
    ) { loadedState(for: $0, childName: "Unexpected.swift") }

    XCTAssertNil(unexpectedFifthRequest)
  }

  func testDisplayMetadataUpdateDuringRootRevalidationStillReloadsExpandedDirectory()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    let sourcesPath = directory.appendingPathComponent("Sources", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialRootLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRootRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRootRequest = try XCTUnwrap(receivedInitialRootRequest)
    await loader.finish(
      initialRootRequest,
      state: loadedState(
        for: initialRootRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    _ = await initialRootLoad.value
    model.toggleExpansion("Sources")

    let initialChildLoad = Task { @MainActor in await model.refresh(path: sourcesPath) }
    let receivedInitialChildRequest = await loader.waitForRequest(directoryPath: sourcesPath)
    let initialChildRequest = try XCTUnwrap(receivedInitialChildRequest)
    await loader.finish(
      initialChildRequest,
      state: loadedState(for: initialChildRequest, childName: "Cached.swift")
    )
    _ = await initialChildLoad.value

    let revalidation = Task {
      @MainActor in await model.revalidateRootAndExpandedDirectories()
    }
    let receivedRootRevalidationRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: initialRootRequest.requestID
    )
    let rootRevalidationRequest = try XCTUnwrap(receivedRootRevalidationRequest)
    let displayOnlyTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "updated",
      sourcePaneIndex: 2,
      rootPath: directory.path,
      providerGeneration: 1
    )
    XCTAssertFalse(model.retarget(displayOnlyTarget))

    await loader.finish(
      rootRevalidationRequest,
      state: loadedState(
        for: rootRevalidationRequest,
        childName: "Sources",
        kind: .directory
      )
    )
    let receivedChildRevalidationRequest = await loader.waitForRequest(
      directoryPath: sourcesPath,
      excluding: initialChildRequest.requestID
    )
    let childRevalidationRequest = try XCTUnwrap(receivedChildRevalidationRequest)
    await loader.finish(
      childRevalidationRequest,
      state: loadedState(for: childRevalidationRequest, childName: "Fresh.swift")
    )
    let accepted = await revalidation.value

    XCTAssertTrue(accepted)
    XCTAssertEqual(model.state.rootContext?.sourcePaneTitle, "updated")
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryStates[sourcesPath]), ["Fresh.swift"])
  }

  func testRootSnapshotCacheEvictsLeastRecentlyUsedInactiveRootAndSurvivesClose() async throws {
    let directories = try (0..<9).map { _ in try runtimeTemporaryDirectory() }
    defer {
      for directory in directories {
        try? FileManager.default.removeItem(at: directory)
      }
    }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(
            for: request,
            childName: URL(fileURLWithPath: request.rootPath).lastPathComponent
          ),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )

    for directory in directories {
      XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directory.path)))
      let rootAccepted = await model.loadRoot()
      XCTAssertTrue(rootAccepted)
    }

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[0].path)))
    XCTAssertEqual(model.state.directoryState, .idle)

    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[8].path)))
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryState),
      [directories[8].lastPathComponent]
    )

    model.close()
    XCTAssertTrue(model.retarget(fileTreeTarget(rootPath: directories[8].path)))
    XCTAssertEqual(
      loadedEntryNames(in: model.state.directoryState),
      [directories[8].lastPathComponent]
    )
  }

  func testDirectoryRefreshFallsBackSelectionToNearestExistingAncestorWhenSelectedChildVanishes()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let rootPath = directory.path
    let sourcePath = directory.appendingPathComponent("src", isDirectory: true).path
    let nestedPath = directory.appendingPathComponent("src/nested", isDirectory: true).path
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        let entries: [FileTreeEntry]
        switch request.directoryPath {
        case rootPath:
          entries = [
            try! FileTreeEntry(
              rootPath: request.rootPath, absolutePath: sourcePath, kind: .directory)
          ]
        case sourcePath:
          entries = [
            try! FileTreeEntry(
              rootPath: request.rootPath, absolutePath: nestedPath, kind: .directory)
          ]
        case nestedPath:
          entries = []
        default:
          entries = []
        }
        return LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, entries: entries),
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
    await model.refresh(path: sourcePath)
    await model.refresh(path: nestedPath)
    model.toggleExpansion("src")
    model.toggleExpansion("src/nested")
    model.select("src/nested/App.swift")

    await model.refresh(path: nestedPath)

    XCTAssertEqual(model.state.expandedEntryIDs, ["src", "src/nested"])
    XCTAssertEqual(model.state.selectedEntryID, "src/nested")
  }

  func testRetargetUpdatesSourceDisplayMetadataWithoutResettingRootIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: loadedState(for: request, childName: "README.md"),
          diagnostics: diagnostics(for: request, state: .loaded)
        )
      },
      traceRecorder: nil
    )
    let initialTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "zsh",
      sourcePaneIndex: 1,
      rootPath: directory.path,
      providerGeneration: 7
    )
    XCTAssertTrue(model.retarget(initialTarget))
    await model.loadRoot()
    let generation = try XCTUnwrap(model.state.rootContext?.contextGeneration)

    let displayOnlyTarget = FileTreeRuntimeTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "nvim",
      sourcePaneIndex: 3,
      rootPath: directory.path,
      providerGeneration: 7
    )

    XCTAssertFalse(model.retarget(displayOnlyTarget))
    XCTAssertEqual(model.state.rootContext?.contextGeneration, generation)
    XCTAssertEqual(model.state.rootContext?.sourcePaneTitle, "nvim")
    XCTAssertEqual(model.state.rootContext?.sourcePaneIndex, 3)
    XCTAssertEqual(model.state.rootContext?.rootPath, directory.path)
  }
}

private func fileTreeTarget(rootPath: String) -> FileTreeRuntimeTarget {
  FileTreeRuntimeTarget(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    sourcePaneContentID: "pane-1",
    sourcePaneTitle: nil,
    sourcePaneIndex: nil,
    rootPath: rootPath,
    providerGeneration: 1
  )
}

private func waitUntil(
  _ predicate: @escaping @MainActor () -> Bool
) async -> Bool {
  await fileTreeWaitUntil(predicate)
}
