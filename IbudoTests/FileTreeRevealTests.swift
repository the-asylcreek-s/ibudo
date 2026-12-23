import Foundation
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class FileTreeRevealTests: XCTestCase {
  private struct Case {
    let name: String
    let path: String
    var expanded: Set<FileTreeEntryID> = ["other"]
    var selected: FileTreeEntryID = "other"
    var revealed: FileTreeEntryID?
    var dotfiles = false
    var noise = false
    var created: String?
    var found = true
  }

  func testRevealOpensTheWayToTheFolder() async throws {
    let cases = [
      Case(
        name: "nested, another folder stays open", path: "/repo/src/deep",
        expanded: ["other", "src", "src/deep"], selected: "src/deep", revealed: "src/deep"),
      Case(
        name: "already open", path: "/repo/other",
        expanded: ["other"], selected: "other", revealed: "other"),
      Case(
        name: "dot folder", path: "/repo/.config/app",
        expanded: ["other", ".config", ".config/app"], selected: ".config/app",
        revealed: ".config/app", dotfiles: true),
      Case(
        name: "noise folder", path: "/repo/node_modules/pkg",
        expanded: ["other", "node_modules", "node_modules/pkg"], selected: "node_modules/pkg",
        revealed: "node_modules/pkg", noise: true),
      Case(name: "symlink row", path: "/repo/link", selected: "link", revealed: "link"),
      Case(name: "below a symlink", path: "/repo/link/.hidden", selected: "link", revealed: "link"),
      Case(
        name: "created after the listing", path: "/repo/fresh",
        expanded: ["other", "fresh"], selected: "fresh", revealed: "fresh", created: "/repo/fresh"),
      Case(
        name: "missing stops at the deepest row", path: "/repo/src/gone/further",
        expanded: ["other", "src"], selected: "src", revealed: "src"),
      Case(name: "the root itself", path: "/repo"),
      Case(name: "outside the root", path: "/repository/src", found: false),
    ]
    for expected in cases {
      let disk = RevealDisk()
      let memory = FileTreePresentationRetention()
      let model = revealModel(disk, memory: memory)
      await model.loadRoot()
      model.toggleExpansion("other")
      await model.loadOpenedDirectory(path: "/repo/other")
      model.select("other")
      // The root is already listed, so only a second read can find this.
      if let created = expected.created { await disk.create(created) }

      let found = await model.reveal(expected.path)

      XCTAssertEqual(found, expected.found, expected.name)
      XCTAssertEqual(model.state.expandedEntryIDs, expected.expanded, expected.name)
      XCTAssertEqual(model.state.selectedEntryID, expected.selected, expected.name)
      XCTAssertEqual(model.state.filters.showHiddenDotfiles, expected.dotfiles, expected.name)
      XCTAssertEqual(model.state.filters.showStaticNoise, expected.noise, expected.name)
      XCTAssertEqual(model.revealRequest != nil, expected.found, expected.name)
      XCTAssertEqual(model.revealRequest?.entryID, expected.revealed, expected.name)
      let rows = FileTreePanelModel(state: model.state).visibleRows.map(\.id)
      XCTAssertTrue(rows.contains(expected.selected), expected.name)

      // A panel reopened from the memory shows the reveal.
      let reopened = revealModel(disk, memory: memory)
      XCTAssertEqual(reopened.state.expandedEntryIDs, expected.expanded, expected.name)
      XCTAssertEqual(reopened.state.selectedEntryID, expected.selected, expected.name)
    }
  }

  func testRevealReadsTheRootAndOpenFoldersItInterrupts() async {
    let disk = RevealDisk()
    let model = revealModel(disk)
    // An open folder and no listing yet, as while a tree is first read.
    model.toggleExpansion("other")
    await disk.hold("/repo")
    let interrupted = Task { await model.revalidateRootAndExpandedDirectories() }
    let held = await disk.waitUntilHeld()
    XCTAssertTrue(held)

    let found = await model.reveal("/repo/src")
    await disk.release()
    _ = await interrupted.value

    XCTAssertTrue(found)
    XCTAssertEqual(model.state.selectedEntryID, "src")
    XCTAssertTrue(
      FileTreePanelModel(state: model.state).visibleRows.map(\.id).contains("other/file.txt"))
  }

  func testRevealStopsWhenTheTreeMovesMidRead() async throws {
    let disk = RevealDisk()
    let model = revealModel(disk)
    await model.loadRoot()
    await disk.hold("/repo/src")
    let reveal = Task { await model.reveal("/repo/src/deep") }
    let held = await disk.waitUntilHeld()
    XCTAssertTrue(held)

    model.retarget(revealTarget("/elsewhere"))
    await disk.release()
    let found = await reveal.value

    XCTAssertTrue(found)
    XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)
    XCTAssertNil(model.state.selectedEntryID)
    XCTAssertNil(model.revealRequest)
  }

  func testAnEarlierRevealStopsMidReadForALaterOne() async throws {
    let disk = RevealDisk()
    let model = revealModel(disk)
    await model.loadRoot()
    await disk.hold("/repo/src")
    var isLatest = true
    let earlier = Task { await model.reveal("/repo/src/deep", isLatest: { isLatest }) }
    let held = await disk.waitUntilHeld()
    XCTAssertTrue(held)

    isLatest = false
    _ = await model.reveal("/repo/other")
    await disk.release()
    _ = await earlier.value

    XCTAssertEqual(model.state.selectedEntryID, "other")
    XCTAssertEqual(model.revealRequest?.entryID, "other")
  }

  func testOnlyANewerRevealClearsTheSearch() {
    let start = ContinuousClock.now
    var state = FileTreePanelViewState(searchQuery: "read")
    let request = FileTreeRevealRequest(entryID: "src", requestedAt: start)

    state.handleReveal(request)
    XCTAssertEqual(state.searchQuery, "")
    XCTAssertEqual(state.pendingReveal, request)

    state.searchQuery = "again"
    state.pendingReveal = nil
    state.handleReveal(request)
    state.handleReveal(.init(entryID: "old", requestedAt: start - .seconds(1)))
    XCTAssertEqual(state.searchQuery, "again")
    XCTAssertNil(state.pendingReveal)

    state.handleReveal(.init(entryID: nil, requestedAt: start + .seconds(1)))
    XCTAssertEqual(state.searchQuery, "")
    XCTAssertNotNil(state.pendingReveal)
  }

  private func revealModel(
    _ disk: RevealDisk, memory: FileTreePresentationRetention = FileTreePresentationRetention()
  ) -> FileTreeRuntimeModel {
    let model = FileTreeRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      loader: { await disk.load($0) }, traceRecorder: nil, presentationRetention: memory)
    model.retarget(revealTarget("/repo"))
    return model
  }

  private func revealTarget(_ rootPath: String) -> FileTreeRuntimeTarget {
    FileTreeRuntimeTarget(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      rootPath: rootPath)
  }
}

/// Lists like the real loaders: a filtered entry is not in the listing at all.
private actor RevealDisk {
  private var entries: [String: FileTreeEntryKind] = [
    "/repo/.config": .directory, "/repo/.config/app": .directory,
    "/repo/link": .symlink, "/repo/node_modules": .directory,
    "/repo/node_modules/pkg": .directory, "/repo/other": .directory,
    "/repo/other/file.txt": .file, "/repo/src": .directory, "/repo/src/deep": .directory,
  ]
  private var heldPath: String?
  private var held: CheckedContinuation<Void, Never>?

  func create(_ path: String) { entries[path] = .directory }

  /// The next read of `path` waits for `release`.
  func hold(_ path: String) { heldPath = path }

  func waitUntilHeld() async -> Bool {
    for _ in 0..<500 where held == nil { try? await Task.sleep(for: .milliseconds(2)) }
    return held != nil
  }

  func release() {
    held?.resume()
    held = nil
  }

  func load(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    if request.directoryPath == heldPath {
      heldPath = nil
      await withCheckedContinuation { held = $0 }
    }
    let children = entries.filter {
      ($0.key as NSString).deletingLastPathComponent == request.directoryPath
    }
    let rows = children.compactMap {
      try? FileTreeEntry(rootPath: request.rootPath, absolutePath: $0.key, kind: $0.value)
    }
    let listing = FileTreePolicy.prepareListing(entries: rows, filters: request.filters)
    return LocalFileTreeListResult(
      identity: request.identity,
      state: request.identity.map { .loaded(listing, $0) } ?? .unavailable(.invalidPath),
      diagnostics: LocalFileTreeDiagnostics(
        request: request, returnedRowCount: listing.entries.count,
        totalEntryCount: listing.totalEntryCount, rowLimit: listing.rowLimit, isLimited: false,
        resultState: .loaded, executedOnMainThread: false))
  }
}
