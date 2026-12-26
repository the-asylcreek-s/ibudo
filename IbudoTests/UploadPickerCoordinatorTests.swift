import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class UploadPickerCoordinatorTests: XCTestCase {
  func testForwardedWorkspaceRequiresSharedPickerBinding() async throws {
    let rows = try SessionRestoreFixture.bootstrappedRows()
    let owner = OwnerPaneService(rows: rows)
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: owner.identity.epoch)
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: HeadlessTerminalRuntimeAdapter(), onWriteFailure: { XCTFail("\($0)") },
      onReconnect: {})
    defer { graph.retire() }
    graph.isDisplayed = true
    let action = ActionRequest(id: "ssh.upload_files")
    XCTAssertTrue(graph.actionRegistry.contains(id: action.id))
    if case .unavailable = graph.dispatch(action) {
    } else {
      XCTFail("A graph without a picker binding accepted a copy action")
    }
    let requests = await owner.methods
    XCTAssertFalse(requests.contains(where: { $0.hasPrefix("files.upload.") }))
  }

  func testHeadlessCaptureFeedsPrepareAndCopiesBytes() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let input = folder.appendingPathComponent("source.txt")
    let expected = Data("headless transfer".utf8)
    try expected.write(to: input)
    var copied = Data()
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      copyFile: { source, _, _, _, _ in
        guard case .local(let file) = source else { throw SSHFileUploadError.sourceUnavailable }
        copied = try Data(contentsOf: file.url)
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.basename, path: "/remote/source.txt",
          bytes: Int64(copied.count))
      })
    let entries = try await transport.captureLocalSources([input.path])
    let failures = await transport.prepare(
      source: .local, destination: .local, path: folder.path, entries: entries)
    XCTAssertTrue(failures.isEmpty)
    let result = try await transport.copy(
      try XCTUnwrap(entries.first), to: folder.path, inFolder: false, policy: .keepBoth,
      progress: { _ in }, finalizing: {})
    XCTAssertEqual(copied, expected)
    XCTAssertEqual(result.bytes, Int64(expected.count))
  }

  func testLocalListingReportsLinksAndKeepsUnreadableFiles() async throws {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let locked = folder.appendingPathComponent("locked")
    try Data("secret".utf8).write(to: locked)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("link"), withDestinationURL: locked)
    try Data().write(to: folder.appendingPathComponent("Icon\r"))
    let files = UploadPickerLocalFiles()
    let listing = try await files.list(folder.path)
    XCTAssertEqual(listing.links, ["link"])
    XCTAssertEqual(listing.omitted, ["Icon\r"])
    XCTAssertEqual(listing.entries.map(\.name), ["locked"])
    XCTAssertEqual(listing.entries.map(\.size), [6])
    do {
      _ = try await files.source(try XCTUnwrap(listing.entries.first).path)
      XCTFail("An unreadable file must not be captured")
    } catch SSHFileUploadError.sourceUnavailable {}
  }

  func testNewBatchRecapturesChangedLocalFileThroughModelReset() async throws {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("same.txt")
    try Data("old".utf8).write(to: url)
    let files = UploadPickerLocalFiles()
    let first = try await files.list(folder.path)
    let sourcePath = try XCTUnwrap(first.entries.first).path
    let oldSource = try await files.source(sourcePath)
    var sizes: [Int64] = []
    let model = UploadPickerModel(
      originWindowID: nil, endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: .remote("managed"), label: "Managed"),
      ]), home: { _, _ in "/remote" },
      list: { _, endpoint, path in
        endpoint == .local ? try await files.list(path) : .init([])
      },
      resetSources: { await files.reset() },
      transfer: { entry, destination, _, _, _, _ in
        let source = try await files.source(entry.path)
        sizes.append(source.size)
        return SSHFileUploadResult(
          outcome: .uploaded, basename: source.basename,
          path: destination + "/" + source.basename, bytes: source.size)
      })
    model.source.root = folder.path
    model.chooseDestination(.remote(PaneContentID("managed")))
    for _ in 0..<100 where model.target.children["/remote"] == nil { await Task.yield() }
    model.toggle(try XCTUnwrap(first.entries.first))
    model.upload()
    for _ in 0..<100 where model.running { await Task.yield() }
    try Data("changed contents".utf8).write(to: url)
    _ = try await files.list(folder.path)
    let retainedSource = try await files.source(sourcePath)
    XCTAssertEqual(retainedSource, oldSource)
    await model.uploadMore()
    for _ in 0..<1000 where model.source.children[folder.path] == nil { await Task.yield() }
    let refreshed = try XCTUnwrap(model.source.children[folder.path]?.first)
    let newSource = try await files.source(sourcePath)
    XCTAssertNotEqual(oldSource, newSource)
    XCTAssertEqual(refreshed.size, 16)
    model.toggle(refreshed)
    model.upload()
    for _ in 0..<100 where model.running { await Task.yield() }
    XCTAssertEqual(sizes, [3, 16])
  }

  func testUnavailableExplicitTargetDoesNotFallBackToFocusedPane() async throws {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    let target = try XCTUnwrap(
      UploadPickerTarget(
        request: ActionRequest(
          id: "ssh.upload_files",
          payload: [
            "pane_id": .string("represented"), "profile_id": .string(UUID().uuidString),
            "destination": .string("/project"),
          ])))
    let context = ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: PaneContentID("focused"), index: 0, kind: .terminal, title: "Focused"))
    let coordinator = UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    var finished = false
    await coordinator.present(
      context: context, parent: parent,
      origin: UploadPickerOrigin(owner: .local, pane: context.deliveryTargetPane,
        explicitPane: target.paneID, profileID: target.profileID, folder: target.destination),
      finishFocus: { finished = true })
    XCTAssertNil(coordinator.panel)
    XCTAssertTrue(finished)
    XCTAssertEqual(target.paneID, PaneContentID("represented"))
    XCTAssertEqual(target.destination, "/project")
    XCTAssertNil(
      UploadPickerTarget(
        request: ActionRequest(
          id: "ssh.upload_files", payload: ["pane_id": .string("represented")])))
  }

  func testNativeSheetOwnsModalRouteAndRestoresResponder() async throws {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
    parent.contentView?.addSubview(input)
    parent.makeKeyAndOrderFront(nil)
    parent.makeFirstResponder(input)
    let coordinator = UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    var restored = false
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent,
      origin: UploadPickerOrigin(owner: .local, pane: nil), finishFocus: { restored = true })
    let panel = try XCTUnwrap(coordinator.panel)
    XCTAssertTrue(parent.attachedSheet === panel)
    XCTAssertTrue(coordinator.isVisible)
    XCTAssertTrue(coordinator.reveal(pickerID: try XCTUnwrap(coordinator.model).id))
    XCTAssertFalse(coordinator.reveal(pickerID: UUID()))
    XCTAssertFalse(
      coordinator.reveal(pickerID: try XCTUnwrap(coordinator.model).id, batchID: UUID()))
    XCTAssertFalse(
      coordinator.reveal(pickerID: try XCTUnwrap(coordinator.model).id, attemptID: UUID()))
    let model = try XCTUnwrap(coordinator.model)
    XCTAssertTrue(coordinator.reveal(pickerID: model.id, batchID: model.batchID))
    coordinator.close()
    for _ in 0..<100 where coordinator.panel != nil { await Task.yield() }
    XCTAssertTrue(restored)
    XCTAssertNil(coordinator.model)
    parent.orderOut(nil)
  }

  func testExternalSheetDismissalCleansReferencesAndAllowsFreshPicker() async throws {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.makeKeyAndOrderFront(nil)
    let coordinator = UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent,
      origin: UploadPickerOrigin(owner: .local, pane: nil))
    let firstID = try XCTUnwrap(coordinator.model).id
    parent.endSheet(try XCTUnwrap(coordinator.panel))
    for _ in 0..<100 where coordinator.panel != nil { await Task.yield() }
    XCTAssertNil(coordinator.panel)
    await coordinator.present(
      context: ActionContextSnapshot(), parent: parent,
      origin: UploadPickerOrigin(owner: .local, pane: nil))
    XCTAssertNotEqual(coordinator.model?.id, firstID)
    await coordinator.shutdown()
    for _ in 0..<100 where coordinator.panel != nil { await Task.yield() }
    parent.orderOut(nil)
  }

  func makeParent() -> NSWindow {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.makeKeyAndOrderFront(nil)
    return parent
  }

  func makeCoordinator() -> UploadPickerCoordinator {
    let coordinator = UploadPickerCoordinator(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    var pendingCompletion: (@MainActor () -> Void)?
    coordinator.beginSheetForTesting = { _, _, completion in
      pendingCompletion = completion
    }
    coordinator.endSheetForTesting = { _, _ in
      let completion = pendingCompletion
      pendingCompletion = nil
      completion?()
    }
    return coordinator
  }
}
