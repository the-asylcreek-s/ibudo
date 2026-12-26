import AppKit
@testable import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class UploadPickerModelTests: XCTestCase {
  func testHeadlessStartAndCancelUseThePickerBatch() async throws {
    let model = model()
    model.target.endpoint = .remote(pane)
    let transferID = try XCTUnwrap(
      model.startTransfer(files: [entry("/a")], destination: "/remote", policy: .skip))
    XCTAssertEqual(transferID, model.batchID)
    XCTAssertTrue(model.running)
    model.cancel()
    await model.shutdown()
    XCTAssertFalse(model.running)
    XCTAssertEqual(model.results.first?.error, .cancelled)
  }

  func testReplacedDestinationStopsTheBatch() async throws {
    var attempts: [String] = []
    let model = model(transfer: { file, destination, _, _, _, _ in
      attempts.append(file.name)
      if file.name == "b" { throw SSHFileUploadError.staleDestination }
      return SSHFileUploadResult(
        outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
        bytes: file.size)
    })
    model.target.endpoint = .server("test-server")
    _ = try XCTUnwrap(model.startTransfer(
      files: [entry("/a"), entry("/b"), entry("/c")], destination: "/remote", policy: .replace))
    await finish(model)
    XCTAssertEqual(attempts, ["a", "b"])
    XCTAssertEqual(model.results.map(\.result?.outcome), [.uploaded, nil, nil])
    XCTAssertEqual(model.results.map(\.error), [nil, .staleDestination, .notStarted])
    XCTAssertTrue(model.retryable.isEmpty)
  }

  func testReplacedDestinationDisablesRetryOfEarlierFailures() async throws {
    let model = model(transfer: { file, _, _, _, _, _ in
      if file.name == "a" { throw SSHFileUploadError.remote("timed out") }
      throw SSHFileUploadError.staleDestination
    })
    model.target.endpoint = .server("test-server")
    _ = try XCTUnwrap(model.startTransfer(
      files: [entry("/a"), entry("/b")], destination: "/remote", policy: .replace))
    await finish(model)
    XCTAssertTrue(model.results.first?.canRetry == true)
    XCTAssertTrue(model.retryable.isEmpty)
  }

  func testRemoteFolderErrorsExplainRecoveryAndPreventCopyUntilValid() async {
    for (failure, expected) in [
      (
        SSHRemoteFilesError.readFailure(.notFound),
        "This folder does not exist. Choose an existing folder or correct the path and retry."
      ),
      (
        .readFailure(.permissionDenied),
        "Permission denied. Choose a folder you can access or check its permissions and retry."
      ),
      (.unavailable, "The remote connection is unavailable. Reconnect, then reopen the picker."),
    ] {
      var copies = 0
      let model = model(
        listRemote: { path in
          if path == "/missing" { throw failure }
          return []
        },
        transfer: { _, _, _, _, _, _ in
          copies += 1
          throw SSHFileUploadError.cancelled
        })
      model.target.endpoint = .remote(pane)
      model.selected = ["/source": entry("/source")]
      model.target.navigate("/missing")
      for _ in 0..<1000 where model.target.errors["/missing"] == nil { await Task.yield() }
      XCTAssertEqual(model.target.errors["/missing"], expected)
      XCTAssertFalse(model.canUpload)
      XCTAssertEqual(copies, 0)
      model.target.navigate("/valid")
      for _ in 0..<1000 where model.target.children["/valid"] == nil { await Task.yield() }
      XCTAssertTrue(model.canUpload)
      XCTAssertEqual(copies, 0)
    }
  }

  func testCutShortListingIsReportedUntilTheEndpointChanges() async {
    let browser = UploadPickerBrowser(
      home: { _ in "/remote" }, list: { _, _ in .init([], limitedTotal: 2001) })
    browser.load("/remote")
    for _ in 0..<100 where browser.limited.isEmpty { await Task.yield() }
    XCTAssertEqual(browser.limited, ["/remote": 2001])
    browser.choose(.remote(pane))
    XCTAssertTrue(browser.limited.isEmpty)
  }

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
        UploadPickerEntry, String, Bool, SSHFileUploadCollisionPolicy,
        @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
      ) async throws -> SSHFileUploadResult = { file, destination, _, _, _, _ in
        SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: destination + "/" + file.name,
          bytes: file.size)
      }
  ) -> UploadPickerModel {
    UploadPickerModel(
      originWindowID: "window", endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: .remote(pane), label: "SSH"),
        .init(id: .server("test-server"), label: "Test server"),
      ]),
      home: { _, endpoint in
        if let pane = endpoint.paneID { return try await home(pane) }
        return "/local"
      },
      list: { _, endpoint, path in
        if endpoint == .local { return .init(try await listLocal(path)) }
        return .init(try await listRemote(path))
      }, transfer: transfer)
  }
  private func ready(_ model: UploadPickerModel) async {
    model.chooseDestination(.remote(pane))
    for _ in 0..<100 where model.target.children["/remote"] == nil { await Task.yield() }
  }
  private func finish(_ model: UploadPickerModel) async {
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertFalse(model.running)
  }
  func testUploadMoreClearsBatchAndKeepsBrowsingStateWithFreshIdentities() async throws {
    let model = model()
    await ready(model)
    model.source.root = "/local"
    model.source.expanded = ["/local/folder"]
    model.target.expanded = ["/remote/folder"]
    model.collisionPolicy = .replace
    model.source.filters.showHiddenDotfiles = true
    model.target.filters.showStaticNoise = true
    model.selected = ["/a": entry("/a")]
    model.upload()
    await finish(model)
    let oldBatch = model.batchID
    let oldResult = try XCTUnwrap(model.results.first)
    model.revealedAttemptID = oldResult.attemptID
    await model.uploadMore()
    XCTAssertNotEqual(model.batchID, oldBatch)
    XCTAssertEqual(model.target.endpoint.paneID, pane)
    XCTAssertEqual(model.source.root, "/local")
    XCTAssertEqual(model.source.expanded, ["/local/folder"])
    XCTAssertEqual(model.target.root, "/remote")
    XCTAssertEqual(model.target.folder, "/remote")
    XCTAssertEqual(model.target.expanded, ["/remote/folder"])
    XCTAssertEqual(model.collisionPolicy, .replace)
    XCTAssertEqual(model.source.filters, FileTreeFilters(showHiddenDotfiles: true))
    XCTAssertEqual(model.target.filters, FileTreeFilters(showStaticNoise: true))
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
    let entries = names.map {
      entry("/folder/" + $0, directory: [".git", "node_modules", "dist", "vendor"].contains($0))
    }
    model.source.children["/folder"] = entries
    model.target.children["/folder"] = entries
    for (dot, noise, expected) in [
      (false, false, ["source.swift"]),
      (true, false, ["source.swift", ".env"]),
      (false, true, ["source.swift", "node_modules", "dist", "vendor"]),
      (true, true, names),
    ] {
      model.source.filters = FileTreeFilters(showHiddenDotfiles: dot, showStaticNoise: noise)
      XCTAssertEqual(model.source.visible("/folder").map(\.name), expected)
      XCTAssertEqual(model.target.visible("/folder").map(\.name), ["source.swift"])
    }
    model.target.filters = FileTreeFilters(showHiddenDotfiles: true)
    XCTAssertEqual(model.target.visible("/folder").map(\.name), ["source.swift", ".env"])
    XCTAssertEqual(model.source.visible("/folder").map(\.name), names)
  }

  func testFilteredRecursiveShiftRangeExcludesHiddenRowsAndRetainsExplicitSelections() {
    let model = model()
    let first = entry("/local/a")
    let hidden = entry("/local/.env")
    let noise = entry("/local/node_modules", directory: true)
    let folder = entry("/local/src", directory: true)
    let nested = entry("/local/src/b")
    let last = entry("/local/z")
    model.source.children["/local"] = [first, hidden, noise, folder, last]
    model.source.children[noise.path] = [entry(noise.path + "/package.js")]
    model.source.children[folder.path] = [entry(folder.path + "/.secret"), nested]
    model.source.expanded = [noise.path, folder.path]
    model.source.filters.showHiddenDotfiles = true
    model.select(hidden, visible: model.source.flattened("/local"), command: true, shift: false)
    model.source.filters.showHiddenDotfiles = false
    let visible = model.source.flattened("/local")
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
    model.source.root = "/local"
    model.source.children["/local"] = [entry("/local/old")]
    model.selected = ["/a": entry("/a")]
    model.upload()
    await finish(model)
    let reset = Task { await model.uploadMore() }
    while await listings.count < 1 { await Task.yield() }
    XCTAssertTrue(model.resetting)
    XCTAssertFalse(model.canUpload)
    XCTAssertEqual(model.source.children["/local"]?.map(\.name), ["old"])
    await listings.fail(0)
    await reset.value
    XCTAssertFalse(model.resetting)
    XCTAssertNil(model.source.children["/local"])
    XCTAssertNotNil(model.source.errors["/local"])
    model.source.load("/local")
    while await listings.count < 2 { await Task.yield() }
    await listings.succeed(1, entries: [entry("/local/new")])
    for _ in 0..<100 where model.source.children["/local"] == nil { await Task.yield() }
    XCTAssertEqual(model.source.children["/local"]?.map(\.name), ["new"])
    XCTAssertNil(model.source.errors["/local"])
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
    model.chooseDestination(.remote(PaneContentID("other")))
    XCTAssertTrue(model.running)
    XCTAssertEqual(model.batchID, batch)
    XCTAssertEqual(model.target.endpoint.paneID, pane)
    XCTAssertFalse(model.selected.isEmpty)
    completion?.resume()
    await finish(model)
    await model.uploadMore()
    model.chooseDestination(.remote(PaneContentID("other")))
    XCTAssertEqual(model.target.endpoint.paneID, PaneContentID("other"))
  }

  func testInitialDestinationUsesRepresentedRemoteFolder() async {
    let model = model()
    model.chooseDestination(.remote(pane), initialFolder: "/remote/project")
    for _ in 0..<100 where model.target.children["/remote/project"] == nil { await Task.yield() }
    XCTAssertEqual(model.target.root, "/remote/project")
    XCTAssertEqual(model.target.folder, "/remote/project")
    XCTAssertNotNil(model.target.children["/remote/project"])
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
    model.target.folder = "/changed"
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
  func testUnconfirmedStopsRemainingFilesAndRetriesOnlyThoseNeverStarted() async {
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
    XCTAssertEqual(model.results.map(\.error), [.unconfirmed, .notStarted])
    XCTAssertEqual(TransferActionRuntime.batchState(model), "unconfirmed")
    XCTAssertEqual(model.retryable.map(\.source.name), ["b"])
    for error in [SSHFileUploadError.sourceUnavailable, .sourceChanged, .sourceNotRegular] {
      let failure = UploadPickerResult(
        id: UUID(), source: entry("/source"), name: "source", attemptID: UUID(), result: nil,
        error: error)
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
    model.chooseDestination(.remote(oldPane))
    for _ in 0..<100 where old == nil { await Task.yield() }
    model.chooseDestination(.remote(pane))
    for _ in 0..<100 where model.target.folder != "/remote" { await Task.yield() }
    old?.resume(returning: "/old")
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.target.folder, "/remote")
    XCTAssertNil(model.target.children["/old"])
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
    model.target.folder = "/elsewhere"
    await finish(model)
    for _ in 0..<100 where model.target.children["/remote"]?.isEmpty != false { await Task.yield() }
    XCTAssertEqual(listed, ["/remote", "/remote"])
    XCTAssertEqual(model.target.children["/remote"]?.map(\.path), [remoteFile.path])
    XCTAssertEqual(model.target.children["/remote"]?.first?.isDirectory, false)
    XCTAssertEqual(model.target.folder, "/elsewhere")
    XCTAssertEqual(model.target.root, "/remote")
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
    model.target.endpoint = .remote(PaneContentID("replacement"))
    model.target.folder = "/replacement"
    refresh?.resume(returning: [entry("/remote/a")])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.target.children["/remote"]?.count, 0)
    XCTAssertEqual(model.target.folder, "/replacement")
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
    model.target.endpoint = .remote(PaneContentID("replacement"))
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
    model.target.endpoint = .remote(pane)
    let newest = entry("/remote/newest", directory: true)
    model.target.navigate("/remote")
    for _ in 0..<100 where pending.count < 1 { await Task.yield() }
    model.target.navigate("/remote")
    for _ in 0..<100 where pending.count < 2 { await Task.yield() }
    pending[1].resume(returning: [newest])
    for _ in 0..<100 where model.target.children["/remote"] == nil { await Task.yield() }
    pending[0].resume(throwing: SSHFileUploadError.remote("invalid_header"))
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.target.children["/remote"]?.map(\.path), [newest.path])
    XCTAssertNil(model.target.errors["/remote"])

    model.target.navigate("/remote")
    for _ in 0..<100 where pending.count < 3 { await Task.yield() }
    model.target.navigate("/remote")
    for _ in 0..<100 where pending.count < 4 { await Task.yield() }
    pending[3].resume(throwing: SSHFileUploadError.remote("destination_unavailable"))
    for _ in 0..<100 where model.target.errors["/remote"] == nil { await Task.yield() }
    pending[2].resume(returning: [newest])
    for _ in 0..<10 { await Task.yield() }
    XCTAssertNil(model.target.children["/remote"])
    XCTAssertEqual(
      model.target.errors["/remote"],
      "The destination folder is unavailable. Check that it exists and is accessible.")
  }

  func testOlderLocalListingCannotOverwriteNewerListing() async {
    let listings = DeferredLocalListings()
    let model = model(listLocal: { _ in try await listings.next() })
    let newest = entry("/local/newest")
    model.source.load("/local")
    while await listings.count < 1 { await Task.yield() }
    model.source.load("/local")
    while await listings.count < 2 { await Task.yield() }
    await listings.succeed(1, entries: [newest])
    for _ in 0..<100 where model.source.children["/local"] == nil { await Task.yield() }
    await listings.fail(0)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(model.source.children["/local"]?.map(\.path), [newest.path])
    XCTAssertNil(model.source.errors["/local"])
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
