import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct RemoteToolContextResolverSwiftPMTests {
  let now = Date(timeIntervalSince1970: 100)
  let address = RemoteToolSessionAddress(
    remoteCapabilitySessionID: "session", paneContentID: "pane", connectionGeneration: "connection")

  @Test func precedenceAndLocalIsolation() {
    let result = resolve([registration(.tmux, cwd: "/tmux"), registration(.nvim, cwd: "/nvim")])
    #expect(result.remoteCWD?.path == "/nvim")
    #expect(result.cwdSource == .nvimPlugin)
    #expect(result.localCWD == nil)
    #expect(result.nvim.rpcAddress == nil)
    #expect(result.tmux.socketPath == nil)
    #expect(result.contextTarget.locality == .remote)
    #expect(resolve([registration(.tmux, cwd: "/tmux")]).remoteCWD?.path == "/tmux")
    #expect(resolve([]).remoteCWD?.path == "/shell")
    #expect(resolve([], shell: nil).remoteCWD?.path == "/requested")
  }

  @Test func staleCrossPaneAndWrongSessionCannotSupplyContext() {
    let tool = registration(.nvim, cwd: "/nvim")
    #expect(resolve([tool], receivedAt: now.addingTimeInterval(-15)).cwdSource == .sshRemote)
    #expect(resolve([tool], session: "another").cwdSource == .sshRemote)
    let wrong = RemoteToolRegistration(
      address: .init(
        session: .init(
          remoteCapabilitySessionID: "session", paneContentID: "other",
          connectionGeneration: "connection"), toolKind: .nvim, toolInstanceID: "nvim",
        toolGeneration: 1),
      registrationID: "reg", registrationGeneration: 1, capabilityID: "cap", cwd: "/foreign")
    #expect(resolve([wrong]).cwdSource == .sshRemote)
    #expect(resolve([registration(.nvim, cwd: "/a/../b")]).cwdSource == .sshRemote)
  }

  @Test func equalPathWithDifferentProviderGenerationChangesIdentity() {
    let first = resolve([registration(.nvim, cwd: "/same", generation: 1)])
    let second = resolve([registration(.nvim, cwd: "/same", generation: 2)])
    #expect(first.remoteCWD == second.remoteCWD)
    #expect(first.contextTarget != second.contextTarget)
    let tmux = resolve([registration(.tmux, cwd: "/same")])
    #expect(first.contextTarget != tmux.contextTarget)
  }

  @Test func ambiguousAndInactiveEditorsCannotOverrideShell() {
    let first = registration(.nvim, cwd: "/one")
    let second = RemoteToolRegistration(
      address: .init(
        session: address, toolKind: .nvim,
        toolInstanceID: "another", toolGeneration: 1), registrationID: "other",
      registrationGeneration: 1,
      capabilityID: "other", cwd: "/two", isCurrent: true)
    #expect(resolve([first, second]).cwdSource == .sshRemote)
    let inactive = RemoteToolRegistration(
      address: first.address, registrationID: first.registrationID,
      registrationGeneration: 1, capabilityID: first.capabilityID, cwd: "/inactive",
      isCurrent: false)
    #expect(resolve([inactive]).cwdSource == .sshRemote)
  }

  @Test func shellIdentityIncludesConnectionEvenWithoutBridge() {
    var first = resolve([])
    first.remoteTools = nil
    first.remoteConnectionGeneration = SSHCapabilityConnectionGeneration()
    var second = first
    second.remoteConnectionGeneration = SSHCapabilityConnectionGeneration()
    #expect(first.remoteCWD == second.remoteCWD)
    #expect(first.contextTarget != second.contextTarget)
  }

  @Test func emptyToolProviderExpiryAndRemovalPreserveShellTarget() {
    let fresh = resolve([])
    let expired = resolve([], receivedAt: now.addingTimeInterval(-15))
    var removed = fresh
    removed.remoteTools = nil
    #expect(fresh.contextTarget.cwdSource == .sshRemote)
    #expect(fresh.contextTarget.remoteSession == nil)
    #expect(fresh.contextTarget == expired.contextTarget)
    #expect(fresh.contextTarget == removed.contextTarget)

    let tool = resolve([registration(.nvim, cwd: "/nvim")])
    #expect(tool.contextTarget.remoteSession == address)
    #expect(tool.contextTarget.remoteTool == tool.selectedRemoteTool?.address)
  }

  @Test func liveRegistrationsAreNotRestored() throws {
    let first = resolve([registration(.nvim, cwd: "/nvim")])
    let data = try JSONEncoder().encode(first)
    let restored = try JSONDecoder().decode(ResolvedTerminalContextSnapshot.self, from: data)
    #expect(restored.remoteTools == nil)
    #expect(restored.selectedRemoteTool == nil)
  }

  @Test func providerRemovalClearsRemoteSnapshot() {
    var store = TerminalContextProviderStore()
    store.recordRemoteToolProvider(
      .init(
        address: address, revision: 1,
        registrations: [registration(.nvim, cwd: "/nvim")], receivedAt: now), for: "pane")
    store.removeRecordedProviders(for: "pane")
    #expect(store.snapshot().remoteToolProvider(for: "pane") == nil)
  }

  private func registration(_ kind: RemoteToolKind, cwd: String, generation: UInt64 = 1)
    -> RemoteToolRegistration
  {
    .init(
      address: .init(
        session: address, toolKind: kind, toolInstanceID: kind.rawValue,
        toolGeneration: generation), registrationID: "registration",
      registrationGeneration: generation,
      capabilityID: "capability", cwd: cwd)
  }

  private func resolve(
    _ registrations: [RemoteToolRegistration], shell: String? = "/shell",
    receivedAt: Date? = nil, session: String = "session"
  ) -> ResolvedTerminalContextSnapshot {
    var store = TerminalContextProviderStore()
    store.recordRemoteToolProvider(
      .init(
        address: address, revision: 1,
        registrations: registrations, receivedAt: receivedAt ?? now), for: "pane")
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "server"),
      requestedRemoteCWD: .init(authority: "server", path: "/requested", trust: .requested),
      reportedRemoteCWD: shell.map { .init(authority: "server", path: $0, trust: .reported) },
      remoteCapabilitySessionID: session, remoteCapabilityState: .ready)
    return TerminalContextResolver.resolve(
      pane: .init(
        id: "pane", displayIndex: 1, kind: .sshTerminal,
        sshTerminalContext: context, fallbackTitle: "SSH"),
      workspaceID: "workspace", workspaceTabID: "tab", providers: store.snapshot(), now: now)
  }
}
