import AppKit
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class UploadPickerNewFolderTests: XCTestCase {
  private let remote = UploadPickerEndpoint.remote(PaneContentID("remote"))
  private let file = UploadPickerEntry(path: "/source/a", name: "a", isDirectory: false, size: 7)
  private let folders = ["/dest/sub", "/dest/sub/inner"].map {
    UploadPickerEntry(
      path: $0, name: ($0 as NSString).lastPathComponent, isDirectory: true, size: 0)
  }
  private var created: [String] = []
  private var listed: [String] = []
  private var createError: SSHFileUploadError?
  private var holdsCreate = false
  private var heldCreate: CheckedContinuation<Void, Never>?

  func testCreateExpandsTheDestinationThenSelectsAndListsTheNewFolder() async throws {
    let model = makeModel()
    let target = model.target
    try await open(target, at: "/dest")
    target.expand("/dest/sub")
    target.expand("/dest/sub")
    try await waitUntil { target.children["/dest/sub"] != nil }
    XCTAssertFalse(target.expanded.contains("/dest/sub"))

    target.beginFolder()
    XCTAssertEqual(target.newFolder?.parent, "/dest/sub")
    XCTAssertEqual(target.newFolder?.name, "untitled folder")
    XCTAssertTrue(target.expanded.contains("/dest/sub"))
    target.expand("/dest/other")
    XCTAssertEqual(target.folder, "/dest/sub")
    target.newFolder?.name = "new"
    // Expanding reloads the folder; let that finish before counting the reloads after creation.
    await settle()
    listed = []
    target.createFolder()
    try await waitUntil { target.children["/dest/sub/new"] != nil }

    XCTAssertEqual(created, ["/dest/sub/new"])
    XCTAssertNil(target.newFolder)
    XCTAssertEqual(target.folder, "/dest/sub/new")
    XCTAssertTrue(target.expanded.contains("/dest/sub/new"))
    XCTAssertEqual(listed.sorted(), ["/dest/sub", "/dest/sub/new"])
  }

  func testTakenNameKeepsTheRowWithItsMessageUntilTyping() async throws {
    let model = makeModel()
    let target = model.target
    try await open(target, at: "/dest")
    for (error, message) in [
      (SSHFileUploadError.folderExists, SSHFileUploadError.folderExists.uploadPickerMessage),
      (.invalidDestination, "This name cannot be used. Choose another name."),
    ] {
      createError = error
      target.beginFolder()
      target.createFolder()
      try await waitUntil { target.newFolder?.error != nil }
      XCTAssertEqual(target.newFolder?.error, message)
      XCTAssertEqual(target.newFolder?.creating, false)
      XCTAssertEqual(target.folder, "/dest")
      target.newFolder?.name = "other"
      XCTAssertNil(target.newFolder?.error)
      target.cancelFolder()
    }
  }

  func testInvalidNamesNeverReachTheEndpoint() async throws {
    let model = makeModel()
    let target = model.target
    try await open(target, at: "/dest")
    target.beginFolder()
    for (name, message) in [
      ("", "Enter a folder name."), (".", "Enter a folder name."), ("..", "Enter a folder name."),
      ("a/b", "Use a name without “/”."),
    ] {
      target.newFolder?.name = name
      target.createFolder()
      XCTAssertEqual(target.newFolder?.error, message, name)
      XCTAssertEqual(target.newFolder?.creating, false, name)
    }
    await settle()
    XCTAssertEqual(created, [])
  }

  func testACreateThatFinishesAfterTheDestinationChangedIsIgnored() async throws {
    holdsCreate = true
    let changes: [(UploadPickerBrowser) -> Void] = [
      { $0.navigate("/elsewhere") }, { $0.choose(self.remote) }, { $0.root = "/typed" },
    ]
    for failure in [nil, SSHFileUploadError.folderExists] {
      for change in changes {
        createError = failure
        let model = makeModel()
        let target = model.target
        try await open(target, at: "/dest")
        target.beginFolder()
        target.createFolder()
        try await waitUntil { heldCreate != nil }
        change(target)
        XCTAssertNil(target.newFolder)
        await settle()
        let folder = target.folder
        heldCreate?.resume()
        heldCreate = nil
        await settle()
        XCTAssertNil(target.newFolder)
        XCTAssertEqual(target.folder, folder)
        XCTAssertFalse(target.expanded.contains("/dest/untitled folder"))
      }
    }
  }

  func testNamingNeedsTheChosenFolderInTheTree() async throws {
    let target = makeModel().target
    try await open(target, at: "/other")
    target.navigate("/dest/")
    try await waitUntil { target.children["/dest"] != nil }
    for path in ["/dest/sub", "/dest/sub/inner"] {
      target.expand(path)
      try await waitUntil { target.children[path] != nil }
    }
    XCTAssertTrue(target.canBeginFolder)
    target.expanded.remove("/dest/sub")
    XCTAssertFalse(target.canBeginFolder)
    target.expanded.insert("/dest/sub")
    target.root = "/other"
    XCTAssertFalse(target.canBeginFolder)
    target.root = "/dest"
    XCTAssertTrue(target.canBeginFolder)
  }

  func testTheChosenFolderStaysListedWhenAFilterHidesIt() {
    let target = makeModel().target
    let hidden = UploadPickerEntry(path: "/dest/.new", name: ".new", isDirectory: true, size: 0)
    target.children = ["/dest": [hidden]]
    for (folder, count) in [("/dest", 0), ("/dest/.new", 1), ("/dest/.new/sub", 1), ("/dest/.newer", 0)] {
      target.folder = folder
      XCTAssertEqual(target.visibleDestinations("/dest").count, count, folder)
    }
  }

  func testCopyIsUnavailableWhileNaming() async throws {
    let model = makeModel()
    try await open(model.target, at: "/dest")
    model.source.endpoint = remote
    model.selected = [file.path: file]
    XCTAssertTrue(model.canUpload)
    model.target.beginFolder()
    XCTAssertFalse(model.canUpload)
    model.target.cancelFolder()
    XCTAssertTrue(model.canUpload)
  }

  func testNamingKeysDoNotReachTheSheetButtons() async throws {
    createError = .folderExists
    let model = makeModel()
    var closes = 0
    model.close = { closes += 1 }
    try await open(model.target, at: "/dest")
    model.source.endpoint = remote
    model.selected = [file.path: file]
    let window = NSPanel(
      contentRect: NSRect(x: -5000, y: -5000, width: 920, height: 620), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: UploadPickerView(model: model))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    var editor: NSTextView? { window.firstResponder as? NSTextView }
    func nameIsSelected() -> Bool {
      editor?.string == "untitled folder" && editor?.selectedRange().length == 15
    }

    func beginNaming() async throws {
      try await waitUntil {
        press("n", code: 45, modifiers: [.command, .shift], in: window)
        return model.target.newFolder != nil
      }
      try await waitUntil { nameIsSelected() }
    }
    try await beginNaming()

    press("\r", code: 36, in: window)
    try await waitUntil { model.target.newFolder?.error != nil && nameIsSelected() }
    XCTAssertEqual(created, ["/dest/untitled folder"])
    XCTAssertFalse(model.running)

    press("x", code: 7, in: window)
    try await waitUntil { model.target.newFolder?.name == "x" }
    press("\u{1b}", code: 53, in: window)
    try await waitUntil { model.target.newFolder == nil }
    try await beginNaming()
    window.makeFirstResponder(nil)
    press("\u{1b}", code: 53, in: window)
    try await waitUntil { model.target.newFolder == nil }
    XCTAssertEqual(closes, 0)

    try await waitUntil {
      press("\u{1b}", code: 53, in: window)
      return closes > 0
    }
  }

  func testOwnersWithoutFolderCreationSayWhy() async throws {
    let update = "Update ibùdó on this server to create folders."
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
      rows: rows, epoch: identity.epoch, readyHelper: true, serverID: identity.serverID)
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: identity.epoch)
    let viewState = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: viewState, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: HeadlessTerminalRuntimeAdapter(), onWriteFailure: { XCTFail("\($0)") },
      onReconnect: {})
    defer {
      graph.retire()
      try? FileManager.default.removeItem(at: viewState)
    }
    // Like this Mac's inventory, this one has to ask the server what it advertises.
    var inventory = ManagedSSHCopyInventory(
      service: ServerSSHService(client: client), workspaceStore: graph.workspaceStore,
      isCurrent: { true })

    let asked = try await UploadPickerManagedSession.load(from: inventory, owner: .local)
    XCTAssertEqual(asked.map(\.option.foldersDisabledReason), [update])
    inventory.ownerMethods = ["files.mkdir"]
    let told = try await UploadPickerManagedSession.load(from: inventory, owner: .local)
    XCTAssertEqual(told.map(\.option.foldersDisabledReason), [nil])

    let owners: [(methods: Set<String>, reason: String?)] = [(["files.mkdir"], nil), ([], update)]
    for (methods, reason) in owners {
      let server = UploadPickerServer(
        client: client, identity: identity, label: "Server", home: "/home",
        files: ServerFilesService(client: client), methods: methods, terminal: nil,
        managedSSHInventory: inventory, isCurrent: { true })
      XCTAssertEqual(server.option.foldersDisabledReason, reason)
    }
  }

  func testTransportCreatesFoldersOnThisMac() async throws {
    let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()))
    let path = folder.appendingPathComponent("new").path

    try await transport.createFolder(endpoint: .local, path: path)

    let listing = try await transport.list(.destination, endpoint: .local, path: folder.path)
    XCTAssertEqual(listing.entries.map(\.path), [path])
    XCTAssertEqual(listing.entries.map(\.isDirectory), [true])
    do {
      try await transport.createFolder(endpoint: .local, path: path)
      XCTFail("Created over an existing folder")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .folderExists)
    }
  }

  private func makeModel() -> UploadPickerModel {
    UploadPickerModel(
      originWindowID: nil,
      endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: remote, label: "Remote"),
      ]),
      home: { _, _ in "/home" },
      list: { _, _, path in
        self.listed.append(path)
        return .init(self.folders.filter { ($0.path as NSString).deletingLastPathComponent == path })
      },
      create: { _, path in
        self.created.append(path)
        if self.holdsCreate { await withCheckedContinuation { self.heldCreate = $0 } }
        if let error = self.createError { throw error }
      },
      transfer: { _, _, _, _, _, _ in throw SSHFileUploadError.protocolFailure })
  }

  private func open(_ browser: UploadPickerBrowser, at path: String) async throws {
    browser.navigate(path)
    try await waitUntil { browser.children[path] != nil }
  }

  /// The order AppKit offers a key to the sheet: its key equivalents first, then the responder chain.
  private func press(
    _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
  ) {
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code)
    else { return XCTFail("No key event") }
    if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
  }

  private func settle() async { for _ in 0..<100 { await Task.yield() } }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<600 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting for picker state")
  }
}
