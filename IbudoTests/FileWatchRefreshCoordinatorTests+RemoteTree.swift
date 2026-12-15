import Foundation
import IbudoCommands
@testable import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileWatchRefreshCoordinatorTests {
  func testRemoteTreeRootStartsOnlyTheRemoteWatch() async throws {
    let harness = FileWatchCoordinatorHarness(watchesRemoteTrees: true)
    let panel = try fileTreePanel(rootPath: "/srv/app", isRemote: true)

    await harness.watchFilesPanel(panel)

    let remote = await harness.remoteWatcher.startedScopes()
    let local = await harness.watcher.startedScopes()
    XCTAssertEqual(remote.count, 1)
    XCTAssertEqual(local, [], "a remote folder is not on this Mac's disk")
    harness.coordinator.stop()
  }

  func testRemoteTreeRootIsNotWatchedWhereNoSSHHostFollowsIt() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/srv/app", isRemote: true)

    await harness.watchFilesPanel(panel)

    let local = await harness.watcher.startedScopes()
    XCTAssertEqual(local, [])
    harness.coordinator.stop()
  }

  func testRemoteWatchEventsRefreshTheTreeLikeLocalOnes() async throws {
    let harness = FileWatchCoordinatorHarness(watchesRemoteTrees: true)
    let panel = try fileTreePanel(rootPath: "/srv/app", isRemote: true)
    _ = harness.reconcileOnRequest(context: { actionContext(activePanelMode: .files) }, panel: { panel })
    await harness.watchFilesPanel(panel)
    let started = await harness.remoteWatcher.startedScopes()
    let scope = try XCTUnwrap(started.first)
    let treeRefreshes = { await harness.events.values().filter { $0.hasPrefix("tree:") }.count }
    let before = await treeRefreshes()

    try await harness.remoteWatcher.emit(.directoryChanges, changedPaths: ["/srv/app"], scope: scope)

    _ = await harness.waitUntil { await treeRefreshes() > before }
    let after = await treeRefreshes()
    XCTAssertGreaterThan(after, before)
    harness.coordinator.stop()
  }
}

/// The whole path from the helper's answer to the rows on screen, with nothing pressed in between.
@MainActor
final class RemoteTreeFollowTests: XCTestCase {
  func testAFollowedChangeReloadsTheVisibleRowsWithoutAnyInput() async throws {
    let listing = MutableFileWatchTestState(["one"])
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      loader: { _ in fatalError("No local load expected") }, traceRecorder: nil)
    model.remoteLoader = { target, request in
      await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
        .list(await listing.value.map { .init(name: $0, kind: .file, size: 1) })
      }
    }
    model.retarget(Self.target())
    let loaded = await model.loadRoot()
    XCTAssertTrue(loaded)
    XCTAssertEqual(FileTreePanelModel(state: model.state).visibleRows.map(\.entry.name), ["one"])

    // The helper's first answer is the baseline; the second comes when the folder changes.
    let helper = FollowedFolder()
    let source = SSHFilesWatchSource(changePacing: .zero) { _, after in try await helper.poll(after: after) }
    let coordinator = FileWatchRefreshCoordinator(
      startWatching: { _ in fatalError("A remote folder is not watched on this Mac") },
      startRemoteWatching: { scope in await LocalFileWatchService(source: source).startWatching(scope) },
      throttle: .milliseconds(1),
      treeRefresh: { _, path in await model.refreshForFileWatch(path: path) },
      previewRefresh: { _ in true },
      invalidateTreeListings: { _, event in model.invalidateDirectoryListings(for: event) })
    defer { coordinator.stop() }
    let context = actionContext(activePanelMode: .files, workspaceID: "workspace", workspaceTabID: "tab")
    await coordinator.reconcile(
      context: context, fileTreePanelStateProvider: { model.state }, previewCandidate: { _ in nil })

    listing.value = ["one", "two"]
    await helper.change()
    var names: [String] = []
    for _ in 0..<2000 where names != ["one", "two"] {
      try await Task.sleep(for: .milliseconds(2))
      names = FileTreePanelModel(state: model.state).visibleRows.map(\.entry.name)
    }
    XCTAssertEqual(names, ["one", "two"])
  }

  private static func target() -> FileTreeRuntimeTarget {
    FileTreeRuntimeTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "source",
      sourcePaneTitle: "SSH", sourcePaneIndex: 1, rootPath: "/srv/app",
      remoteContext: TerminalContextTarget(
        locality: .remote, paneContentID: "source", cwdSource: .sshRemote, path: "/srv/app",
        remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
        remoteCapabilitySessionID: "session", remoteSession: nil, remoteTool: nil,
        registrationGeneration: nil, localToolInstanceID: nil),
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.invalid"))
  }
}

/// A helper's long poll of one folder: it answers the baseline, then holds until a change is released.
private actor FollowedFolder {
  private var released = false

  func change() { released = true }

  func poll(after: UInt64) async throws -> SSHFileWatchChanges {
    if after == 0 { return SSHFileWatchChanges(after: 1) }
    while !released {
      try await Task.sleep(for: .milliseconds(2))
    }
    released = false
    return SSHFileWatchChanges(after: after + 1, changed: true, directories: ["."])
  }
}
