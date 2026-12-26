import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class UploadPickerSelectionTests: XCTestCase {
  private let remote = UploadPickerEndpoint.server("server")
  private let limited = UploadPickerEndpoint.server("old-server")
  private var listErrors: [String: SSHFileUploadError] = [:]
  private var listed: [String] = []
  private var destinationListed: [String] = []
  /// Source folders whose listings wait in `held` until the test answers them.
  private var holding: Set<String> = []
  private var held: [CheckedContinuation<UploadPickerListing, Never>] = []
  private var created: [String] = []
  private var copied: [String] = []

  private lazy var tree: [String: UploadPickerListing] = [
    "/src": .init([
      folder("/src/docs"), folder("/src/node_modules"), file("/src/.env"), file("/src/a"),
      file("/src/z"),
    ]),
    "/src/docs": .init(
      [folder("/src/docs/sub"), file("/src/docs/.secret"), file("/src/docs/1", size: 100)],
      links: ["l1", "l2"]),
    "/src/docs/sub": .init([folder("/src/docs/sub/deep"), file("/src/docs/sub/other")]),
    "/src/docs/sub/deep": .init([file("/src/docs/sub/deep/f"), file("/src/docs/sub/deep/g")]),
  ]

  func testShiftClickTicksTheVisibleRowsWithFoldersAndNeverUnticks() {
    let model = makeModel()
    load(model, "/src", "/src/docs")
    model.source.expanded = ["/src/docs"]
    let rows = model.source.flattened("/src")
    XCTAssertEqual(rows.map(\.name), ["docs", "sub", "1", "a", "z"])

    model.toggle(rows[1], visible: rows)
    model.toggle(rows[4], visible: rows, shift: true)
    XCTAssertEqual(
      model.ticks.selection.ticked.keys.sorted(),
      ["/src/a", "/src/docs/1", "/src/docs/sub", "/src/z"])

    model.toggle(rows[1], visible: rows, shift: true)
    XCTAssertEqual(model.ticks.selection.ticked.count, 4)

    model.toggle(rows[0], visible: rows, shift: true)
    XCTAssertEqual(model.ticks.selection.ticked.keys.sorted(), ["/src/a", "/src/docs", "/src/z"])

    model.toggle(rows[0], visible: rows)
    XCTAssertEqual(model.ticks.selection.ticked.keys.sorted(), ["/src/a", "/src/z"])

    // The last clicked row is no longer visible.
    model.toggle(rows[4], visible: [rows[4]], shift: true)
    XCTAssertEqual(model.ticks.selection.ticked.keys.sorted(), ["/src/a", "/src/z"])
  }

  func testATickedFolderWithoutAnUntickedSubfolderIsWhatGetsCopied() async throws {
    let model = makeModel()
    model.toggle(folder("/src/docs"))
    XCTAssertEqual(model.ticks.summary, "Counting…")
    XCTAssertFalse(model.canUpload)
    try await waitUntil { model.canUpload }

    model.toggle(folder("/src/docs/sub"))
    XCTAssertEqual(model.ticks.selection.state(of: "/src/docs"), .mixed)
    try await waitUntil { model.canUpload }

    XCTAssertEqual(listed, ["/src/docs", "/src/docs/sub", "/src/docs/sub/deep"])
    XCTAssertEqual(model.ticks.summary, "1 folder · 1 file · \(size(100))")
    XCTAssertEqual(model.ticks.omissions(), "Hidden, not copied: .secret · 2 links")
    model.upload()
    try await waitUntil { !model.running }
    XCTAssertEqual(created, ["/dest/docs"])
    XCTAssertEqual(copied, ["/src/docs/1"])
  }

  func testAFilterRecountsWithoutListingAgainAndTickingAgainLists() async throws {
    let model = makeModel()
    model.toggle(folder("/src/docs"))
    try await waitUntil { model.canUpload }
    XCTAssertEqual(listed.count, 3)

    model.source.filters.showHiddenDotfiles = true
    try await waitUntil { model.canUpload }
    XCTAssertEqual(model.ticks.summary, "1 folder · 5 files · \(size(148))")
    XCTAssertEqual(listed.count, 3)

    model.toggle(folder("/src/docs"))
    XCTAssertEqual(model.ticks.summary, "Nothing selected")
    model.toggle(folder("/src/docs"))
    try await waitUntil { model.canUpload }
    XCTAssertEqual(listed.count, 6)
  }

  func testAnOlderCountCannotOverwriteANewerOne() async throws {
    let model = makeModel()
    holding = ["/src/docs"]
    model.toggle(folder("/src/docs"))
    try await waitUntil { self.held.count == 1 }
    model.source.filters.showHiddenDotfiles = true
    try await waitUntil { self.held.count == 2 }

    held[1].resume(returning: .init([file("/src/docs/new", size: 5)]))
    try await waitUntil { model.canUpload }
    held[0].resume(returning: .init([file("/src/docs/old"), file("/src/docs/older")]))
    for _ in 0..<50 { await Task.yield() }

    XCTAssertEqual(model.ticks.summary, "1 folder · 1 file · \(size(5))")
    XCTAssertTrue(model.canUpload)
  }

  func testGoingHomeCountsAgainAfterTheConnectionCameBack() async throws {
    listErrors = ["/src/docs/sub": .staleSession]
    let model = makeModel()
    model.toggle(folder("/src/docs"))
    try await waitUntil { model.ticks.isBlocked }
    listErrors = [:]

    model.source.choose(model.source.endpoint)

    try await waitUntil { model.canUpload }
    XCTAssertEqual(model.ticks.summary, "1 folder · 4 files · \(size(136))")
  }

  func testAFolderThatCannotBeCountedWholeBlocksCopying() async throws {
    listErrors = ["/src/locked": .permissionDenied]
    tree["/src/cut"] = .init([], limitedTotal: 12_345)
    tree["/src/big"] = .init((0..<10_000).map { file("/src/big/\($0)") })
    let model = makeModel()
    let tooMany = "More than 10,000 files. Pick a smaller folder."
    for (name, reason) in [
      ("locked", "/src/locked: " + SSHFileUploadError.permissionDenied.uploadPickerMessage),
      ("cut", "/src/cut has \(12_345.formatted()) entries, too many to copy as a folder."),
    ] {
      model.toggle(folder("/src/\(name)"))
      try await waitUntil { model.ticks.isBlocked }
      XCTAssertEqual(model.ticks.summary, reason)
      XCTAssertFalse(model.canUpload)
      model.untick("/src/\(name)")
    }

    model.toggle(folder("/src/big"))
    try await waitUntil { model.canUpload }
    // The limit covers the ticked files and folders together.
    model.toggle(file("/src/a"))
    try await waitUntil { model.ticks.isBlocked }
    XCTAssertEqual(model.ticks.summary, tooMany)
    XCTAssertFalse(model.canUpload)
  }

  func testADestinationThatCannotCreateFoldersTakesOnlyFiles() async throws {
    let model = makeModel()
    model.target.endpoint = limited
    model.toggle(file("/src/a"))
    XCTAssertNil(model.foldersDisabledReason)
    XCTAssertTrue(model.canUpload)

    model.toggle(folder("/src/docs"))
    try await waitUntil { model.ticks.summary.hasPrefix("1 folder") }

    XCTAssertEqual(model.foldersDisabledReason, "Update the server.")
    XCTAssertFalse(model.canUpload)
  }

  func testTheSummaryCountsEverythingAndNamesThreeHiddenThings() async throws {
    tree["/src/other"] = .init(
      [".a", ".b", ".c", ".d", "node_modules"].map { file("/src/other/\($0)") }, links: ["l"])
    let model = makeModel()
    XCTAssertEqual(model.ticks.summary, "Nothing selected")

    model.toggle(file("/src/a"))
    model.toggle(file("/src/z"))
    XCTAssertEqual(model.ticks.summary, "2 files · \(size(24))")
    XCTAssertNil(model.ticks.omissions())
    model.untick("/src/z")

    model.toggle(folder("/src/docs"))
    model.toggle(folder("/src/other"))
    try await waitUntil { model.canUpload }

    XCTAssertEqual(model.ticks.summary, "2 folders, 1 file · 5 files · \(size(148))")
    XCTAssertEqual(
      model.ticks.omissions(names: 3), "Hidden, not copied: .a, .b, .c and 3 more · 3 links")
    XCTAssertEqual(
      model.ticks.omissions(),
      "Hidden, not copied: .a, .b, .c, .d, .secret, node_modules · 3 links")
  }

  func testAnExclusionAboveAnUnlistedFolderSurvivesTickingInsideIt() async throws {
    let model = makeModel()
    load(model, "/src", "/src/docs", "/src/docs/sub/deep")
    model.toggle(folder("/src/docs"))
    model.toggle(folder("/src/docs/sub"))
    let inner = file("/src/docs/sub/deep/f")

    model.toggle(inner)
    XCTAssertEqual(model.ticks.selection.state(of: inner.path), .off)
    try await waitUntil { model.source.children["/src/docs/sub"] != nil }
    model.toggle(inner)

    XCTAssertEqual(model.ticks.selection.state(of: inner.path), .on)
    XCTAssertEqual(model.ticks.selection.excluded, ["/src/docs/sub/other", "/src/docs/sub/deep/g"])
  }

  func testABatchReloadsTheExpandedFoldersInsideTheDestination() async throws {
    let model = makeModel()
    model.target.expanded = ["/dest/docs", "/dest/docs/sub", "/dest-old", "/elsewhere"]
    model.toggle(file("/src/a"))

    model.upload()
    try await waitUntil { !model.running && self.destinationListed.count == 3 }

    XCTAssertEqual(destinationListed.sorted(), ["/dest", "/dest/docs", "/dest/docs/sub"])
  }

  private func makeModel() -> UploadPickerModel {
    let model = UploadPickerModel(
      originWindowID: nil,
      endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: remote, label: "Server"),
        .init(id: limited, label: "Old server", foldersDisabledReason: "Update the server."),
      ]),
      home: { _, _ in "/home" },
      list: { side, _, path in
        if side == .destination {
          self.destinationListed.append(path)
          return .init([])
        }
        self.listed.append(path)
        if self.holding.contains(path) {
          return await withCheckedContinuation { self.held.append($0) }
        }
        if let error = self.listErrors[path] { throw error }
        return self.tree[path] ?? .init([])
      },
      create: { _, path in self.created.append(path) },
      transfer: { file, directory, _, _, _, _ in
        self.copied.append(file.path)
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: directory + "/" + file.name,
          bytes: file.size)
      })
    model.source.root = "/src"
    model.target.endpoint = remote
    model.target.root = "/dest"
    model.target.folder = "/dest"
    model.target.children["/dest"] = []
    return model
  }

  private func load(_ model: UploadPickerModel, _ paths: String...) {
    for path in paths { model.source.children[path] = tree[path]?.entries }
  }

  private func folder(_ path: String) -> UploadPickerEntry {
    UploadPickerEntry(
      path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: 0)
  }

  private func file(_ path: String, size: Int64 = 12) -> UploadPickerEntry {
    UploadPickerEntry(
      path: path, name: (path as NSString).lastPathComponent, isDirectory: false, size: size)
  }

  private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<600 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting for picker state")
  }
}
