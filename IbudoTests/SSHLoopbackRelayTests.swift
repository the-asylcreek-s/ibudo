import Bonsplit
import Darwin
import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// Covers SSH loopback relay target selection on both owner and viewer, `sshPaneID` propagation
/// through browser pane creation/navigation/restore, and reverse-mapping the spare relay port back
/// to the SSH host URL on `browser.set_url`.
@MainActor
final class SSHLoopbackRelayTests: XCTestCase {
  private final class TargetRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _targets: [RelayTarget] = []

    func record(_ target: RelayTarget) {
      lock.withLock { _targets.append(target) }
    }

    var targets: [RelayTarget] { lock.withLock { _targets } }
  }

  private struct ProbeRefused: Error {}

  /// Lists fixed ports for the owner and for any SSH host, once `gate` ends.
  private final class FakePortScanner: LocalPortScanning, @unchecked Sendable {
    private let lock = NSLock()
    private let owner: [UInt16]
    private let ssh: [UInt16]
    private let addresses: [String]
    private var _finished: [PortScanTarget?] = []
    var gate: Task<Void, Never>?

    /// Each port has one server per address.
    init(owner: [UInt16] = [], ssh: [UInt16], addresses: [String] = ["127.0.0.1"]) {
      self.owner = owner
      self.ssh = ssh
      self.addresses = addresses
    }

    var finished: [PortScanTarget?] { lock.withLock { _finished } }

    func scan(_ target: PortScanTarget?) async -> LocalPortSnapshot {
      await gate?.value
      lock.withLock { _finished.append(target) }
      return LocalPortSnapshot(
        status: .ready,
        listeners: (target == nil ? owner : ssh).flatMap { port in
          addresses.map {
            LocalPortListener(port: Int(port), endpoints: [LocalPortEndpoint(address: $0)])
          }
        })
    }
  }

  /// Distinct ports that nothing listened on a moment ago.
  private static func freePorts(_ count: Int) throws -> [UInt16] {
    let probe = LoopbackRelay { _ in throw ProbeRefused() }
    defer { probe.close() }
    // Ports below 1024 cannot be bound, so each of these takes one the system picks.
    return try (1...count).map {
      try probe.localPort(for: .loopback(host: "localhost", port: UInt16($0)))
    }
  }

  private static func isFree(_ port: UInt16) throws -> Bool {
    let probe = LoopbackRelay { _ in throw ProbeRefused() }
    defer { probe.close() }
    return try probe.localPort(for: .loopback(host: "localhost", port: port)) == port
  }

  private static func isReached(
    _ port: UInt16, through paneID: PaneContentID?, by relay: LoopbackRelay
  ) -> Bool {
    relay.reachedPorts().contains { $0.port == port && $0.sshPaneID == paneID?.rawValue }
  }

  /// Gives the SSH pane a connection and a ready remote helper, so its host's ports can be listed.
  private static func connectWithHelper(
    _ paneID: PaneContentID, in store: WorkspaceTabStore, registry: TerminalRuntimeRegistry
  ) throws {
    let tab = try XCTUnwrap(tab(of: paneID, in: store))
    let pane = try XCTUnwrap(tab.paneContents.first { $0.id == paneID })
    try registry.prepareManagedSSHPaneForTesting(pane, in: tab.id, state: "connected")
    try setConnection(.connected, of: paneID, in: store)
    let resource = try XCTUnwrap(registry.managedSSHResource(for: paneID))
    registry.applyManagedSSHConnection(
      try managedSSHTestSnapshot("connected", resource: resource, helperSessionID: "session"),
      for: paneID)
  }

  private static func showPage(
    _ paneID: PaneContentID, in tabStore: WorkspaceTabStore, through store: BrowserRuntimeStore
  ) throws -> BrowserRuntimeHandle {
    let pane = try XCTUnwrap(
      tabStore.tabs.lazy.flatMap(\.paneContents).first { $0.id == paneID })
    return try XCTUnwrap(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID, context: try XCTUnwrap(pane.browserContext))
      ).handle)
  }

  private static func notice(of paneID: PaneContentID, in tabStore: WorkspaceTabStore) -> String? {
    tabStore.tabs.lazy.flatMap(\.paneContents).first { $0.id == paneID }?.browserContext?.portNotice
  }

  private static func takenNotice(_ port: UInt16) -> String {
    "Port \(port) is in use on this Mac, so this page's calls to it don't reach its own host."
  }

  /// The page on screen calls `port` on `localhost`.
  private static func call(_ port: UInt16, from page: BrowserRuntimeHandle) {
    (page.webView as? TestBrowserWebView)?.portCallHandler?(port)
  }

  private static func addPage(
    _ port: UInt16, through sshPane: PaneContentID?, to tabStore: WorkspaceTabStore,
    in tabID: WorkspaceTabID
  ) throws -> PaneContentID {
    guard
      case .created(let paneID) = tabStore.createBrowserPane(
        context: BrowserPaneContext(
          currentURL: URL(string: "http://localhost:\(port)/"), sshPaneID: sshPane), in: tabID)
    else {
      XCTFail("Could not create browser pane")
      throw CancellationError()
    }
    return paneID
  }

  private static func makeRecordingRelay(recorder: TargetRecorder) -> LoopbackRelay {
    LoopbackRelay { target in
      recorder.record(target)
      throw ServerServiceError.remote(code: "relay_forward_failed", message: "")
    }
  }

  private static func makeSSHLaunchIdentity() throws -> SSHPaneLaunchIdentity {
    let now = Date()
    let profile = try SSHProfile(
      displayName: "Remote",
      address: "remote.example",
      authenticationMode: .agentOrDefault,
      createdAt: now,
      updatedAt: now)
    return .profile(
      profileID: profile.id,
      profileRevision: try SSHProfileRevision(1),
      snapshot: try SSHProfileLaunchSnapshot(profile: profile))
  }

  private static func makeRuntime(
    browserWebViewFactory: any BrowserWebViewFactory = TestBrowserWebViewFactory(),
    browserExternalOpenURL: @escaping @MainActor (URL) -> Bool = { _ in true }
  ) throws -> IbudoRuntime {
    let database = try StorageTestFixture.migratedDatabase()
    return try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ssh-relay-ibudo-test.sock"),
      filesServices: .localFixture,
      configuration: nil,
      database: database,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      browserWebViewFactory: browserWebViewFactory,
      browserExternalOpenURL: browserExternalOpenURL)
  }

  private static func addSSHPane(
    to tabStore: WorkspaceTabStore, in tabID: WorkspaceTabID? = nil,
    identity: SSHPaneLaunchIdentity? = nil
  ) throws -> PaneContentID {
    guard
      case .created(let paneID) = tabStore.createSSHTerminalPane(
        launchIdentity: try identity ?? makeSSHLaunchIdentity(), in: tabID)
    else {
      XCTFail("Could not create SSH terminal pane")
      throw CancellationError()
    }
    return paneID
  }

  private static func connectAndDrain(_ port: UInt16) throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ProbeRefused() }
    defer { Darwin.close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    XCTAssertEqual(connected, 0)
    let req = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
    _ = req.withCString { Darwin.write(fd, $0, req.utf8.count) }
    var buf = [UInt8](repeating: 0, count: 1024)
    _ = Darwin.read(fd, &buf, buf.count)
  }

  private static func relayed(
    _ result: RelayedURL, file: StaticString = #filePath, line: UInt = #line
  ) throws -> URL {
    guard case .relayed(let url) = result else {
      XCTFail("Expected a relayed URL, got \(result)", file: file, line: line)
      throw CancellationError()
    }
    return url
  }

  func testOwnerRewritesLoopbackLinkOnlyForSSHPanesAndPicksSSHTarget() async throws {
    let runtime = try Self.makeRuntime()
    let recorder = TargetRecorder()
    let relay = Self.makeRecordingRelay(recorder: recorder)
    defer { relay.close() }
    runtime.loopbackRelay = relay

    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let localPane = try XCTUnwrap(tab.paneContents.first { $0.kind == .terminal }?.id)
    let sshPane = try Self.addSSHPane(to: runtime.workspaceTabStore, in: tab.id)

    // Plain local terminal loopback link stays untouched on the owner.
    XCTAssertEqual(
      runtime.relayedTerminalLink("http://localhost:3123/a", in: localPane), .notNeeded)
    // Non-loopback link in SSH pane stays untouched.
    XCTAssertEqual(
      runtime.relayedTerminalLink("https://example.com:3123/a", in: sshPane), .notNeeded)
    // A closed pane's loopback link must not reach this Mac's own port.
    XCTAssertEqual(
      runtime.relayedTerminalLink("http://localhost:3123/a", in: "closed"), .sshPaneClosed)
    XCTAssertEqual(
      runtime.relayedTerminalLink("https://example.com:3123/a", in: "closed"), .notNeeded)

    let rewrittenURL = try Self.relayed(
      runtime.relayedTerminalLink("http://localhost:3123/a?x=1", in: sshPane))
    let localPort = try XCTUnwrap(
      URLComponents(url: rewrittenURL, resolvingAgainstBaseURL: false)?.port)
    try Self.connectAndDrain(UInt16(localPort))
    try await eventually { recorder.targets.count == 1 }
    XCTAssertEqual(
      recorder.targets, [.ssh(paneID: sshPane.rawValue, host: "localhost", port: 3123)])
  }

  func testPortsPanelTargetsTheTerminalUsedLast() throws {
    let runtime = try Self.makeRuntime()
    let store = runtime.workspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let localPane = try XCTUnwrap(tab.paneContents.first { $0.kind == .terminal }?.id)
    let sshPane = try Self.addSSHPane(to: store, in: tab.id)
    func target() -> PortScanTarget? {
      .lastUsed(in: store, registry: runtime.terminalRuntimeRegistry)
    }

    _ = store.focusPaneContent(sshPane, in: tab.id)
    XCTAssertEqual(target()?.paneID, sshPane)
    guard
      case .created(let browserPane) = store.createBrowserPane(
        context: BrowserPaneContext(), in: tab.id)
    else { return XCTFail("Could not create browser pane") }
    _ = store.focusPaneContent(browserPane, in: tab.id)
    XCTAssertEqual(target()?.paneID, sshPane)
    _ = store.focusPaneContent(localPane, in: tab.id)
    XCTAssertNil(target())
  }

  func testPortsPanelScansAnSSHHostThroughItsReadyHelper() throws {
    let runtime = try Self.makeRuntime()
    let store = runtime.workspaceTabStore
    let registry = runtime.terminalRuntimeRegistry
    let tabID = try XCTUnwrap(store.selectedTab?.id)
    let sshPane = try Self.addSSHPane(to: store, in: tabID)
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.id == sshPane })
    try registry.prepareManagedSSHPaneForTesting(pane, in: tabID, state: "connected")
    try Self.setConnection(.connected, of: sshPane, in: store)
    let waiting = try XCTUnwrap(PortScanTarget.lastUsed(in: store, registry: registry))
    XCTAssertTrue(waiting.connected)
    XCTAssertNil(waiting.sessionID)

    let resource = try XCTUnwrap(registry.managedSSHResource(for: sshPane))
    registry.applyManagedSSHConnection(
      try managedSSHTestSnapshot("connected", resource: resource, helperSessionID: "session"),
      for: sshPane)
    XCTAssertEqual(PortScanTarget.lastUsed(in: store, registry: registry)?.sessionID, "session")
  }

  private static func tab(
    of paneID: PaneContentID, in store: WorkspaceTabStore
  ) -> WorkspaceTabRecord? {
    store.tabs.first { $0.paneContents.contains { $0.id == paneID } }
  }

  /// Writes the connection the server would put on the SSH pane's row.
  private static func setConnection(
    _ state: ServerSSHConnectionSnapshot.State, generation: String = "first",
    of paneID: PaneContentID, in store: WorkspaceTabStore
  ) throws {
    let tab = try XCTUnwrap(tab(of: paneID, in: store))
    var pane = try XCTUnwrap(tab.paneContents.first { $0.id == paneID })
    pane.sshTerminalContext?.serverResource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "one"), connectionID: "connection",
      generation: generation, terminalID: "terminal", profileID: "profile", profileRevision: 1)
    pane.sshTerminalContext?.connection = SSHConnectionRowState(state: state)
    _ = store.replacePaneContent(paneID, with: pane, in: tab.id)
  }

  func testAListedPortRelaysOnlyWhileItsSSHPaneKeepsThatConnection() throws {
    let runtime = try Self.makeRuntime()
    defer { runtime.activeLoopbackRelay?.close() }
    let store = runtime.workspaceTabStore
    let sshPane = try Self.addSSHPane(to: store)
    try Self.setConnection(.connected, of: sshPane, in: store)
    let listed = try XCTUnwrap(
      PortScanTarget.lastUsed(in: store, registry: runtime.terminalRuntimeRegistry))
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:3000"))
    var reported: [String] = []
    let presenter = GestureFailurePresenter { _, message in reported.append(message) }

    try GestureFailurePresenter.$override.withValue(presenter) {
      try Self.setConnection(.disconnected, of: sshPane, in: store)
      XCTAssertEqual(runtime.relayedPortURL(url, target: listed), .failed)
      try Self.setConnection(.connected, generation: "second", of: sshPane, in: store)
      XCTAssertEqual(runtime.relayedPortURL(url, target: listed), .failed)
    }
    XCTAssertNil(runtime.activeLoopbackRelay)
    XCTAssertEqual(reported.first, "This page's port could not be reached from this Mac.")

    try Self.setConnection(.connected, of: sshPane, in: store)
    _ = try Self.relayed(runtime.relayedPortURL(url, target: listed))
  }

  func testListedPortsStayApartOnlyWhenTwoServersShareThem() async throws {
    let port = try Self.freePorts(1)[0]
    for (addresses, listeners) in [(["127.0.0.1"], 1), (["127.0.0.1", "::1"], 2)] {
      let runtime = try RuntimeLaunchBootstrapPortsTests.runtime(
        localPortScanner: FakePortScanner(ssh: [port], addresses: addresses))
      let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
      runtime.loopbackRelay = relay
      defer { relay.close() }
      let store = runtime.workspaceTabStore
      let sshPane = try Self.addSSHPane(to: store, in: try XCTUnwrap(store.selectedTab?.id))
      try Self.connectWithHelper(sshPane, in: store, registry: runtime.terminalRuntimeRegistry)
      let target = try XCTUnwrap(
        PortScanTarget(paneID: sshPane, in: store, registry: runtime.terminalRuntimeRegistry))
      await runtime.portsPanelController.refresh()
      let opened = try ["127.0.0.1", "[::1]"].map {
        try Self.relayed(
          runtime.relayedPortURL(
            try XCTUnwrap(URL(string: "http://\($0):\(port)")), target: target)
        ).port
      }
      XCTAssertEqual(Set(opened).count, listeners)
    }
  }

  func testAListedPortOfAClosedSSHPaneCreatesNoRelayListener() throws {
    let runtime = try Self.makeRuntime()
    let store = runtime.workspaceTabStore
    let sshPane = try Self.addSSHPane(to: store)
    try Self.setConnection(.connected, of: sshPane, in: store)
    let listed = try XCTUnwrap(
      PortScanTarget.lastUsed(in: store, registry: runtime.terminalRuntimeRegistry))
    let tabID = try XCTUnwrap(store.selectedTab?.id)
    _ = store.closePaneContent(sshPane, in: tabID)

    XCTAssertEqual(
      runtime.relayedPortURL(
        try XCTUnwrap(URL(string: "http://127.0.0.1:3000")), target: listed),
      .sshPaneClosed)
    XCTAssertNil(runtime.activeLoopbackRelay)
  }

  func testOpeningLoopbackURLFromSSHPaneSendsSSHPaneIDInPaneCreate() async throws {
    let runtime = try Self.makeRuntime()
    let server = runtime.paneCreateServer
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try Self.addSSHPane(to: runtime.workspaceTabStore, in: tab.id)
    _ = runtime.workspaceTabStore.focusPaneContent(sshPane, in: tab.id)

    let request = ActionRequest(
      id: "browser.open_url", payload: ["url": .string("http://localhost:3000/app")])
    let result = try await runtime.actionDispatcher.dispatchAsync(
      request, context: runtime.currentActionContext())
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))

    let first = try XCTUnwrap(server.browserReceived.first)
    XCTAssertEqual(first.sshPaneID, sshPane.rawValue)
    XCTAssertEqual(first.url, "http://localhost:3000/app")

    // Opening a non-loopback URL from the same SSH pane omits sshPaneID.
    _ = runtime.workspaceTabStore.focusPaneContent(sshPane, in: tab.id)
    let externalRequest = ActionRequest(
      id: "browser.open_url", payload: ["url": .string("https://example.com/")])
    _ = try await runtime.actionDispatcher.dispatchAsync(
      externalRequest, context: runtime.currentActionContext())
    XCTAssertEqual(server.browserReceived.count, 2)
    XCTAssertNil(server.browserReceived[1].sshPaneID)
  }

  func testOwnerBrowserPaneWithSSHPaneIDReportsHostURLNotSpareRelayPort() async throws {
    // Occupy a port so the owner's LoopbackRelay must allocate a spare local port.
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let busyPort = try occupier.localPort(for: .loopback(host: "localhost", port: 1))

    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.makeRuntime(browserWebViewFactory: factory)
    let recorder = TargetRecorder()
    let relay = Self.makeRecordingRelay(recorder: recorder)
    defer { relay.close() }
    runtime.loopbackRelay = relay
    let commands = ServerSessionCommands()
    runtime.sessionCommandsForTesting = commands
    let channel = RecordingCommandChannel.attach(to: commands)

    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = try Self.addSSHPane(to: runtime.workspaceTabStore, in: tab.id)
    let hostURL = try XCTUnwrap(URL(string: "http://localhost:\(busyPort)/start"))
    guard
      case .created(let browserPane) = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: hostURL, sshPaneID: sshPane), in: tab.id)
    else { return XCTFail("Could not create browser pane") }

    let handle = try XCTUnwrap(
      runtime.browserRuntimeStore.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: browserPane,
          context: BrowserPaneContext(currentURL: hostURL, sshPaneID: sshPane))
      ).handle)
    let webView = try XCTUnwrap(factory.webViews.first)
    let loadedURL = try XCTUnwrap(webView.liveNavigationState.currentURL)
    let sparePort = try XCTUnwrap(
      URLComponents(url: loadedURL, resolvingAgainstBaseURL: false)?.port)
    XCTAssertNotEqual(sparePort, Int(busyPort))
    XCTAssertEqual(runtime.relayedURL(loadedURL, sshPaneID: sshPane), .relayed(loadedURL))
    try Self.connectAndDrain(UInt16(sparePort))
    XCTAssertEqual(
      recorder.targets, [.ssh(paneID: sshPane.rawValue, host: "localhost", port: busyPort)])

    // Navigating on the relay port reports the SSH host's port to the server, not the spare port,
    // and preserves sshPaneID on the pane's browserContext.
    let nextRelayURL = "http://localhost:\(sparePort)/next"
    BrowserSharedPageTests.commit(nextRelayURL, on: webView, handle: handle)

    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [
        RecordingCommandChannel.Sent(
          operation: "browser.set_url",
          arguments: ["paneID": browserPane.rawValue, "url": "http://localhost:\(busyPort)/next"])
      ])
    let updatedPane = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first { $0.id == tab.id }?.paneContents.first {
        $0.id == browserPane
      })
    XCTAssertEqual(updatedPane.browserContext?.sshPaneID, sshPane)
    XCTAssertEqual(
      updatedPane.browserContext?.currentURL?.absoluteString, "http://localhost:\(busyPort)/next")
  }

  /// A spelling the relay cannot serve is bound too, so it fails instead of loading this Mac's port.
  func testEveryLoopbackSpellingOpenedFromAnSSHPaneIsBoundToIt() async throws {
    let runtime = try Self.makeRuntime()
    let commands = ServerSessionCommands()
    runtime.sessionCommandsForTesting = commands
    let channel = RecordingCommandChannel.attach(to: commands)
    let sshPane = try Self.addSSHPane(to: runtime.workspaceTabStore)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("http://app.localhost:3000/")]),
      context: runtime.currentActionContext())

    try await eventually { !channel.sentArguments.isEmpty }
    let arguments = try XCTUnwrap(
      JSONSerialization.jsonObject(with: channel.sentArguments[0]) as? [String: Any])
    XCTAssertEqual(
      (arguments["browser"] as? [String: Any])?["sshPaneID"] as? String, sshPane.rawValue)
  }

  func testOpeningAnSSHBrowserPaneExternallyRelaysBeforeItHasAWebView() throws {
    var opened: [URL] = []
    let runtime = try Self.makeRuntime(browserExternalOpenURL: { url in
      opened.append(url)
      return true
    })
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    defer { relay.close() }
    runtime.loopbackRelay = relay
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let busyPort = try occupier.localPort(for: .loopback(host: "localhost", port: 1))
    let tabID = runtime.workspaceTabStore.selectedTabID
    let sshPane = try Self.addSSHPane(to: runtime.workspaceTabStore, in: tabID)
    let hostURL = try XCTUnwrap(URL(string: "http://localhost:\(busyPort)/start"))
    guard
      case .created(let browserPane) = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: hostURL, sshPaneID: sshPane), in: tabID)
    else { return XCTFail("Could not create browser pane") }
    XCTAssertNil(runtime.browserRuntimeStore.handle(for: browserPane))

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "browser.open_externally",
          payload: [
            "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string(browserPane.rawValue),
          ]),
        context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.open_externally")))

    guard case .relayed(let expected) = runtime.relayedURL(hostURL, sshPaneID: sshPane) else {
      return XCTFail("The SSH host's port was not relayed")
    }
    XCTAssertEqual(opened, [expected])
    XCTAssertNotEqual(expected, hostURL)
  }

  func testOwnerRemovingAnSSHPaneRowClosesItsListener() async throws {
    let session = try await StreamHarness()
    try await session.start()
    let peer = try session.peerStore()
    let pane = try Self.addSSHPane(to: peer.selectedTabStore, in: "tab-a")
    guard
      case .created = peer.selectedTabStore.createBrowserPane(
        context: BrowserPaneContext(
          currentURL: URL(string: "http://localhost:3000/"), sshPaneID: pane), in: "tab-a")
    else { return XCTFail("Could not create browser pane") }
    let withSSH = try session.rows(of: peer)
    session.send(session.batch(2, "ssh-open", from: session.rows, to: withSSH))
    try await session.waitForSequence(2)
    XCTAssertTrue(try XCTUnwrap(session.tab("tab-a")).paneContents.contains { $0.id == pane })

    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    session.viewer.loopbackRelay = relay
    defer { relay.close() }
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let busyPort = try occupier.localPort(for: .loopback(host: "localhost", port: 1))
    let port = try relay.localPort(for: .ssh(paneID: pane.rawValue, host: "localhost", port: busyPort))
    XCTAssertNotEqual(port, busyPort)

    _ = peer.selectedTabStore.closePaneContent(pane, in: "tab-a")
    let withoutSSH = try session.rows(of: peer)
    session.send(session.batch(3, "ssh-close", from: withSSH, to: withoutSSH))
    try await session.waitForSequence(3)
    XCTAssertFalse(try XCTUnwrap(session.tab("tab-a")).paneContents.contains { $0.id == pane })
    XCTAssertEqual(try occupier.localPort(for: .loopback(host: "localhost", port: port)), port)

    // The browser pane that is left keeps its host, and opens none of this Mac's ports.
    XCTAssertEqual(
      session.viewer.relayedURL(URL(string: "http://localhost:4000/")!, sshPaneID: pane), .sshPaneClosed)
  }

  func testClosingAnSSHPaneMarksItsPageInAnotherTab() async throws {
    let session = try await StreamHarness()
    try await session.start()
    let peer = try session.peerStore()
    let pane = try Self.addSSHPane(to: peer.selectedTabStore, in: "tab-b")
    let browser = try Self.addPage(through: pane, to: peer.selectedTabStore, in: "tab-a")
    let withSSH = try session.rows(of: peer)
    session.send(session.batch(2, "ssh-open", from: session.rows, to: withSSH))
    try await session.waitForSequence(2)
    let surface = try XCTUnwrap(session.projection.bonsplitSurface(for: "tab-a"))
    XCTAssertEqual(surface.badge(of: browser)?.text, "prod")
    XCTAssertNil(surface.badge(of: browser)?.tone)

    _ = peer.selectedTabStore.closePaneContent(pane, in: "tab-b")
    session.send(session.batch(3, "ssh-close", from: withSSH, to: try session.rows(of: peer)))
    try await session.waitForSequence(3)
    XCTAssertEqual(surface.badge(of: browser)?.text, "prod")
    XCTAssertEqual(surface.badge(of: browser)?.tone, .error)
  }

  static func addPage(
    through sshPane: PaneContentID, to tabStore: WorkspaceTabStore, in tabID: WorkspaceTabID
  ) throws -> PaneContentID {
    guard
      case .created(let paneID) = tabStore.createBrowserPane(
        context: BrowserPaneContext(
          currentURL: URL(string: "http://localhost:3000/"), sshPaneID: sshPane,
          sshLaunchIdentity: .testProfile()), in: tabID)
    else {
      XCTFail("Could not create browser pane")
      throw CancellationError()
    }
    return paneID
  }

  func testSSHPaneIDRoundTripsThroughSessionBrowserPayloadAndRestoreDecoder() throws {
    let identity = try SSHPaneLaunchIdentity.testProfile(address: "192.0.2.10")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: "tab-a", generatedTitle: "Tab 1", focusedPaneID: "pane-browser")
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-browser", tabID: "tab-a", kind: .browser, terminalContext: nil,
          browserContext: BrowserPaneContext(
            currentURL: URL(string: "http://localhost:3000/"), sshPaneID: "ssh-pane-1",
            sshLaunchIdentity: identity))
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-browser"], slotIDs: ["slot-browser"])
      ])
    let decoded = SessionRestoreRowDecoder().decodeRows(rows)
    let pane = try XCTUnwrap(decoded.panes.first { $0.id == "pane-browser" })
    guard case .browser(.restored(let context)) = pane.context else {
      return XCTFail("Expected restored browser context, got \(pane.context)")
    }
    XCTAssertEqual(context.sshPaneID, "ssh-pane-1")
    XCTAssertEqual(context.sshLaunchIdentity, identity)
    XCTAssertEqual(context.currentURL?.absoluteString, "http://localhost:3000/")
  }

  /// A viewer of a workspace with a local terminal, "pane-local", and an SSH pane, "pane-ssh".
  private func makeViewer(
    relay: LoopbackRelay, portScanner: (any LocalPortScanning)? = nil
  ) async throws -> ForwardedWorkspaceGraph {
    try await makeViewerStream(relay: relay, portScanner: portScanner, observes: false).graph
  }

  /// The viewer's graph; with `observes`, it applies the batches the returned stream sends.
  private func makeViewerStream(
    relay: LoopbackRelay, portScanner: (any LocalPortScanning)? = nil, observes: Bool = true
  ) async throws -> ViewerStream {
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: "tab-a", generatedTitle: "Tab 1", focusedPaneID: "pane-local")
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-local", tabID: "tab-a", kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/repo")),
        SessionRestoreFixture.panePayload(
          id: "pane-ssh", tabID: "tab-a", kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SSHTerminalPaneContext(
            launchIdentity: try Self.makeSSHLaunchIdentity())),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-local", "pane-ssh"], slotIDs: ["slot-1", "slot-2"])
      ])
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }

    let owner = OwnerPaneService(rows: rows, liveLayout: true)
    let client = ServerServiceClient(transport: owner)
    let handshake = try await client.handshake()
    let loaded = try await ServerSessionService.loadForwarded(
      client: client, handshake: handshake, expectedEpoch: owner.identity.epoch)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let graph = try ForwardedWorkspaceGraph(
      handshake: handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: adapter, onWriteFailure: { XCTFail("Layout write failed: \($0)") }, onReconnect: {},
      browserWebViewFactory: TestBrowserWebViewFactory(), relay: relay, portScanner: portScanner)
    let sources = StreamSources()
    let stream = try ViewerStream(
      graph: graph, adapter: adapter, owner: owner, sources: sources, identity: owner.identity,
      rows: rows)
    if observes {
      graph.observeLayout(
        loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") },
        streamSource: { sources.make() })
      try await stream.start()
    }
    return stream
  }

  func testAListedPortOfAnOwnerRelaysToTheOwnerOrItsConnectedSSHPane() async throws {
    let recorder = TargetRecorder()
    let relay = Self.makeRecordingRelay(recorder: recorder)
    defer { relay.close() }
    let graph = try await makeViewer(relay: relay)
    defer { graph.retire() }
    let store = graph.workspaceStore.selectedTabStore
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let probe = LoopbackRelay { _ in throw ProbeRefused() }
    let port = try probe.localPort(for: .loopback(host: "localhost", port: 1))
    probe.close()
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))

    _ = store.focusPaneContent("pane-ssh", in: "tab-a")
    try Self.setConnection(.connected, of: "pane-ssh", in: store)
    let listed = try XCTUnwrap(
      PortScanTarget.lastUsed(in: store, registry: graph.terminalRuntimeRegistry))
    try Self.setConnection(.disconnected, of: "pane-ssh", in: store)
    GestureFailurePresenter.$override.withValue(GestureFailurePresenter { _, _ in }) {
      XCTAssertEqual(graph.relayedPortURL(url, target: listed), .failed)
    }
    // Nothing listens on the port, so another relay can still take it.
    XCTAssertEqual(try occupier.localPort(for: .loopback(host: "localhost", port: port)), port)

    try Self.setConnection(.connected, of: "pane-ssh", in: store)
    for target in [listed, nil] {
      let local = try Self.relayed(graph.relayedPortURL(url, target: target))
      try Self.connectAndDrain(UInt16(try XCTUnwrap(local.port)))
    }
    try await eventually { recorder.targets.count == 2 }
    XCTAssertEqual(
      Set(recorder.targets),
      [
        .ssh(paneID: "pane-ssh", host: "localhost", port: port),
        .loopback(host: "localhost", port: port),
      ])
  }

  func testAnSSHPageForwardsItsHostsPortsAndSaysWhichOfItsCallsAreTaken() async throws {
    let ports = try Self.freePorts(3)
    let (page, other) = (ports[0], ports[1])
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let busy = ports[2]
    XCTAssertEqual(try occupier.localPort(for: .loopback(host: "localhost", port: busy)), busy)
    let scanner = FakePortScanner(ssh: [page, other, busy])
    let session = try await StreamHarness(
      browserWebViewFactory: TestBrowserWebViewFactory(), portScanner: scanner)
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    session.viewer.loopbackRelay = relay
    defer { relay.close() }
    try await session.start()
    let peer = try session.peerStore()
    let tabs = peer.selectedTabStore
    let identity = try Self.makeSSHLaunchIdentity()
    // In a tab of their own: these rows carry no connection, so a batch must not rebuild them.
    let firstSSH = try Self.addSSHPane(to: tabs, in: "tab-b", identity: identity)
    let secondSSH = try Self.addSSHPane(to: tabs, in: "tab-b", identity: identity)
    let firstPage = try Self.addPage(page, through: firstSSH, to: tabs, in: "tab-a")
    let secondPage = try Self.addPage(page, through: secondSSH, to: tabs, in: "tab-a")
    let opened = try session.rows(of: peer)
    session.send(session.batch(2, "open", from: session.rows, to: opened))
    try await session.waitForSequence(2)
    let store = session.store.selectedTabStore
    let registry = session.viewer.terminalRuntimeRegistry
    try Self.connectWithHelper(firstSSH, in: store, registry: registry)
    try Self.connectWithHelper(secondSSH, in: store, registry: registry)
    let browsers = session.viewer.browserRuntimeStore

    let first = try Self.showPage(firstPage, in: store, through: browsers)
    try await eventually { Self.isReached(other, through: firstSSH, by: relay) }
    XCTAssertNil(Self.notice(of: firstPage, in: store))
    Self.call(other, from: first)
    Self.call(busy, from: first)
    try await eventually { Self.notice(of: firstPage, in: store) == Self.takenNotice(busy) }

    // The second pane reaches the same host, whose ports the first already brought here.
    let second = try Self.showPage(secondPage, in: store, through: browsers)
    Self.call(other, from: second)
    Self.call(busy, from: second)
    try await eventually { Self.notice(of: secondPage, in: store) == Self.takenNotice(busy) }
    XCTAssertFalse(Self.isReached(other, through: secondSSH, by: relay))

    _ = peer.selectedTabStore.closePaneContent(firstPage, in: "tab-a")
    let withoutFirst = try session.rows(of: peer)
    session.send(session.batch(3, "close-first", from: opened, to: withoutFirst))
    try await session.waitForSequence(3)
    try await eventually { Self.isReached(other, through: secondSSH, by: relay) }

    _ = peer.selectedTabStore.closePaneContent(secondPage, in: "tab-a")
    let withoutPages = try session.rows(of: peer)
    session.send(session.batch(4, "close-second", from: withoutFirst, to: withoutPages))
    try await session.waitForSequence(4)
    XCTAssertTrue(try Self.isFree(other))
    // The page's own port was asked for, so it stays.
    XCTAssertFalse(try Self.isFree(page))
  }

  func testAPortScanThatFinishesTooLateForwardsNothing() async throws {
    let ports = try Self.freePorts(2)
    let (page, other) = (ports[0], ports[1])
    let scanner = FakePortScanner(ssh: [other])
    let factory = TestBrowserWebViewFactory()
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ssh-relay-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      browserWebViewFactory: factory, localPortScanner: scanner)
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    runtime.loopbackRelay = relay
    defer { relay.close() }
    let store = runtime.workspaceTabStore
    let tabID = try XCTUnwrap(store.selectedTab?.id)
    let sshPane = try Self.addSSHPane(to: store, in: tabID)
    try Self.connectWithHelper(sshPane, in: store, registry: runtime.terminalRuntimeRegistry)
    let browserPane = try Self.addPage(page, through: sshPane, to: store, in: tabID)

    // The SSH pane reconnects while the scan runs.
    scanner.gate = Task { try? await Task.sleep(for: .seconds(30)) }
    let handle = try Self.showPage(browserPane, in: store, through: runtime.browserRuntimeStore)
    try Self.setConnection(.connected, generation: "second", of: sshPane, in: store)
    scanner.gate?.cancel()
    try await eventually { scanner.finished.count == 1 }
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(try Self.isFree(other))

    // The page leaves for a public site while the next scan runs.
    scanner.gate = Task { try? await Task.sleep(for: .seconds(30)) }
    runtime.pagePorts.pageLoaded(through: sshPane)
    handle.navigate(to: try XCTUnwrap(URL(string: "https://example.com/")))
    BrowserSharedPageTests.commit(
      "https://example.com/", on: try XCTUnwrap(factory.webViews.first), handle: handle)
    scanner.gate?.cancel()
    try await eventually { scanner.finished.count == 2 }
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(try Self.isFree(other))
  }

  func testForwardsLastAsLongAsAPageOnTheHostIsOpen() async throws {
    let ports = try Self.freePorts(2)
    let (page, other) = (ports[0], ports[1])
    let scanner = FakePortScanner(ssh: [other])
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ssh-relay-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      browserWebViewFactory: TestBrowserWebViewFactory(), localPortScanner: scanner)
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    runtime.loopbackRelay = relay
    defer { relay.close() }
    let store = runtime.workspaceTabStore
    let registry = runtime.terminalRuntimeRegistry
    let tabID = try XCTUnwrap(store.selectedTab?.id)
    let identity = try Self.makeSSHLaunchIdentity()
    let firstSSH = try Self.addSSHPane(to: store, in: tabID, identity: identity)
    let secondSSH = try Self.addSSHPane(to: store, in: tabID, identity: identity)

    // A restored page loads before its host can be scanned.
    let firstPage = try Self.addPage(page, through: firstSSH, to: store, in: tabID)
    let first = try Self.showPage(firstPage, in: store, through: runtime.browserRuntimeStore)
    try Self.connectWithHelper(firstSSH, in: store, registry: registry)
    try await eventually { Self.isReached(other, through: firstSSH, by: relay) }

    // A link that turns into a download names another site for a moment.
    let firstView = try XCTUnwrap(first.webView as? TestBrowserWebView)
    BrowserSharedPageTests.commit("http://localhost:\(page)/", on: firstView, handle: first)
    firstView.metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: firstPage, profileID: .default,
        navigationGeneration: first.navigationGeneration,
        url: URL(string: "https://example.com/file.zip"), title: nil, isLoading: true,
        estimatedProgress: 0.1, canGoBack: false, canGoForward: false, committed: false,
        updatesURL: true))
    XCTAssertTrue(Self.isReached(other, through: firstSSH, by: relay))

    // The second page uses the first one's forward until that page leaves the host.
    try Self.connectWithHelper(secondSSH, in: store, registry: registry)
    let secondPage = try Self.addPage(page, through: secondSSH, to: store, in: tabID)
    let scans = scanner.finished.count
    _ = try Self.showPage(secondPage, in: store, through: runtime.browserRuntimeStore)
    try await eventually { scanner.finished.count > scans }
    XCTAssertFalse(Self.isReached(other, through: secondSSH, by: relay))
    BrowserSharedPageTests.commit("https://example.com/", on: firstView, handle: first)
    try await eventually { Self.isReached(other, through: secondSSH, by: relay) }
  }

  func testAForwardedWorkspacesLocalAndSSHPagesBothForward() async throws {
    let ports = try Self.freePorts(5)
    let (localPage, sshPage, ownerPort, sshPort, busy) =
      (ports[0], ports[1], ports[2], ports[3], ports[4])
    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    XCTAssertEqual(try occupier.localPort(for: .loopback(host: "localhost", port: busy)), busy)
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    defer { relay.close() }
    let scanner = FakePortScanner(owner: [ownerPort], ssh: [sshPort, busy])
    let stream = try await makeViewerStream(relay: relay, portScanner: scanner)
    let graph = stream.graph
    defer { graph.retire() }
    let peer = stream.peer.selectedTabStore
    let local = try Self.addPage(localPage, through: nil, to: peer, in: "tab-a")
    let remote = try Self.addPage(sshPage, through: "pane-ssh", to: peer, in: "tab-a")
    try await stream.sendPeerChange()
    let store = graph.workspaceStore.selectedTabStore
    try Self.connectWithHelper("pane-ssh", in: store, registry: graph.terminalRuntimeRegistry)

    let localHandle = try Self.showPage(local, in: store, through: graph.browser.runtimeStore)
    let remoteHandle = try Self.showPage(remote, in: store, through: graph.browser.runtimeStore)
    try await eventually { Self.isReached(ownerPort, through: nil, by: relay) }
    try await eventually { Self.isReached(sshPort, through: "pane-ssh", by: relay) }
    XCTAssertNil(Self.notice(of: remote, in: store))
    Self.call(busy, from: localHandle)
    Self.call(busy, from: remoteHandle)
    try await eventually { Self.notice(of: remote, in: store) == Self.takenNotice(busy) }
    XCTAssertNil(Self.notice(of: local, in: store))

    _ = peer.createBrowserPane(context: BrowserPaneContext(), in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertEqual(Self.notice(of: remote, in: store), Self.takenNotice(busy))

    BrowserSharedPageTests.commit(
      "https://example.com/",
      on: try XCTUnwrap(localHandle.webView as? TestBrowserWebView), handle: localHandle)
    XCTAssertTrue(try Self.isFree(ownerPort))

    _ = peer.closePaneContent(remote, in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertTrue(try Self.isFree(sshPort))
  }

  func testARowThatConnectsAfterItsHelperStillGetsItsForwards() async throws {
    let ports = try Self.freePorts(2)
    let relay = Self.makeRecordingRelay(recorder: TargetRecorder())
    defer { relay.close() }
    let stream = try await makeViewerStream(
      relay: relay, portScanner: FakePortScanner(ssh: [ports[1]]))
    let graph = stream.graph
    defer { graph.retire() }
    let peer = stream.peer.selectedTabStore
    let page = try Self.addPage(ports[0], through: "pane-ssh", to: peer, in: "tab-a")
    try await stream.sendPeerChange()
    let store = graph.workspaceStore.selectedTabStore
    try Self.connectWithHelper("pane-ssh", in: store, registry: graph.terminalRuntimeRegistry)
    try Self.setConnection(.disconnected, of: "pane-ssh", in: store)
    _ = try Self.showPage(page, in: store, through: graph.browser.runtimeStore)

    let pane = Self.tab(of: "pane-ssh", in: store)?.paneContents.first { $0.id == "pane-ssh" }
    guard case .profile(let profileID, _, _)? = pane?.sshTerminalContext?.launchIdentity else {
      return XCTFail("The SSH pane has no profile")
    }
    let connectionID = UUID().uuidString
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: connectionID,
      generation: UUID().uuidString, terminalID: "ssh-\(connectionID)",
      profileID: profileID.uuidString, profileRevision: 1)
    try await stream.sendPeerChange(editRows: {
      try SessionRestoreFixture.settingConnection(
        $0, paneID: "pane-ssh", resource: resource, state: .init(state: .connected))
    })
    try await eventually { Self.isReached(ports[1], through: "pane-ssh", by: relay) }
  }

  func testViewerPicksLoopbackForLocalPaneAndSSHForSSHPane() async throws {
    let recorder = TargetRecorder()
    let relay = Self.makeRecordingRelay(recorder: recorder)
    defer { relay.close() }
    let graph = try await makeViewer(relay: relay)
    defer { graph.retire() }

    let occupier = LoopbackRelay { _ in throw ProbeRefused() }
    defer { occupier.close() }
    let busyPort = try occupier.localPort(for: .loopback(host: "localhost", port: 1))
    let localURL = try Self.relayed(
      graph.relayedTerminalLink("http://localhost:\(busyPort)/a", in: "pane-local"))
    let sshURL = try Self.relayed(
      graph.relayedTerminalLink("https://localhost:\(busyPort)/b?x=1", in: "pane-ssh"))
    let localPort = try XCTUnwrap(localURL.port)
    let sshPort = try XCTUnwrap(sshURL.port)
    XCTAssertNotEqual(localPort, sshPort)
    XCTAssertNotEqual(localPort, Int(busyPort))
    XCTAssertNotEqual(sshPort, Int(busyPort))
    XCTAssertEqual(graph.relayedURL(localURL), .relayed(localURL))
    XCTAssertEqual(graph.relayedURL(sshURL, sshPaneID: "pane-ssh"), .relayed(sshURL))
    XCTAssertEqual(graph.relayedURL(sshURL, sshPaneID: "closed-ssh"), .sshPaneClosed)

    try Self.connectAndDrain(UInt16(localPort))
    try Self.connectAndDrain(UInt16(sshPort))
    try await eventually { recorder.targets.count == 2 }
    XCTAssertEqual(
      recorder.targets,
      [
        .loopback(host: "localhost", port: busyPort),
        .ssh(paneID: "pane-ssh", host: "localhost", port: busyPort),
      ])
  }
}

@MainActor
extension BonsplitWorkspaceTabSurface {
  /// The host pill on a pane's tab.
  func badge(of paneID: PaneContentID) -> (text: String?, tone: TabStatusTone?)? {
    guard let tabID = tabID(for: paneID) else { return nil }
    return controller.allPaneIds.lazy.flatMap { self.controller.tabs(inPane: $0) }
      .first { $0.id == tabID }.map { ($0.leadingBadge, $0.leadingBadgeTone) }
  }
}
