import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

/// Each transfer stays open until the test ends it, so several files are in flight at once.
@MainActor
final class UploadPickerConcurrentCopyTests: XCTestCase {
  private struct Held {
    let progress: @Sendable (Int64) async -> Void
    let finalizing: @Sendable () async -> Void
    let resume: CheckedContinuation<Result<Void, Error>, Never>
  }

  private let remote = UploadPickerEndpoint.remote(PaneContentID("remote"))
  private var held: [String: Held] = [:]
  private var started: [String] = []
  private var created: [String] = []
  private var observations: [UploadPickerObservation] = []

  func testFourFilesAtOnceAndAFreeSlotIsRefilled() async throws {
    let model = makeModel()
    start(["a", "b", "c", "d", "e", "f"].map(loose), in: model)
    try await waitUntil { self.held.count == 4 }
    // Items that wait for a slot have no Activity row yet.
    XCTAssertEqual(observations.filter { $0.phase == .attemptStarted }.count, 4)
    XCTAssertEqual(Set(started), ["a", "b", "c", "d"])

    try await end("c")
    try await waitUntil { self.started.count == 5 }
    XCTAssertEqual(started.last, "e")
    XCTAssertEqual(held.count, 4)

    for name in ["a", "b", "d", "e"] { try await end(name) }
    try await end("f")
    try await waitUntil { !model.running }
    XCTAssertEqual(model.completedCount, 6)
    XCTAssertEqual(observations.filter { $0.phase == .outcome }.count, 6)
    XCTAssertEqual(observations.last?.phase, .batchEnded)
  }

  func testProgressAddsUpFilesInFlightAndNamesTheOldest() async throws {
    let model = makeModel()
    start([folder("docs", files: ["a", "b"]), loose("z")], in: model)
    try await waitUntil { self.held.count == 3 }

    await held["a"]?.progress(4)
    await held["b"]?.progress(6)
    await held["z"]?.progress(2)
    XCTAssertEqual(model.transferred, 12)
    XCTAssertEqual(model.currentName, "docs/a")
    XCTAssertEqual(
      observations.filter { $0.phase == .progress }.map(\.bytesTransferred), [4, 10, 2])
    await held["b"]?.finalizing()
    XCTAssertFalse(model.finalizing)
    await held["a"]?.finalizing()
    XCTAssertTrue(model.finalizing)
    XCTAssertEqual(model.transferred, 22)

    try await end("a")
    try await waitUntil { model.completedCount == 1 }
    XCTAssertEqual(model.transferred, 22)
    XCTAssertEqual(model.currentName, "docs/b")
    XCTAssertTrue(model.finalizing)

    try await end("b")
    try await end("z")
    try await waitUntil { !model.running }
    XCTAssertEqual(model.transferred, 30)
    XCTAssertEqual(model.batchBytes, 30)
  }

  func testAFolderReportsItsOutcomeAfterItsSlowestFileWhileTheNextItemCopies() async throws {
    let model = makeModel()
    start([folder("docs", files: ["a", "b"]), folder("more", files: ["c"])], in: model)
    try await waitUntil { self.held.count == 3 }
    XCTAssertEqual(created, ["/dest/docs", "/dest/more"])

    try await end("b")
    try await end("c")
    try await waitUntil { self.outcomes == ["more"] }
    XCTAssertTrue(model.running)

    try await end("a")
    try await waitUntil { !model.running }
    XCTAssertEqual(outcomes, ["more", "docs"])
    XCTAssertEqual(observations.last { $0.phase == .outcome }?.bytesTransferred, 20)
  }

  func testCancelEndsTheFilesInFlightAndTheRest() async throws {
    let model = makeModel()
    start(["a", "b", "c", "d", "e", "f"].map(loose), in: model)
    try await waitUntil { self.held.count == 4 }

    model.cancel()
    // `a` was already published.
    try await end("a")
    for name in ["b", "c", "d"] { try await end(name, throwing: CancellationError()) }
    try await waitUntil { !model.running }

    XCTAssertEqual(started.count, 4)
    XCTAssertEqual(
      errors(model),
      [
        "a": nil, "b": .cancelled, "c": .cancelled, "d": .cancelled, "e": .cancelled,
        "f": .cancelled,
      ])
    XCTAssertEqual(observations.filter { $0.phase == .outcome }.count, 6)
  }

  func testAStaleDestinationLetsFilesInFlightFinishAndStartsNothingNew() async throws {
    let model = makeModel()
    start(
      [loose("a"), loose("b"), loose("c"), folder("docs", files: ["d", "e"]), loose("f")],
      in: model)
    try await waitUntil { self.held.count == 4 }

    try await end("a", throwing: SSHFileUploadError.staleDestination)
    // `a`, and `e` and `f`, which are turned away at once.
    try await waitUntil { model.completedCount == 3 }
    XCTAssertTrue(model.running)
    for name in ["b", "c"] { try await end(name) }
    try await end("d", throwing: SSHFileUploadError.writeFailed)
    try await waitUntil { !model.running }

    XCTAssertEqual(Set(started), ["a", "b", "c", "d"])
    XCTAssertEqual(created, ["/dest/docs"])
    XCTAssertEqual(
      errors(model),
      [
        "a": .staleDestination, "b": nil, "c": nil, "docs": nil, "docs/d": .writeFailed,
        "docs/e": .notStarted, "f": .notStarted,
      ])
    // The folder reports its failure, though `e` was turned away first.
    XCTAssertEqual(
      observations.first { $0.phase == .outcome && $0.folder != nil }?.error, .writeFailed)
    XCTAssertTrue(model.retryable.isEmpty)
  }

  private var outcomes: [String] {
    observations.filter { $0.phase == .outcome }.compactMap(\.basename)
  }

  private func errors(_ model: UploadPickerModel) -> [String: SSHFileUploadError?] {
    Dictionary(uniqueKeysWithValues: model.results.map { ($0.name, $0.error) })
  }

  private func loose(_ name: String) -> CopyItem { CopyItem(entry: file("/source/" + name)) }

  private func folder(_ name: String, files: [String]) -> CopyItem {
    let path = "/source/" + name
    return CopyItem(
      entry: UploadPickerEntry(path: path, name: name, isDirectory: true, size: 0),
      contents: CopyFolderContents(
        folders: [path], files: files.map { file(path + "/" + $0) },
        bytes: Int64(files.count * 10), links: 0, hidden: []))
  }

  private func file(_ path: String) -> UploadPickerEntry {
    UploadPickerEntry(
      path: path, name: (path as NSString).lastPathComponent, isDirectory: false, size: 10)
  }

  private func makeModel() -> UploadPickerModel {
    let model = UploadPickerModel(
      originWindowID: nil,
      endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: remote, label: "Remote"),
      ]),
      home: { _, _ in "/home" }, list: { _, _, _ in .init([]) },
      create: { _, path in self.created.append(path) },
      transfer: { file, directory, _, _, progress, finalizing in
        self.started.append(file.name)
        let end = await withCheckedContinuation { resume in
          self.held[file.name] = Held(
            progress: progress, finalizing: finalizing, resume: resume)
        }
        try end.get()
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: directory + "/" + file.name,
          bytes: file.size)
      })
    model.target.endpoint = remote
    model.observation = { self.observations.append($0) }
    return model
  }

  private func start(_ items: [CopyItem], in model: UploadPickerModel) {
    XCTAssertNotNil(model.startTransfer(items: items, destination: "/dest", policy: .replace))
  }

  private func end(_ name: String, throwing error: Error? = nil) async throws {
    try await waitUntil { self.held[name] != nil }
    held.removeValue(forKey: name)?.resume.resume(
      returning: error.map { .failure($0) } ?? .success(()))
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<600 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting for picker state")
  }
}
