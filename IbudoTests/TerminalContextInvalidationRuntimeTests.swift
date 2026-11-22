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
final class TerminalContextInvalidationRuntimeTests: XCTestCase {
  func testGitUsesLatestTitleWhenPresentationChangesDuringResolution() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let started = expectation(description: "repository resolution started")
    let gate = ContextResolutionGate()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { _, _ in
        await gate.resolve(started: { started.fulfill() })
      })
    await fulfillment(of: [started], timeout: 5)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    runtime.workspaceTabStore.recordTerminalProgramTitle("Latest title", for: paneID)
    await runtime.reconcileGitFocusedRepoRuntime()
    await gate.finish(.resolved(
      root: canonicalPath(repo), originalPath: repo.path, pathKind: .repositoryRoot))
    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.sourcePaneTitle == "Latest title"
    }
    XCTAssertTrue(resolved)
  }

  func testGitKeepsActionsAndExpandedDiffAcrossProviderMetadataUpdates() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let root = canonicalPath(repo)
    let refresher = RecordingGitRefreshService(snapshots: [
      snapshot(repoRoot: root, files: [
        GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
      ])
    ])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: root, originalPath: path, pathKind: .repositoryRoot)
      },
      gitRepositoryRefresh: { request in await refresher.refresh(request) })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    var provider = localProvider(workingDirectory: repo.path)
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    await runtime.reconcileGitFocusedRepoRuntime()
    let before = try resolvedContext(in: runtime)
    let capturedAction = runtime.currentActionContext()
    let model = try focusedGitModel(in: runtime)
    let sidebar = GitSidebarDiffState()
    let diff = DiffFile(
      fileID: "README.md", displayPath: "README.md", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false,
      isGenerated: false, sizeClass: .renderable, sizeReasons: [], hunks: [], fallback: nil)
    let diffs = GitSidebarDiffProvider(
      statistics: { _, _ in [:] }, file: { _, _, _ in diff })
    await sidebar.reload(context: before, provider: diffs)
    sidebar.toggle("README.md", fileCount: 1, provider: diffs)
    let loaded = await waitUntilGitContext { sidebar.files["README.md"] != nil }
    XCTAssertTrue(loaded)
    let snapshotGeneration = runtime.terminalContextProviderSnapshot().generation(for: paneID)

    provider.currentFilePath = repo.appendingPathComponent("README.md").path
    provider.bufferFilePaths = [provider.currentFilePath!]
    provider.supportedOpenModes = [.verticalSplit]
    provider.toolContext = .init(providerKind: .nvimPlugin, displayName: "Renamed editor")
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    runtime.workspaceTabStore.recordTerminalProgramTitle("Renamed terminal", for: paneID)
    XCTAssertGreaterThan(
      runtime.terminalContextProviderSnapshot().generation(for: paneID), snapshotGeneration)
    XCTAssertNotNil(runtime.currentActionContext().repo)
    XCTAssertTrue(runtime.gitFocusedRepoRuntimeStore.actionContext(capturedAction, matches: model))
    await runtime.reconcileGitFocusedRepoRuntime()

    let after = try resolvedContext(in: runtime)
    XCTAssertEqual(after.contextGeneration, before.contextGeneration)
    XCTAssertEqual(after.requestID, before.requestID)
    XCTAssertEqual(after.sourcePaneTitle, "Renamed terminal")
    XCTAssertFalse(model.isRetargeting)
    await sidebar.reload(context: after, provider: diffs)
    XCTAssertEqual(sidebar.expanded, ["README.md"])
    XCTAssertNotNil(sidebar.files["README.md"])

    provider.instanceID = "replacement-editor"
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    XCTAssertNil(runtime.currentActionContext().repo)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertGreaterThan(try resolvedContext(in: runtime).contextGeneration, before.contextGeneration)
    XCTAssertFalse(runtime.gitFocusedRepoRuntimeStore.actionContext(capturedAction, matches: model))
  }

  func testFilesKeepsListingAndSelectionAcrossProviderMetadataButRetargetsForCWD() async throws {
    let directory = try runtimeTemporaryDirectory()
    let other = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: other)
    }
    let loader = RecordingFileTreeLoader()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }, defaultTerminalCWD: directory.path,
      localFileTreeLoader: { request in await loader.load(request) })
    let tabID = runtime.workspaceTabStore.selectedTabID
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    var provider = localProvider(workingDirectory: directory.path)
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    _ = runtime.workspaceTabStore.showSidebarMode(.files, for: tabID)
    await runtime.reconcileFileTreeRuntimes()
    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState,
      let entry = listing.entries.first
    else { return XCTFail("Expected a loaded file listing") }
    model.select(entry.id)
    let before = model.state.rootContext
    let requests = await loader.rootPaths()

    provider.currentFilePath = directory.appendingPathComponent("root.txt").path
    provider.bufferFilePaths = [provider.currentFilePath!]
    provider.toolContext = .init(providerKind: .nvimPlugin, displayName: "Updated editor")
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    runtime.workspaceTabStore.recordTerminalProgramTitle("Updated terminal", for: paneID)
    await runtime.reconcileFileTreeRuntimes()

    XCTAssertEqual(model.state.rootContext?.contextGeneration, before?.contextGeneration)
    XCTAssertEqual(model.state.rootContext?.sourcePaneTitle, "Updated terminal")
    XCTAssertEqual(model.state.selectedEntryID, entry.id)
    let afterRequests = await loader.rootPaths()
    XCTAssertEqual(afterRequests, requests)
    XCTAssertEqual(loadedEntryNames(in: model.state.directoryState), ["root.txt"])

    provider.workingDirectory = other.path
    runtime.recordNvimTerminalContextProvider(provider, for: paneID)
    await runtime.reconcileFileTreeRuntimes()
    XCTAssertEqual(model.state.rootContext?.rootPath, other.path)
    XCTAssertNotEqual(model.state.rootContext?.contextGeneration, before?.contextGeneration)
    XCTAssertNil(model.state.selectedEntryID)
  }
}

private actor ContextResolutionGate {
  private var pending: CheckedContinuation<GitRepositoryResolution, Never>?

  func resolve(started: @Sendable () -> Void) async -> GitRepositoryResolution {
    await withCheckedContinuation { continuation in
      pending = continuation
      started()
    }
  }

  func finish(_ result: GitRepositoryResolution) {
    pending?.resume(returning: result)
    pending = nil
  }
}
