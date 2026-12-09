import AppKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

/// Routing of a forwarded pane's paste: a managed SSH pane takes the managed route through the owner's transfer request.
@MainActor
struct ForwardedManagedPasteRoutingTests {
  private let pane: PaneContentID = "forwarded-managed"
  private let registry: TerminalRuntimeRegistry
  private let adapter: GhosttyTerminalRuntimeAdapter
  private let board = NSPasteboard.withUniqueName()
  private let requests = RequestLog()

  init() {
    adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(.init(
        socketPath: unreachableLocalServerSocketPath, pinnedServerID: "owner", expectedEpoch: "fixture")),
      makeServerStatusView: { _, _, _ in NSView() })
    registry = TerminalRuntimeRegistry(adapter: adapter)
  }

  private func bind(
    managed: Bool = true, helperReady: Bool = true, transfer: Bool = true,
    methods: Set<String> = HostFileUpload.pasteMethods
  ) throws {
    if managed {
      let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
      registry.sshProcessLifecycleStore.apply(
        .execSucceeded, paneContentID: pane, generation: process.generation)
      registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
      registry.sshRemoteCWDBindings[pane] = .init(
        processGeneration: process.generation, channel: nil,
        launchIdentity: .testProfile(address: "example.invalid"), capabilityEnvironment: [:],
        managedResource: ServerSSHConnectionResource(
          owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
          generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1))
      let generation = SSHCapabilityConnectionGeneration()
      registry.sshRemoteCapabilityGenerations[pane] = generation
      if helperReady {
        let helper = try JSONDecoder().decode(
          ServerSSHHelperSnapshot.self,
          from: Data(#"{"generation":"helper","sessionID":"helper","state":"ready","capabilities":["control","filesystem.transport"]}"#.utf8))
        registry.sshRemoteCapabilitySnapshots[pane] = .init(
          ownerHelper: helper, paneContentID: pane, generation: generation)
      }
    }
    if transfer {
      let requests = requests
      registry.bindManagedSSHTransferRequest { _, _, method, _, _ in
        requests.record(method)
        throw SSHFileUploadError.helperUnavailable
      }
    }
    registry.bindForwardedPaste(
      client: .init(transport: UnreachableTransport()),
      identity: ServerIdentity(serverID: "owner", epoch: "epoch"), methods: methods,
      isCurrent: { _ in true })
  }

  private func paste(_ type: NSPasteboard.PasteboardType = .png) async -> Bool {
    board.setData(Data([137, 80, 78, 71]), forType: type)
    let consumed = adapter.forwardedPasteHandler?(pane, board) == true
    // The upload runs in a task, so give a queued managed paste time to reach the owner.
    for _ in 0..<200 where consumed && requests.methods.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    return consumed
  }

  @Test func managedPaneImageTakesTheManagedRoute() async throws {
    defer { board.releaseGlobally() }
    try bind()
    #expect(await paste())
    #expect(requests.methods.first == "ssh.paste.create")
  }

  /// A viewer has no paste activity or notifications, so a failed managed paste must say so itself.
  @Test(arguments: [false, true])
  func managedPaneFailureReachesTheViewer(rejectedBeforeUpload: Bool) async throws {
    defer { board.releaseGlobally() }
    try bind()
    if rejectedBeforeUpload {
      board.clearContents()
      board.writeObjects([FileManager.default.temporaryDirectory as NSURL])
    } else {
      board.setData(Data([137, 80, 78, 71]), forType: .png)
    }
    var failures = 0
    #expect(registry.captureManagedImagePaste(in: pane, pasteboard: board) { failures += 1 })
    for _ in 0..<200 where failures == 0 { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(failures == 1)
  }

  @Test func managedPaneDoesNotNeedTheShellPasteMethods() async throws {
    defer { board.releaseGlobally() }
    try bind(methods: [])
    #expect(await paste())
    #expect(requests.methods.first == "ssh.paste.create")
  }

  @Test(arguments: [false, true])
  func managedPaneKeepsTheRefusalWhenItCannotBeServed(helperIsMissing: Bool) async throws {
    defer { board.releaseGlobally() }
    try bind(helperReady: !helperIsMissing, transfer: helperIsMissing)
    #expect(await paste() == false)
    #expect(requests.methods.isEmpty)
  }

  @Test func managedPaneTextPasteIsNotConsumed() async throws {
    defer { board.releaseGlobally() }
    try bind()
    board.setString("plain text", forType: .string)
    #expect(adapter.forwardedPasteHandler?(pane, board) == false)
    #expect(requests.methods.isEmpty)
  }

  @Test func ordinaryForwardedShellDoesNotTakeTheManagedRoute() async throws {
    defer { board.releaseGlobally() }
    try bind(managed: false)
    #expect(await paste() == false)
    #expect(requests.methods.isEmpty)
  }
}

private final class RequestLog: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  var methods: [String] { lock.withLock { recorded } }
  func record(_ method: String) { lock.withLock { recorded.append(method) } }
}

private struct UnreachableTransport: ServerServiceTransport {
  func exchange(_ request: Data, timeout _: TimeInterval) async throws -> Data {
    throw CancellationError()
  }
}
