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
    let unexpectedHiddenChildRequest = await loader.waitForRequest(
      directoryPath: childPath,
      excluding: failedChildRequest.requestID
    )
    if let unexpectedHiddenChildRequest {
      await loader.finish(
        unexpectedHiddenChildRequest,
        state: loadedState(for: unexpectedHiddenChildRequest, childName: "Unexpected.swift")
      )
    }
    _ = await restoredRootRevalidation.value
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

  func testSourcePaneAndGenerationRetargetRejectsLateSameRootResult() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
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
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )
    let secondLoad = Task { @MainActor in await model.loadRoot() }
    let receivedSecondRequest = await loader.waitForRequest(
      directoryPath: directory.path,
      excluding: firstRequest.requestID
    )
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

  func testSameRootSourcePaneRetargetRebindsAcceptedPresentationIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let initialLoad = Task { @MainActor in await model.loadRoot() }
    let receivedInitialRequest = await loader.waitForRequest(rootPath: directory.path)
    let initialRequest = try XCTUnwrap(receivedInitialRequest)
    await loader.finish(
      initialRequest,
      state: loadedState(for: initialRequest, childName: "cached.txt")
    )
    _ = await initialLoad.value

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )

    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["cached.txt"])
    XCTAssertEqual(model.state.directoryState.requestIdentity?.sourcePaneContentID, "pane-2")
    XCTAssertEqual(
      model.state.directoryState.requestIdentity?.contextGeneration,
      model.state.rootContext?.contextGeneration
    )
    XCTAssertNotEqual(
      model.state.directoryState.requestIdentity?.requestID,
      initialRequest.requestID
    )
    XCTAssertTrue(model.state.refreshIdentities.isEmpty)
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

    runtime.recordNvimTerminalContextProvider(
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

    runtime.recordNvimTerminalContextProvider(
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
    let firstChildPath = directory.appendingPathComponent("First", isDirectory: true).path
    let secondChildPath = directory.appendingPathComponent("Second", isDirectory: true).path
    defer { try? FileManager.default.removeItem(at: directory) }
    let loader = SuspendedFileTreeLoader()
    let model = fileTreeRuntimeModel(rootPath: directory.path, loader: loader)

    let rootEntries = try [firstChildPath, secondChildPath].map {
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

    model.toggleExpansion("First")
    model.toggleExpansion("Second")
    let initialFirstLoad = Task { @MainActor in await model.refresh(path: firstChildPath) }
    let receivedInitialFirstRequest = await loader.waitForRequest(directoryPath: firstChildPath)
    let initialFirstRequest = try XCTUnwrap(receivedInitialFirstRequest)
    await loader.finish(
      initialFirstRequest,
      state: loadedState(for: initialFirstRequest, childName: "First.swift")
    )
    _ = await initialFirstLoad.value
    let initialSecondLoad = Task { @MainActor in await model.refresh(path: secondChildPath) }
    let receivedInitialSecondRequest = await loader.waitForRequest(directoryPath: secondChildPath)
    let initialSecondRequest = try XCTUnwrap(receivedInitialSecondRequest)
    await loader.finish(
      initialSecondRequest,
      state: loadedState(for: initialSecondRequest, childName: "Second.swift")
    )
    _ = await initialSecondLoad.value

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
    let receivedFirstRevalidationRequest = await loader.waitForRequest(
      directoryPath: firstChildPath,
      excluding: initialFirstRequest.requestID
    )
    let firstRevalidationRequest = try XCTUnwrap(receivedFirstRevalidationRequest)

    XCTAssertTrue(
      model.retarget(
        FileTreeRuntimeTarget(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          sourcePaneContentID: "pane-2",
          sourcePaneTitle: nil,
          sourcePaneIndex: nil,
          rootPath: directory.path,
          providerGeneration: 2
        )
      )
    )
    await loader.finish(
      firstRevalidationRequest,
      state: loadedState(for: firstRevalidationRequest, childName: "Late.swift")
    )

    let unexpectedSecondRequest = await loader.waitForRequest(
      directoryPath: secondChildPath,
      excluding: initialSecondRequest.requestID
    )
    if let unexpectedSecondRequest {
      await loader.finish(
        unexpectedSecondRequest,
        state: loadedState(for: unexpectedSecondRequest, childName: "Unexpected.swift")
      )
    }
    _ = await obsoleteRevalidation.value

    XCTAssertNil(unexpectedSecondRequest)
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

  func testRootSnapshotCacheEvictsLeastRecentlyUsedInactiveRootAndCloseClearsIt() async throws {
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
    XCTAssertEqual(model.state.directoryState, .idle)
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
