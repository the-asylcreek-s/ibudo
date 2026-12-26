import Foundation
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime
import UserNotifications
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore

@MainActor
final class UploadPickerFolderCopyTests: XCTestCase {
  private let remote = UploadPickerEndpoint.remote(PaneContentID("remote"))
  /// Folder paths that were asked for, in order.
  private var created: [String] = []
  private var createErrors: [String: SSHFileUploadError] = [:]
  private var prepareErrors: [String: SSHFileUploadError] = [:]
  /// Source path and destination folder of each copied file.
  private var copies: [String] = []
  private var copyErrors: [String: SSHFileUploadError] = [:]
  private var observations: [UploadPickerObservation] = []
  private var onCopy: (UploadPickerEntry) -> Void = { _ in }

  func testKeepBothTakesTheNextFreeNameAndARetryReusesIt() async throws {
    createErrors = ["/dest/docs.old": .folderExists, "/dest/docs.old (1)": .nameTaken]
    copyErrors = ["/source/docs.old/a": .writeFailed, "/source/docs.old/b": .sourceChanged]
    let model = makeModel()

    try await copy([folder("docs.old", files: ["a", "b"])], in: model, policy: .keepBoth)

    XCTAssertEqual(created, ["/dest/docs.old", "/dest/docs.old (1)", "/dest/docs.old (2)"])
    XCTAssertEqual(model.createdFolders, ["docs.old (2)"])
    XCTAssertEqual(model.results.map(\.name), ["docs.old", "docs.old/a", "docs.old/b"])

    created = []
    copyErrors = [:]
    model.retryFailed()
    try await finish(model)

    XCTAssertEqual(created, [])
    XCTAssertEqual(copies, ["/source/docs.old/a > /dest/docs.old (2)"])
    XCTAssertEqual(model.createdFolders, ["docs.old (2)"])
    // The changed file cannot be retried, so the folder is still not complete.
    let outcome = try XCTUnwrap(observations.last { $0.phase == .outcome })
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.error, .sourceChanged)
    XCTAssertEqual(outcome.folder?.summary, "1 copied · 1 failed")
  }

  func testReplaceAndSkipMergeIntoAFolderButNotIntoAFile() async throws {
    for policy in [SSHFileUploadCollisionPolicy.replace, .skip] {
      createErrors = ["/dest/docs": .folderExists, "/dest/docs/sub": .folderExists]
      copies = []
      let merged = makeModel()
      try await copy(
        [folder("docs", folders: ["sub"], files: ["a", "sub/b"])], in: merged, policy: policy)
      XCTAssertEqual(
        copies.sorted(), ["/source/docs/a > /dest/docs", "/source/docs/sub/b > /dest/docs/sub"])
      XCTAssertEqual(merged.results.compactMap(\.error), [])
      XCTAssertEqual(merged.createdFolders, [])

      createErrors = ["/dest/docs": .nameTaken]
      copies = []
      let refused = makeModel()
      try await copy(
        [folder("docs", folders: ["sub"], files: ["a", "sub/b"])], in: refused, policy: policy)
      XCTAssertEqual(copies, [])
      XCTAssertEqual(
        refused.results.map(\.error), [.nameTaken, .notStarted, .notStarted, .notStarted])
      XCTAssertEqual(refused.retryable.count, 4)
    }
  }

  func testAFailedSubfolderHoldsBackItsContentsUntilARetryCreatesIt() async throws {
    createErrors = ["/dest/docs/a": .permissionDenied]
    let model = makeModel()

    try await copy(
      [folder("docs", folders: ["a", "a/deep", "b", "empty"], files: ["a/1", "a/deep/2", "b/3"])],
      in: model)

    XCTAssertEqual(
      created, ["/dest/docs", "/dest/docs/a", "/dest/docs/b", "/dest/docs/empty"])
    XCTAssertEqual(copies, ["/source/docs/b/3 > /dest/docs/b"])
    XCTAssertEqual(
      model.results.map(\.name),
      ["docs", "docs/a", "docs/a/deep", "docs/a/1", "docs/a/deep/2", "docs/b/3"])
    XCTAssertEqual(
      model.results.map(\.error),
      [nil, .permissionDenied, .notStarted, .notStarted, .notStarted, nil])

    created = []
    copies = []
    createErrors = [:]
    model.retryFailed()
    try await finish(model)

    XCTAssertEqual(created, ["/dest/docs/a", "/dest/docs/a/deep"])
    XCTAssertEqual(
      copies.sorted(),
      ["/source/docs/a/1 > /dest/docs/a", "/source/docs/a/deep/2 > /dest/docs/a/deep"])
    XCTAssertEqual(model.results.compactMap(\.error), [])
    XCTAssertEqual(
      observations.filter { $0.phase == .outcome }.map(\.folder?.summary),
      ["1 copied · 1 failed · 2 not copied", "2 copied"])
    XCTAssertEqual(
      observations.last { $0.phase == .outcome }?.result?.path, "/dest/docs")
  }

  func testNothingIsCreatedWhenTheDestinationCannotBePrepared() async throws {
    prepareErrors = ["/source/docs": .destinationUnavailable]
    let model = makeModel()

    try await copy([folder("docs", folders: ["sub"], files: ["a"]), loose("z")], in: model)

    XCTAssertEqual(created, [])
    XCTAssertEqual(copies, ["/source/z > /dest"])
    XCTAssertEqual(
      model.results.map(\.error), [.destinationUnavailable, .notStarted, .notStarted, nil])
    XCTAssertTrue(model.retryable.isEmpty)
  }

  func testAnUnconfirmedFileDecidesTheOutcomeOfItsFolder() async throws {
    copyErrors = ["/source/docs/a": .writeFailed, "/source/docs/b": .unconfirmed]
    let model = makeModel()

    try await copy([folder("docs", files: ["a", "b", "c"])], in: model)

    let outcome = observations.last { $0.phase == .outcome }
    XCTAssertEqual(outcome?.error, .unconfirmed)
    XCTAssertEqual(outcome?.folder?.summary, "2 failed · 1 not copied")
  }

  func testAnEmptyFolderStillHasAResult() async throws {
    let model = makeModel()

    try await copy([folder("empty", files: [])], in: model)

    XCTAssertEqual(created, ["/dest/empty"])
    XCTAssertEqual(model.results.map(\.name), ["empty"])
    XCTAssertEqual(model.batchCount, 0)
  }

  func testCancellingInsideAFolderCancelsTheRest() async throws {
    let model = makeModel()
    onCopy = { file in if file.name == "b" { model.cancel() } }

    try await copy(
      [folder("docs", folders: ["sub"], files: ["a", "b", "sub/c"]), loose("z")], in: model)

    // `a` and `b` were already being copied when the batch was cancelled.
    XCTAssertEqual(
      Dictionary(uniqueKeysWithValues: model.results.map { ($0.name, $0.error) }),
      ["docs": nil, "docs/a": nil, "docs/b": nil, "docs/sub/c": .cancelled, "z": .cancelled])
    XCTAssertTrue(model.retryable.isEmpty)
    let outcome = observations.first { $0.phase == .outcome && $0.folder != nil }
    XCTAssertEqual(outcome?.error, SSHFileUploadError.cancelled)
    XCTAssertEqual(outcome?.folder?.summary, "2 copied · 1 cancelled")
  }

  func testAFolderIsOneAttemptActivityRowAndNotification() async throws {
    var notifications: [UNNotificationRequest] = []
    let store = InMemoryActivityEventSink()
    let owner = UploadActivityOwner(
      store: store, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      notifications: ImagePasteNotificationService(
        client: .init(
          authorization: { .authorized }, requestAuthorization: { true },
          add: { notifications.append($0) }), presentAlert: { _, _ in }),
      resultIsVisible: { _, _ in false }, reveal: { _, _, _ in false },
      revealActivity: { _, _ in true })
    createErrors = ["/dest/docs": .folderExists]
    copyErrors = ["/source/docs/c": .writeFailed]
    let model = makeModel(receive: owner.receive)

    // `b` has grown since it was scanned.
    try await copy(
      [folder("docs", files: ["a", "b", "c", "skip"], links: 1)], in: model, policy: .keepBoth)

    let attempts = Set(observations.compactMap(\.attemptID))
    XCTAssertEqual(attempts.count, 1)
    XCTAssertEqual(Set(model.results.map(\.attemptID)), attempts)
    XCTAssertEqual(observations.filter { $0.phase == .outcome }.count, 1)
    XCTAssertFalse(observations.contains { $0.phase == .finalizing })
    XCTAssertEqual(model.completedCount, 4)
    XCTAssertEqual(model.batchBytes, 28)
    XCTAssertEqual(model.transferred, 28)
    XCTAssertTrue(observations.allSatisfy { $0.batchTransferredBytes <= 28 })
    let counts = "2 copied · 1 skipped · 1 failed · 1 link skipped"
    try await waitUntil { !notifications.isEmpty }
    XCTAssertEqual(notifications.map(\.content.title), ["Folder copy incomplete"])
    XCTAssertEqual(notifications.first?.content.body, "docs (1)\n" + counts)
    var records = try store.recent(limit: 10)
    XCTAssertEqual(records.map(\.draft.summary), ["Folder copy incomplete: docs (1)"])
    XCTAssertEqual(
      records.first?.draft.message,
      counts + ". " + SSHFileUploadError.writeFailed.uploadPickerMessage)

    copyErrors = [:]
    notifications = []
    model.retryFailed()
    try await finish(model)
    try await waitUntil { !notifications.isEmpty }

    XCTAssertEqual(notifications.map(\.content.title), ["Folder copied"])
    records = try store.recent(limit: 10)
    let copied = try XCTUnwrap(records.first { $0.draft.summary == "Folder copied: docs (1)" })
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(copied.draft.message, "1 copied · 1 link skipped")
    XCTAssertEqual(ActivityHistoryEntry(record: copied).retainedRemotePath, "/dest/docs (1)")
  }

  func testFolderFilesAreCapturedWhenCopiedIntoTheirSubfolderOnThisMac() async throws {
    let root = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let inner = root.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
    let nested = inner.appendingPathComponent("a")
    let single = root.appendingPathComponent("b")
    try Data("old".utf8).write(to: nested)
    try Data("loose".utf8).write(to: single)
    var copied: [String] = []
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      copyFile: { source, destination, _, _, _ in
        guard case .local(let file) = source, case .local(let folder) = destination
        else { throw SSHFileUploadError.protocolFailure }
        copied.append("\(file.basename) \(file.size) > \(folder.url.lastPathComponent)")
        return .init(outcome: .uploaded, basename: file.basename, path: "/", bytes: file.size)
      })
    let listed = try await transport.list(.source, endpoint: .local, path: inner.path)
    let entry = try XCTUnwrap(listed.entries.first)
    let looseEntry = try await transport.captureLocalSources([single.path])[0]
    let failures = await transport.prepare(
      source: .local, destination: .local, path: root.path, entries: [looseEntry])
    XCTAssertTrue(failures.isEmpty)
    try Data("changed".utf8).write(to: nested)

    _ = try await transport.copy(looseEntry, to: root.path, inFolder: false)
    _ = try await transport.copy(entry, to: inner.path, inFolder: true)

    XCTAssertEqual(copied, ["b 5 > \(root.lastPathComponent)", "a 7 > docs"])
    try FileManager.default.removeItem(at: nested)
    do {
      _ = try await transport.copy(entry, to: inner.path, inFolder: true)
      XCTFail("Copied a file that is gone")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .sourceUnavailable)
    }
  }

  func testFolderFilesAreQuietOverSSHAndDownloadIntoTheirSubfolder() async throws {
    let root = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("a")
    try Data("bytes".utf8).write(to: local)
    let owner = try await makeSSHOwner(copyBytes: Data("remote".utf8))
    defer { owner.graph.retire() }
    var inventory = owner.inventory
    inventory.ownerMethods = ["files.mkdir"]
    let sessions = try await UploadPickerManagedSession.load(from: inventory, owner: .local)
    let ssh = try XCTUnwrap(sessions.first).option.id
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      managedSSH: sessions)
    _ = try await transport.home(.source, endpoint: ssh)
    _ = try await transport.home(.destination, endpoint: ssh)
    let entry = try await transport.captureLocalSources([local.path])[0]

    _ = await transport.prepare(
      source: .local, destination: ssh, path: "/ssh-home", entries: [entry])
    _ = try await transport.copy(entry, to: "/ssh-home", inFolder: false)
    _ = try await transport.copy(entry, to: "/ssh-home/docs", inFolder: true)

    // Both ends on one owner copy there, without passing the bytes through this Mac.
    let remoteEntry = UploadPickerEntry(
      path: "/ssh-home/from-book.txt", name: "from-book.txt", isDirectory: false, size: 6)
    _ = await transport.prepare(source: ssh, destination: ssh, path: "/ssh-home", entries: [])
    _ = try? await transport.copy(remoteEntry, to: "/ssh-home/docs", inFolder: true)

    let begins = await owner.service.transferBegins
    XCTAssertEqual(begins, ["/ssh-home", "/ssh-home/docs quiet", "/ssh-home/docs quiet"])

    let docs = root.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
    _ = await transport.prepare(source: ssh, destination: .local, path: root.path, entries: [])
    _ = try await transport.copy(remoteEntry, to: docs.path, inFolder: true)

    XCTAssertEqual(
      try Data(contentsOf: docs.appendingPathComponent("from-book.txt")), Data("remote".utf8))
  }

  func testFolderFilesKeepOneDirectoryIdentityPerFolderOnAServer() async throws {
    let root = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("a")
    try Data("bytes".utf8).write(to: local)
    let owner = try await makeSSHOwner()
    defer { owner.graph.retire() }
    let uploads = FolderUploadServer()
    let server = self.server(uploads, inventory: owner.inventory)
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      servers: [server])
    let entry = UploadPickerEntry(path: local.path, name: "a", isDirectory: false, size: 5)

    _ = await transport.prepare(
      source: .local, destination: server.endpoint, path: "/dest", entries: [])
    for directory in ["/dest/docs", "/dest/docs/sub", "/dest/docs"] {
      _ = try await transport.copy(entry, to: directory, inFolder: true)
    }

    let begins = await uploads.begins
    XCTAssertEqual(begins, ["/dest/docs new", "/dest/docs/sub new", "/dest/docs 1"])

    // Files copied at once begin before the folder is known, so the reply is checked too.
    await uploads.replaceFolders()
    do {
      _ = try await transport.copy(entry, to: "/dest/docs", inFolder: true)
      XCTFail("Copied into a replaced folder")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .staleDestination)
    }
  }

  func testFilesCopiedTogetherSendSmallerChunksThanOneFile() async throws {
    let root = try makeTemporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = root.appendingPathComponent("a")
    try Data(count: 600_000).write(to: local)
    let owner = try await makeSSHOwner()
    defer { owner.graph.retire() }
    let uploads = FolderUploadServer()
    let server = self.server(uploads, inventory: owner.inventory)
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      servers: [server])
    let entry = try await transport.captureLocalSources([local.path])[0]
    _ = await transport.prepare(
      source: .local, destination: server.endpoint, path: "/dest", entries: [entry])

    // The second copy runs while the first one, which has sent its data, is finishing.
    _ = try await transport.copy(
      entry, to: "/dest", inFolder: false, policy: .keepBoth, progress: { _ in },
      finalizing: { _ = try? await transport.copy(entry, to: "/dest", inFolder: false) })

    let chunks = await uploads.chunks
    XCTAssertEqual(chunks, [600_000, 262_144, 262_144, 75_712])
  }

  private func server(
    _ uploads: FolderUploadServer, inventory: ManagedSSHCopyInventory
  ) -> UploadPickerServer {
    let client = ServerServiceClient(transport: uploads)
    return UploadPickerServer(
      client: client, identity: ServerIdentity(serverID: "server", epoch: "one"), label: "Server",
      home: "/home", files: ServerFilesService(client: client),
      methods: UploadPickerServer.browseMethods.union(HostFileUpload.hostMethods), terminal: nil,
      managedSSHInventory: inventory, isCurrent: { true })
  }

  private func folder(
    _ name: String, folders: [String] = [], files: [String], links: Int = 0
  ) -> CopyItem {
    let path = "/source/" + name
    return CopyItem(
      entry: UploadPickerEntry(path: path, name: name, isDirectory: true, size: 0),
      contents: CopyFolderContents(
        folders: [path] + folders.map { path + "/" + $0 },
        files: files.map { file(path + "/" + $0) }, bytes: Int64(files.count * 7), links: links,
        hidden: []))
  }

  private func loose(_ name: String) -> CopyItem { CopyItem(entry: file("/source/" + name)) }

  private func file(_ path: String) -> UploadPickerEntry {
    UploadPickerEntry(
      path: path, name: (path as NSString).lastPathComponent, isDirectory: false, size: 7)
  }

  /// A file named `skip` is skipped, and one named `b` turns out to be larger than listed.
  private func makeModel(
    receive: @escaping @MainActor (UploadPickerObservation) -> Void = { _ in }
  ) -> UploadPickerModel {
    let model = UploadPickerModel(
      originWindowID: nil,
      endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: remote, label: "Remote"),
      ]),
      home: { _, _ in "/home" }, list: { _, _, _ in .init([]) },
      create: { _, path in
        self.created.append(path)
        if let error = self.createErrors[path] { throw error }
      },
      prepare: { _, _, _, _ in self.prepareErrors },
      transfer: { file, directory, _, _, progress, finalizing in
        self.onCopy(file)
        if let error = self.copyErrors[file.path] { throw error }
        let bytes: Int64 = file.name == "b" ? 100 : file.size
        await progress(bytes)
        await finalizing()
        self.copies.append("\(file.path) > \(directory)")
        return SSHFileUploadResult(
          outcome: file.name == "skip" ? .skipped : .uploaded, basename: file.name,
          path: directory + "/" + file.name, bytes: bytes)
      })
    model.target.endpoint = remote
    model.observation = {
      self.observations.append($0)
      receive($0)
    }
    return model
  }

  private func copy(
    _ items: [CopyItem], in model: UploadPickerModel,
    policy: SSHFileUploadCollisionPolicy = .replace
  ) async throws {
    XCTAssertNotNil(model.startTransfer(items: items, destination: "/dest", policy: policy))
    try await finish(model)
  }

  private func finish(_ model: UploadPickerModel) async throws {
    try await waitUntil { !model.running }
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<600 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting for picker state")
  }

  private func makeTemporaryFolder() throws -> URL {
    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func makeSSHOwner(copyBytes: Data? = nil) async throws -> (
    service: OwnerPaneService, graph: ForwardedWorkspaceGraph, inventory: ManagedSSHCopyInventory
  ) {
    let pane: PaneContentID = "ssh-pane"
    let tab: WorkspaceTabID = "ssh-tab"
    let identity = ServerIdentity(serverID: "owner", epoch: "one")
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture SSH",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile),
      serverResource: OwnerPaneService.persistedResource(owner: identity))
    let rows = try SessionRestoreFixture.rows(
      workspaceRows: [SessionRestoreFixture.workspaceRow(id: .init("base"), isDefault: true)],
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: pane)],
      tabWorkspaceIDs: [.init("base")],
      panes: [
        SessionRestoreFixture.panePayload(
          id: pane, tabID: tab, kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: context)
      ],
      layouts: [SessionRestoreFixture.layoutPayload(tabID: tab, paneIDs: [pane], slotIDs: ["ssh"])])
    let owner = OwnerPaneService(
      rows: rows, epoch: identity.epoch, readyHelper: true, serverID: identity.serverID,
      copyBytes: copyBytes)
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: identity.epoch)
    let viewState = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: viewState) }
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: viewState, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: HeadlessTerminalRuntimeAdapter(), onWriteFailure: { XCTFail("\($0)") },
      onReconnect: {})
    let inventory = ManagedSSHCopyInventory(
      service: ServerSSHService(client: client), workspaceStore: graph.workspaceStore,
      isCurrent: { true })
    return (owner, graph, inventory)
  }
}

extension UploadPickerTransport {
  fileprivate func copy(
    _ entry: UploadPickerEntry, to directory: String, inFolder: Bool
  ) async throws -> SSHFileUploadResult {
    try await copy(
      entry, to: directory, inFolder: inFolder, policy: .keepBoth, progress: { _ in },
      finalizing: {})
  }
}

/// Accepts server uploads and records their chunk sizes, and each one's folder and the folder identity
/// it was checked against.
private actor FolderUploadServer: ServerServiceTransport {
  private(set) var begins: [String] = []
  private(set) var chunks: [Int] = []
  private var directories: [String] = []
  private var path = ""
  private var size = 0
  private var received = 0

  func replaceFolders() { directories = directories.map { _ in "" } }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    let arguments = try XCTUnwrap(call["payload"] as? [String: Any])
    var result: [String: Any] = ["id": "7f0b2a52-3f0c-4a57-9f5e-0c2c3f6f1d10", "state": "staging"]
    switch method {
    case "files.upload.beginHost":
      let directory = try XCTUnwrap(arguments["directory"] as? String)
      path = directory + "/" + (try XCTUnwrap(arguments["name"] as? String))
      size = try XCTUnwrap(arguments["size"] as? Int)
      received = 0
      let checked = (arguments["destinationIdentity"] as? [String: Int])?["inode"]
      begins.append(directory + " " + (checked.map(String.init) ?? "new"))
      if !directories.contains(directory) { directories.append(directory) }
      let inode = try XCTUnwrap(directories.firstIndex(of: directory)) + 1
      result["destinationIdentity"] = ["device": 1, "inode": inode]
    case "files.upload.append":
      chunks.append(
        try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(arguments["data"] as? String))).count)
      received += chunks.last ?? 0
    case "files.upload.commit":
      result["state"] = "published"
      result["path"] = path
    case "files.upload.release": break
    default: throw ServerServiceError.unsupported
    }
    result["size"] = size
    result["received"] = received
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try XCTUnwrap(call["id"]),
        "identity": try XCTUnwrap(call["identity"]), "revision": 0, "result": result,
      ],
    ])
  }
}
