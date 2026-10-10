import AppKit
@testable import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class UploadPickerModelTests: XCTestCase {
  private let pane = PaneContentID("upload-session")
  private func entry(_ path: String, directory: Bool = false) -> UploadPickerEntry {
    UploadPickerEntry(
      path: path, name: (path as NSString).lastPathComponent, isDirectory: directory, size: 12)
  }
  private func model(
    listLocal: @escaping @Sendable (String) async throws -> [UploadPickerEntry] = { _ in [] },
    listRemote: @escaping @MainActor (String) async throws -> [UploadPickerEntry] = { _ in [] },
    home: @escaping @MainActor (PaneContentID) async throws -> String = { _ in "/remote" },
    transfer:
      @escaping @MainActor (
        UploadPickerEntry, String, UUID, SSHFileUploadCollisionPolicy,
        @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
      ) async throws -> SSHFileUploadResult = { file, destination, _, _, _, _ in
        SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
          bytes: file.size)
      }
  ) -> UploadPickerModel {
    UploadPickerModel(
      originWindowID: "window", listLocal: listLocal, selectSession: home,
      listRemote: listRemote, transfer: transfer)
  }
  private func ready(_ model: UploadPickerModel) async {
    model.chooseSession(pane)
    for _ in 0..<100 where model.remoteChildren["/remote"] == nil { await Task.yield() }
  }
  private func finish(_ model: UploadPickerModel) async {
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertFalse(model.running)
  }
  func testUploadMoreClearsBatchAndKeepsBrowsingStateWithFreshIdentities() async throws {
    let model = model()
    await ready(model)
    model.localRoot = "/local"
    model.localExpanded = ["/local/folder"]
    model.remoteExpanded = ["/remote/folder"]
    model.collisionPolicy = .replace
    model.localFilters.showHiddenDotfiles = true
    model.remoteFilters.showStaticNoise = true
    model.selected = ["/a": entry("/a")]
    model.upload()
    await finish(model)
    let oldBatch = model.batchID
    let oldResult = try XCTUnwrap(model.results.first)
    model.revealedAttemptID = oldResult.attemptID
    await model.uploadMore()
    XCTAssertNotEqual(model.batchID, oldBatch)
    XCTAssertEqual(model.sessionID, pane)
    XCTAssertEqual(model.localRoot, "/local")
    XCTAssertEqual(model.localExpanded, ["/local/folder"])
    XCTAssertEqual(model.remoteRoot, "/remote")
    XCTAssertEqual(model.destination, "/remote")
    XCTAssertEqual(model.remoteExpanded, ["/remote/folder"])
    XCTAssertEqual(model.collisionPolicy, .replace)
    XCTAssertEqual(model.localFilters, FileTreeFilters(showHiddenDotfiles: true))
    XCTAssertEqual(model.remoteFilters, FileTreeFilters(showStaticNoise: true))
    XCTAssertTrue(model.selected.isEmpty)
    XCTAssertTrue(model.results.isEmpty)
    XCTAssertNil(model.revealedAttemptID)
    XCTAssertEqual(model.currentName, "")
    XCTAssertEqual(model.transferred, 0)
    XCTAssertEqual(model.batchCount, 0)
    XCTAssertEqual(model.completedCount, 0)
    XCTAssertEqual(model.batchBytes, 0)
    XCTAssertFalse(model.canUpload)
    model.selected = ["/a": entry("/a")]
    XCTAssertTrue(model.canUpload)
    model.upload()
    await finish(model)
    let newResult = try XCTUnwrap(model.results.first)
    XCTAssertNotEqual(oldResult.id, newResult.id)
    XCTAssertNotEqual(oldResult.attemptID, newResult.attemptID)
  }

  func testIndependentFiltersApplyBothPoliciesToFilesAndFolders() {
    let model = model()
    let names = ["source.swift", ".env", ".git", ".DS_Store", "node_modules", "dist", "vendor"]
    let entries = names.map { entry("/folder/" + $0, directory: [".git", "node_modules", "dist", "vendor"].contains($0)) }
    model.localChildren["/folder"] = entries
    model.remoteChildren["/folder"] = entries
    for (dot, noise, expected) in [
      (false, false, ["source.swift"]),
      (true, false, ["source.swift", ".env"]),
      (false, true, ["source.swift", "node_modules", "dist", "vendor"]),
      (true, true, names),
    ] {
      model.localFilters = FileTreeFilters(showHiddenDotfiles: dot, showStaticNoise: noise)
      XCTAssertEqual(model.visibleLocalEntries("/folder").map(\.name), expected)
      XCTAssertEqual(model.visibleRemoteEntries("/folder").map(\.name), ["source.swift"])
    }
    model.remoteFilters = FileTreeFilters(showHiddenDotfiles: true)
    XCTAssertEqual(model.visibleRemoteEntries("/folder").map(\.name), ["source.swift", ".env"])
    XCTAssertEqual(model.visibleLocalEntries("/folder").map(\.name), names)
  }

  func testFilteredRecursiveShiftRangeExcludesHiddenRowsAndRetainsExplicitSelections() {
    let model = model()
    let first = entry("/local/a")
    let hidden = entry("/local/.env")
    let noise = entry("/local/node_modules", directory: true)
    let folder = entry("/local/src", directory: true)
    let nested = entry("/local/src/b")
    let last = entry("/local/z")
    model.localChildren["/local"] = [first, hidden, noise, folder, last]
    model.localChildren[noise.path] = [entry(noise.path + "/package.js")]
    model.localChildren[folder.path] = [entry(folder.path + "/.secret"), nested]
    model.localExpanded = [noise.path, folder.path]
    model.localFilters.showHiddenDotfiles = true
    model.select(hidden, visible: model.flattenedLocal("/local"), command: true, shift: false)
    model.localFilters.showHiddenDotfiles = false
    let visible = model.flattenedLocal("/local")
    XCTAssertEqual(visible.map(\.path), [first.path, folder.path, nested.path, last.path])
    model.select(first, visible: visible, command: false, shift: false)
    model.select(last, visible: visible, command: false, shift: true)
    XCTAssertEqual(Set(model.selected.keys), [first.path, hidden.path, nested.path, last.path])
    XCTAssertEqual(model.selectedBytes, 48)
  }

  func testResetRefreshFailureRemovesStaleRowsAndAllowsRetry() async {
    let listings = DeferredLocalListings()
    let model = model(listLocal: { _ in try await listings.next() })
    await ready(model)
    model.localRoot = "/local"
    model.localChildren["/local"] = [entry("/local/old")]
    model.selected = ["/a": entry("/a")]
    model.upload()
    await finish(model)
    let reset = Task { await model.uploadMore() }
    while await listings.count < 1 { await Task.yield() }
    XCTAssertTrue(model.resetting)
    XCTAssertFalse(model.canUpload)
    XCTAssertEqual(model.localChildren["/local"]?.map(\.name), ["old"])
    await listings.fail(0)
    await reset.value
    XCTAssertFalse(model.resetting)
    XCTAssertNil(model.localChildren["/local"])
    XCTAssertNotNil(model.localErrors["/local"])
    model.loadLocal("/local")
    while await listings.count < 2 { await Task.yield() }
    await listings.succeed(1, entries: [entry("/local/new")])
    for _ in 0..<100 where model.localChildren["/local"] == nil { await Task.yield() }
    XCTAssertEqual(model.localChildren["/local"]?.map(\.name), ["new"])
    XCTAssertNil(model.localErrors["/local"])
  }

  func testUploadMoreAndSessionChangeCannotRetargetRunningBatch() async {
    var completion: CheckedContinuation<Void, Never>?
    let model = model(transfer: { file, destination, _, _, _, _ in
      await withCheckedContinuation { completion = $0 }
      return SSHFileUploadResult(
        outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
        bytes: file.size)
    })
    await ready(model)
    model.selected = ["/a": entry("/a")]
    let batch = model.batchID
    model.upload()
    for _ in 0..<100 where completion == nil { await Task.yield() }
    await model.uploadMore()
    model.chooseSession(PaneContentID("other"))
    XCTAssertTrue(model.running)
    XCTAssertEqual(model.batchID, batch)
    XCTAssertEqual(model.sessionID, pane)
    XCTAssertFalse(model.selected.isEmpty)
    completion?.resume()
    await finish(model)
    await model.uploadMore()
    model.chooseSession(PaneContentID("other"))
    XCTAssertEqual(model.sessionID, PaneContentID("other"))
  }

  func testInitialDestinationUsesRepresentedRemoteFolder() async {
    let model = model()
    model.chooseSession(pane, initialDestination: "/remote/project")
    for _ in 0..<100 where model.remoteChildren["/remote/project"] == nil { await Task.yield() }
    XCTAssertEqual(model.remoteRoot, "/remote/project")
    XCTAssertEqual(model.destination, "/remote/project")
    XCTAssertNotNil(model.remoteChildren["/remote/project"])
  }

  func testSelectionAcrossFoldersWithCommandAndShiftExcludesDirectories() {
    let model = model()
    let a = entry("/one/a")
    let b = entry("/one/b")
    let folder = entry("/one/folder", directory: true)
    let c = entry("/two/c")
    model.select(a, visible: [a, folder, b], command: false, shift: false)
    model.select(b, visible: [a, folder, b], command: false, shift: true)
    model.select(c, visible: [c], command: false, shift: false)
    XCTAssertEqual(Set(model.selected.keys), Set([a.path, b.path, c.path]))
    model.select(a, visible: [a, b], command: true, shift: false)
    XCTAssertEqual(model.selected.count, 2)
    model.select(folder, visible: [folder], command: false, shift: false)
    XCTAssertEqual(model.selected.count, 2)
    XCTAssertEqual(model.selectedBytes, 24)
  }
  func testRowEventModifiersDriveCommandAndShiftSelection() throws {
    let model = model()
    let a = entry("/folder/a")
    let b = entry("/folder/b")
    let c = entry("/folder/c")
    let rows = [a, b, c]
    func event(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .leftMouseUp, location: .zero,
          modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 0))
    }
    model.select(a, visible: rows, event: try event([]))
    model.select(c, visible: rows, event: try event(.command))
    XCTAssertEqual(Set(model.selected.keys), Set([a.path, c.path]))
    model.select(b, visible: rows, event: try event(.shift))
    XCTAssertEqual(Set(model.selected.keys), Set([a.path, b.path, c.path]))
    model.select(b, visible: rows, event: nil)
    XCTAssertEqual(Set(model.selected.keys), Set([b.path]))
  }

  func testBatchContinuesFailureAndRetryUsesStableIdentityFreshAttempt() async {
    var fail = true
    var destinations: [String] = []
    var observations: [UploadPickerObservation] = []
    let model = model(transfer: { file, destination, _, policy, progress, finalizing in
      destinations.append(destination)
      XCTAssertEqual(policy, .keepBoth)
      await progress(6)
      await finalizing()
      if file.name == "a" && fail { throw SSHFileUploadError.remote("Permission denied") }
      return SSHFileUploadResult(
        outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
        bytes: file.size)
    })
    model.observation = { observations.append($0) }
    await ready(model)
    model.selected = ["/a": entry("/a"), "/b": entry("/b")]
    XCTAssertTrue(model.canUpload)
    model.upload()
    await finish(model)
    XCTAssertEqual(model.results.count, 2)
    XCTAssertEqual(model.results.compactMap { $0.result?.path }, ["/remote/b"])
    let first = model.results.first { $0.source.name == "a" }!
    fail = false
    model.destination = "/changed"
    model.collisionPolicy = .replace
    model.retryFailed()
    await finish(model)
    let retry = model.results.first { $0.source.name == "a" }!
    XCTAssertEqual(first.id, retry.id)
    XCTAssertNotEqual(first.attemptID, retry.attemptID)
    XCTAssertEqual(Set(destinations), ["/remote"])
    XCTAssertEqual(Set(observations.map(\.batchID)).count, 1)
    XCTAssertTrue(observations.contains { $0.expectedBytes == 12 && $0.bytesTransferred == 6 })
    XCTAssertTrue(observations.contains { $0.phase == .finalizing && $0.bytesTransferred == 12 })
  }
  func testUnconfirmedStopsRemainingFilesAndCannotRetry() async {
    var calls = 0
    let model = model(transfer: { _, _, _, _, _, _ in
      calls += 1
      throw SSHFileUploadError.unconfirmed
    })
    await ready(model)
    model.selected = ["/a": entry("/a"), "/b": entry("/b")]
    model.upload()
    await finish(model)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(model.results.map(\.error), [.unconfirmed, .cancelled])
    XCTAssertTrue(model.retryable.isEmpty)
    for error in [SSHFileUploadError.sourceUnavailable, .sourceChanged, .sourceNotRegular] {
      let failure = UploadPickerResult(
        id: UUID(), source: entry("/source"), attemptID: UUID(), result: nil, error: error)
      XCTAssertFalse(failure.canRetry)
      XCTAssertTrue(error.uploadPickerMessage.contains("Reopen the picker"))
    }
  }
  func testLateSessionResponseCannotReplaceNewSessionDestination() async {
    var old: CheckedContinuation<String, Never>?
    let oldPane = PaneContentID("old")
    let model = model(home: { pane in
      if pane == oldPane { return await withCheckedContinuation { old = $0 } }
      return "/remote"
    })
    model.chooseSession(oldPane)
    for _ in 0..<100 where old == nil { await Task.yield() }
    model.chooseSession(pane)
    for _ in 0..<100 where model.destination != "/remote" { await Task.yield() }
    old?.resume(returning: "/old")
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.destination, "/remote")
    XCTAssertNil(model.remoteChildren["/old"])
  }
  func testCompletedResultRemainsAccessibleWhileNextFileUploads() async throws {
    let model = model(transfer: { file, destination, _, _, _, _ in
      if file.name == "second" { try await Task.sleep(for: .seconds(30)) }
      return SSHFileUploadResult(
        outcome: .uploaded, basename: file.name,
        path: destination + "/" + file.name, bytes: file.size)
    })
    await ready(model)
    model.selected = ["/first": entry("/first"), "/second": entry("/second")]
    model.upload()
    for _ in 0..<100 where model.results.isEmpty { await Task.yield() }
    XCTAssertTrue(model.running)
    XCTAssertEqual(model.results.map(\.source.name), ["first"])
    XCTAssertEqual(model.results.first?.result?.outcome, .uploaded)
    await model.shutdown()
  }

  func testMixedBatchRefreshesUploadedDestinationOnceWithoutChangingSelection() async {
    var listed: [String] = []
    var uploaded = false
    let remoteFile = entry("/remote/a")
    let model = model(
      listRemote: { path in
        listed.append(path)
        return uploaded ? [remoteFile] : []
      },
      transfer: { file, destination, _, _, _, _ in
        if file.name == "b" { throw SSHFileUploadError.remote("Permission denied") }
        uploaded = true
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
          bytes: file.size)
      })
    await ready(model)
    model.selected = ["/a": entry("/a"), "/b": entry("/b")]
    model.upload()
    model.destination = "/elsewhere"
    await finish(model)
    for _ in 0..<100 where model.remoteChildren["/remote"]?.isEmpty != false { await Task.yield() }
    XCTAssertEqual(listed, ["/remote", "/remote"])
    XCTAssertEqual(model.remoteChildren["/remote"]?.map(\.path), [remoteFile.path])
    XCTAssertEqual(model.remoteChildren["/remote"]?.first?.isDirectory, false)
    XCTAssertEqual(model.destination, "/elsewhere")
    XCTAssertEqual(model.remoteRoot, "/remote")
    XCTAssertEqual(model.results.filter { $0.error != nil }.count, 1)
  }

  func testSkippedAndFailedBatchDoesNotRefresh() async {
    var listed = 0
    let model = model(
      listRemote: { _ in
        listed += 1
        return []
      },
      transfer: { file, destination, _, _, _, _ in
        if file.name == "b" { throw SSHFileUploadError.remote("Permission denied") }
        return SSHFileUploadResult(
          outcome: .skipped, basename: file.name, path: destination + "/" + file.name, bytes: 0)
      })
    await ready(model)
    model.selected = ["/a": entry("/a"), "/b": entry("/b")]
    model.upload()
    await finish(model)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(listed, 1)
  }

  func testRefreshResponseCannotPopulateChangedSession() async {
    var refresh: CheckedContinuation<[UploadPickerEntry], Error>?
    var listed = 0
    let model = model(listRemote: { _ in
      listed += 1
      if listed == 1 { return [] }
      return try await withCheckedThrowingContinuation { refresh = $0 }
    })
    await ready(model)
    model.selected = ["/a": entry("/a")]
    model.upload()
    await finish(model)
    for _ in 0..<100 where refresh == nil { await Task.yield() }
    XCTAssertNotNil(refresh)
    model.sessionID = PaneContentID("replacement")
    model.destination = "/replacement"
    refresh?.resume(returning: [entry("/remote/a")])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.remoteChildren["/remote"]?.count, 0)
    XCTAssertEqual(model.destination, "/replacement")
  }

  func testChangedSessionDuringUploadDoesNotStartRefresh() async {
    var completion: CheckedContinuation<Void, Never>?
    var listed = 0
    let model = model(
      listRemote: { _ in
        listed += 1
        return []
      },
      transfer: { file, destination, _, _, _, _ in
        await withCheckedContinuation { completion = $0 }
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
          bytes: file.size)
      })
    await ready(model)
    model.selected = ["/a": entry("/a")]
    model.upload()
    for _ in 0..<100 where completion == nil { await Task.yield() }
    model.sessionID = PaneContentID("replacement")
    completion?.resume()
    await finish(model)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(listed, 1)
  }

  func testOlderRemoteListingCannotOverwriteNewerSuccessOrFailure() async {
    var pending: [CheckedContinuation<[UploadPickerEntry], Error>] = []
    let model = model(listRemote: { _ in
      try await withCheckedThrowingContinuation { pending.append($0) }
    })
    let newest = entry("/remote/newest", directory: true)
    model.navigateRemote("/remote")
    for _ in 0..<100 where pending.count < 1 { await Task.yield() }
    model.navigateRemote("/remote")
    for _ in 0..<100 where pending.count < 2 { await Task.yield() }
    pending[1].resume(returning: [newest])
    for _ in 0..<100 where model.remoteChildren["/remote"] == nil { await Task.yield() }
    pending[0].resume(throwing: SSHFileUploadError.remote("invalid_header"))
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.remoteChildren["/remote"]?.map(\.path), [newest.path])
    XCTAssertNil(model.remoteErrors["/remote"])

    model.navigateRemote("/remote")
    for _ in 0..<100 where pending.count < 3 { await Task.yield() }
    model.navigateRemote("/remote")
    for _ in 0..<100 where pending.count < 4 { await Task.yield() }
    pending[3].resume(throwing: SSHFileUploadError.remote("destination_unavailable"))
    for _ in 0..<100 where model.remoteErrors["/remote"] == nil { await Task.yield() }
    pending[2].resume(returning: [newest])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertNil(model.remoteChildren["/remote"])
    XCTAssertEqual(
      model.remoteErrors["/remote"],
      "The destination folder is unavailable. Check that it exists and is accessible.")
  }

  func testOlderLocalListingCannotOverwriteNewerListing() async {
    let listings = DeferredLocalListings()
    let model = model(listLocal: { _ in try await listings.next() })
    let newest = entry("/local/newest")
    model.loadLocal("/local")
    while await listings.count < 1 { await Task.yield() }
    model.loadLocal("/local")
    while await listings.count < 2 { await Task.yield() }
    await listings.succeed(1, entries: [newest])
    for _ in 0..<100 where model.localChildren["/local"] == nil { await Task.yield() }
    await listings.fail(0)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.localChildren["/local"]?.map(\.path), [newest.path])
    XCTAssertNil(model.localErrors["/local"])
  }

  func testCancellationStopsActiveAndPendingAndShutdownWaits() async {
    var started = false
    var cleaned = false
    var calls = 0
    let model = model(transfer: { _, _, _, _, _, _ in
      calls += 1
      started = true
      defer { cleaned = true }
      try await Task.sleep(for: .seconds(30))
      throw SSHFileUploadError.protocolFailure
    })
    await ready(model)
    model.selected = ["/a": entry("/a"), "/b": entry("/b")]
    model.upload()
    for _ in 0..<100 where !started { await Task.yield() }
    await model.shutdown()
    XCTAssertTrue(cleaned)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(model.results.map(\.error), [.cancelled, .cancelled])
  }
}

private actor DeferredLocalListings {
  private var pending: [CheckedContinuation<[UploadPickerEntry], Error>] = []
  var count: Int { pending.count }
  func next() async throws -> [UploadPickerEntry] {
    try await withCheckedThrowingContinuation { pending.append($0) }
  }
  func succeed(_ index: Int, entries: [UploadPickerEntry]) {
    pending[index].resume(returning: entries)
  }
  func fail(_ index: Int) { pending[index].resume(throwing: SSHFileUploadError.sourceUnavailable) }
}
