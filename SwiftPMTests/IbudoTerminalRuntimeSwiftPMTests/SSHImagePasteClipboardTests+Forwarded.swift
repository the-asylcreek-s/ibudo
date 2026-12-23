import AppKit
import Foundation
import IbudoCore
import IbudoServices
@testable import IbudoTerminalRuntime
import XCTest

extension SSHImagePasteClipboardTests {
  func testOversizedForwardedTIFFIsRejectedBeforeDecoding() async {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    // An undecodable TIFF must still get the size diagnostic before any decode attempt.
    XCTAssertTrue(board.setData(Data(count: (64 << 20) + 1), forType: .tiff))
    var events: [SSHImagePasteEvent] = []
    state.coordinator.observer = { events.append($0) }

    view.paste(nil)

    XCTAssertEqual(events.map(\.phase), [.captured, .failed])
    XCTAssertEqual(events.last?.diagnosticCode, "image_paste_image_too_large")
    let calls = await fixture.calls
    XCTAssertTrue(calls.isEmpty)
  }

  func testForwardedPasteSaysWhenTheImageCannotBeDecoded() async {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    board.setData(Data([1, 2, 3]), forType: .tiff)

    view.paste(nil)

    XCTAssertEqual(state.failures, ["image_paste_unsupported_image"])
    let calls = await fixture.calls
    XCTAssertTrue(calls.isEmpty)
  }

  func testForwardedFilesOver256MBAreRefusedBeforeUploading() async throws {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
    defer { try? FileManager.default.removeItem(at: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: (256 << 20) + 1)
    try handle.close()
    XCTAssertTrue(board.writeObjects([file as NSURL]))

    view.paste(nil)

    XCTAssertEqual(state.failures, ["file_paste_tooLarge"])
    let calls = await fixture.calls
    XCTAssertTrue(calls.isEmpty)
  }

  func testStalledForwardedUploadBoundsQueueBeforeReadingImageData() async throws {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    var events: [SSHImagePasteEvent] = []
    state.coordinator.observer = { events.append($0) }
    board.setData(Data([137, 80, 78, 71]), forType: .png)
    view.paste(nil)
    try await waitForPaste { await fixture.waitingForSeal }

    let provider = ForwardedImageDataProvider()
    for _ in 0..<8 {
      board.clearContents()
      let item = NSPasteboardItem()
      item.setDataProvider(provider, forTypes: [.png])
      XCTAssertTrue(board.writeObjects([item]))
      view.paste(nil)
    }
    state.coordinator.cancel("origin")
    await fixture.acknowledgeSeal()
    try await waitForPaste { await fixture.aborted }

    XCTAssertEqual(provider.reads, 4)
    XCTAssertEqual(events.filter { $0.phase == .queued }.count, 5)
    XCTAssertEqual(events.filter { $0.diagnosticCode == "image_paste_queue_full" }.count, 4)
    XCTAssertEqual(state.failures.count, 4)
  }

  func testForwardedMenuPasteWaitsForPNGSealAndDeliversRemotePath() async throws {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
    board.setData(png, forType: .png)
    view.paste(nil)
    try await waitForPaste { await fixture.waitingForSeal }
    XCTAssertEqual(state.delivered, [])
    let uploads = await fixture.uploads
    XCTAssertEqual(uploads, ["image.png": png])
    await fixture.acknowledgeSeal()
    try await waitForPaste { !state.delivered.isEmpty }
    XCTAssertEqual(state.delivered, ["'/tmp/owner'\"'\"'s paste/\(fixture.stageID)/image.png'"])
    XCTAssertEqual(state.failures, [])
  }

  func testForwardedCommandVPastesFileURLsInOrderAndTextWinsOverImage() async throws {
    let fixture = ForwardedPasteService()
    let (view, board, state) = makeForwardedPasteView(fixture)
    defer { board.releaseGlobally() }
    let original = IbudoGhosttyTerminalView.hostKeyEquivalentPolicy
    IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = .init { _ in false }
    defer { IbudoGhosttyTerminalView.hostKeyEquivalentPolicy = original }
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false,
        keyCode: 9))
    board.setData(Data([1, 2, 3]), forType: .png)
    board.setString("plain text", forType: .string)
    view.keyDown(with: event)
    XCTAssertEqual(state.consumed, 0)

    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let entries = [("first ' file", Data([200])), ("second", Data([201]))]
    var items: [NSPasteboardItem] = []
    for (index, (name, bytes)) in entries.enumerated() {
      let file = folder.appendingPathComponent(name)
      try bytes.write(to: file)
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: index == 0 ? .URL : .fileURL)
      item.setString("text offered with files", forType: .string)
      items.append(item)
    }
    board.clearContents()
    XCTAssertTrue(board.writeObjects(items))
    view.keyDown(with: event)
    try await waitForPaste { await fixture.waitingForSeal }
    XCTAssertEqual(state.delivered, [])
    let uploads = await fixture.uploads
    XCTAssertEqual(uploads, Dictionary(uniqueKeysWithValues: entries))
    await fixture.acknowledgeSeal()
    try await waitForPaste { !state.delivered.isEmpty }
    let root = "/tmp/owner'\"'\"'s paste/\(fixture.stageID)/"
    XCTAssertEqual(state.delivered, ["'\(root)first '\"'\"' file' '\(root)second'"])
  }

  func testForwardedPasteAbortsAfterStalePaneOrRejectedDelivery() async throws {
    for stalePane in [true, false] {
      let fixture = ForwardedPasteService()
      let (view, board, state) = makeForwardedPasteView(fixture)
      defer { board.releaseGlobally() }
      state.acceptsDelivery = false
      board.setData(Data([137, 80, 78, 71]), forType: .png)
      view.paste(nil)
      try await waitForPaste { await fixture.waitingForSeal }
      state.current = !stalePane
      await fixture.acknowledgeSeal()
      try await waitForPaste { await fixture.aborted }
      XCTAssertEqual(state.delivered.count, stalePane ? 0 : 1)
      if !stalePane { try await waitForPaste { state.failures.count == 1 } }
    }
  }

  func testOlderForwardedPasteRefusesWithoutRPC() async {
    let fixture = ForwardedPasteService()
    let adapter = forwardedPasteTestAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    registry.bindForwardedPaste(
      client: .init(transport: fixture), identity: fixture.identity,
      methods: Set(HostFileUpload.pasteMethods.subtracting(["files.paste.finish"])),
      isDisplayed: { true }, isCurrent: { _ in true }, endsSilently: { _ in false },
      onHiddenFailure: { _ in })
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let view = IbudoGhosttyTerminalView(
      frame: .zero, paneContentID: "origin", adapter: adapter, pasteboard: board)
    board.setData(Data([137, 80, 78, 71]), forType: .png)
    view.paste(nil)
    let calls = await fixture.calls
    XCTAssertTrue(calls.isEmpty)
  }

  /// A viewer can go away while a paste is still tidying up on the owner.
  func testACancelWhileAPasteTidiesUpSaysNothingMore() async throws {
    for delivers in [true, false] {
      let coordinator = SSHImagePasteCoordinator()
      var tidying: CheckedContinuation<Void, Never>?
      var told: [String] = []
      var operation = SSHImagePasteCoordinator.Operation(
        origin: .init(
          paneContentID: "origin", processGeneration: .init(), workspaceTabID: nil, windowID: nil),
        byteCount: 1, fileCount: 1, clipboardMetadata: nil,
        upload: { _, _ in ["/owner/image.png"] },
        cleanup: { _ in
          await withCheckedContinuation { tidying = $0 }
          return true
        },
        isCurrent: { true }, deliver: { _ in delivers }, stagedBatch: true,
        onFailure: { _ in told.append("failed") })
      operation.complete = { await withCheckedContinuation { tidying = $0 } }
      operation.onAbandoned = { _ in told.append("abandoned") }
      coordinator.enqueue(operation)
      try await waitForPaste { tidying != nil }

      coordinator.cancel("origin")
      tidying?.resume()
      try await waitForPaste { !coordinator.isLoading("origin") }

      XCTAssertEqual(told, delivers ? [] : ["abandoned"], "delivers: \(delivers)")
    }
  }

  func testAQueuedPasteLostWhileTheOneBeforeTidiesUpIsReportedOnce() async throws {
    let coordinator = SSHImagePasteCoordinator()
    var tidying: CheckedContinuation<Void, Never>?
    var told: [String] = []
    var delivered: [String] = []
    for name in ["first", "second", "third"] {
      var operation = queuedPaste(
        upload: { "/owner/\(name).png" }, deliver: { delivered.append($0) },
        onFailure: { told.append("\(name) \($0)") })
      operation.complete = { await withCheckedContinuation { tidying = $0 } }
      operation.onAbandoned = { _ in told.append("\(name) abandoned") }
      coordinator.enqueue(operation)
    }
    try await waitForPaste { tidying != nil }

    coordinator.cancel("origin")
    tidying?.resume()
    try await waitForPaste { !coordinator.isLoading("origin") }

    XCTAssertEqual(delivered, ["/owner/first.png"])
    XCTAssertEqual(told, ["second abandoned"])
  }

  func testAnUploadWithNoConfirmedOutcomeCountsAsALostConnection() async throws {
    let coordinator = SSHImagePasteCoordinator()
    var told: [String] = []
    for name in ["first", "second"] {
      var operation = queuedPaste(
        upload: {
          throw SSHFilePasteFailure(cause: SSHFileUploadError.unconfirmed, cleanupFailed: true)
        }, deliver: { _ in }, onFailure: { told.append("\(name) \($0)") })
      operation.onAbandoned = { told.append("\(name) abandoned, lost connection: \($0)") }
      coordinator.enqueue(operation)
    }
    try await waitForPaste { !coordinator.isLoading("origin") }

    XCTAssertEqual(told, ["first abandoned, lost connection: true"])
  }

  private func queuedPaste(
    upload: @escaping @MainActor () throws -> String, deliver: @escaping @MainActor (String) -> Void,
    onFailure: @escaping @MainActor (String) -> Void
  ) -> SSHImagePasteCoordinator.Operation {
    SSHImagePasteCoordinator.Operation(
      origin: .init(
        paneContentID: "origin", processGeneration: .init(), workspaceTabID: nil, windowID: nil),
      byteCount: 1, fileCount: 1, clipboardMetadata: nil,
      upload: { _, _ in [try upload()] }, cleanup: { _ in true }, isCurrent: { true },
      deliver: {
        deliver($0)
        return true
      }, stagedBatch: true, onFailure: onFailure)
  }

  private func makeForwardedPasteView(_ fixture: ForwardedPasteService)
    -> (IbudoGhosttyTerminalView, NSPasteboard, ForwardedPasteTestState)
  {
    let adapter = forwardedPasteTestAdapter()
    let board = NSPasteboard.withUniqueName()
    let state = ForwardedPasteTestState(adapter: adapter)
    let uploader = HostFileUpload(
      client: .init(transport: fixture), identity: fixture.identity, terminalID: "origin")
    let route = ForwardedPaste(upload: uploader, coordinator: state.coordinator)
    adapter.forwardedPasteHandler = { [weak state] pane, board in
      guard let state else { return false }
      let consumed = route.enqueue(
        from: board, pane: pane, attachment: state.attachment,
        isCurrent: { state.current },
        deliver: { state.delivered.append($0); return state.acceptsDelivery },
        onFailure: { state.failures.append($0) })
      if consumed { state.consumed += 1 }
      return consumed
    }
    return (
      IbudoGhosttyTerminalView(frame: .zero, paneContentID: "origin", adapter: adapter, pasteboard: board),
      board, state)
  }

  private func forwardedPasteTestAdapter() -> GhosttyTerminalRuntimeAdapter {
    GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(.init(
        socketPath: unreachableLocalServerSocketPath, pinnedServerID: "owner", expectedEpoch: "fixture")),
      makeServerStatusView: { _, _, _ in NSView() })
  }

  private func waitForPaste(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await condition()) {
      if ContinuousClock.now > deadline {
        struct TimedOut: Error {}
        throw TimedOut()
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

private final class ForwardedImageDataProvider: NSObject, NSPasteboardItemDataProvider {
  private(set) var reads = 0

  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
    reads += 1
    item.setData(Data([137, 80, 78, 71]), forType: type)
  }
}

@MainActor
private final class ForwardedPasteTestState {
  let adapter: GhosttyTerminalRuntimeAdapter
  let coordinator = SSHImagePasteCoordinator()
  let attachment = SSHProcessGeneration()
  var current = true
  var acceptsDelivery = true
  var consumed = 0
  var failures: [String] = []
  var delivered: [String] = []
  init(adapter: GhosttyTerminalRuntimeAdapter) { self.adapter = adapter }
}

private actor ForwardedPasteService: ServerServiceTransport {
  nonisolated let identity = ServerIdentity(serverID: "owner", epoch: "fixture")
  nonisolated let stageID = UUID().uuidString
  private var directory: String { "/tmp/owner's paste/" + stageID }
  private var seal: CheckedContinuation<Void, Never>?
  var waitingForSeal: Bool { seal != nil }
  private var name = ""
  private var size = 0
  private var input = Data()
  private var id = UUID().uuidString
  private(set) var uploads: [String: Data] = [:]
  private(set) var calls: [String] = []
  private(set) var aborted = false

  func acknowledgeSeal() {
    seal?.resume()
    seal = nil
  }

  func exchange(_ request: Data, timeout _: TimeInterval) async throws -> Data {
    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(frame["service"] as? [String: Any])
    let owner = ["serverID": identity.serverID, "epoch": identity.epoch]
    let method = try XCTUnwrap(call["method"] as? String)
    if method != "server.info" {
      XCTAssertEqual(call["identity"] as? [String: String], owner)
      calls.append(method)
    }
    let fields = try XCTUnwrap(call["payload"] as? [String: Any])
    var reply: [String: Any] = [:]
    switch method {
    case "server.info":
      reply = ["hostname": identity.serverID, "home": "/", "os": "darwin", "methods": []]
    case "files.paste.begin":
      XCTAssertEqual(fields["terminalID"] as? String, "origin")
      reply = ["id": stageID, "directory": directory, "state": "staging"]
    case "files.upload.begin":
      XCTAssertEqual(fields["terminalID"] as? String, "origin")
      XCTAssertEqual(fields["stageID"] as? String, stageID)
      XCTAssertNil(fields["directory"])
      id = UUID().uuidString
      name = try XCTUnwrap(fields["name"] as? String)
      size = try XCTUnwrap(fields["size"] as? Int)
      input = Data()
    case "files.upload.append":
      XCTAssertEqual(fields["id"] as? String, id)
      XCTAssertEqual(fields["offset"] as? Int, input.count)
      input.append(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fields["data"] as? String))))
    case "files.upload.commit":
      XCTAssertEqual(fields["id"] as? String, id)
      XCTAssertEqual(input.count, size)
      uploads[name] = input
      reply = ["state": "published", "path": directory + "/" + name]
    case "files.upload.release": break
    case "files.paste.finish":
      XCTAssertEqual(fields["id"] as? String, stageID)
      if fields["disposition"] as? String == "keep" {
        await withCheckedContinuation { seal = $0 }
        reply = ["id": stageID, "state": "sealed"]
      } else {
        XCTAssertEqual(fields["disposition"] as? String, "abort")
        aborted = true
        reply = ["id": stageID, "state": "aborted"]
      }
    default: throw ServerServiceError.unsupported
    }
    if method.hasPrefix("files.upload.") {
      let receipt: [String: Any] = [
        "id": id, "state": "staging", "size": size, "received": input.count,
      ]
      reply.merge(receipt, uniquingKeysWith: { first, _ in first })
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service", "service": [
        "version": 1, "id": try XCTUnwrap(call["id"]), "identity": owner, "revision": 0,
        "result": reply,
      ],
    ])
  }
}
