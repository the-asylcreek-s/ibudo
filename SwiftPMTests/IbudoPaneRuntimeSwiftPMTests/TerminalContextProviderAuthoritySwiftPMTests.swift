import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct TerminalContextProviderAuthoritySwiftPMTests {
  private let now = Date(timeIntervalSince1970: 100)

  @Test func unrelatedProviderChangesLeaveLocalAuthorityUnchanged() {
    var store = TerminalContextProviderStore()
    let initial = resolve(store, paneID: "local")
    store.recordRemoteToolProvider(remote(revision: 1), for: "remote")
    #expect(store.generation > 0)
    #expect(resolve(store, paneID: "local") == initial)

    store.recordTmuxProvider(tmux(cwd: "/other"), for: "other")
    store.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/nvim", instanceID: "nvim-1"),
      for: "other"
    )
    store.removeRecordedProviders(for: "other")
    store.recordRemoteToolProvider(nil, for: "remote")
    #expect(resolve(store, paneID: "local") == initial)
  }

  @Test func owningPaneChangesAndRemovalInvalidateAuthority() {
    var store = TerminalContextProviderStore()
    let initial = resolve(store, paneID: "local")
    store.recordRemoteToolProvider(remote(revision: 1, pane: "local", cwd: "/first"), for: "local")
    let first = resolve(store, paneID: "local")
    #expect(first.providerGeneration != initial.providerGeneration)
    #expect(first.localCWD == "/first")
    store.recordRemoteToolProvider(remote(revision: 2, pane: "local", cwd: "/second"), for: "local")
    let second = resolve(store, paneID: "local")
    #expect(second.providerGeneration != first.providerGeneration)
    #expect(second.localCWD == "/second")
    store.removeRecordedProviders(for: "local")
    let removed = resolve(store, paneID: "local")
    #expect(removed.providerGeneration != second.providerGeneration)
    #expect(removed.localCWD == "/shell")
  }

  @Test func remoteTransportRefreshPreservesAuthorityAndRenewsFreshness() {
    var store = TerminalContextProviderStore()
    store.recordRemoteToolProvider(remote(revision: 1), for: "remote")
    let initial = resolve(store, paneID: "remote", remotePane: true).providerGeneration
    let generation = store.generation
    let refreshedAt = now.addingTimeInterval(10)
    store.recordRemoteToolProvider(remote(revision: 2, receivedAt: refreshedAt), for: "remote")
    #expect(resolve(store, paneID: "remote", remotePane: true).providerGeneration == initial)
    #expect(store.generation == generation)
    let latest = store.snapshot().remoteToolProvider(for: "remote")
    #expect(latest?.revision == 2)
    #expect(latest?.receivedAt == refreshedAt)
    #expect(latest?.isFresh(at: now.addingTimeInterval(20)) == true)
    #expect(latest?.isFresh(at: now.addingTimeInterval(26)) == false)

    store.recordRemoteToolProvider(remote(revision: 3, cwd: "/changed"), for: "remote")
    let changed = resolve(store, paneID: "remote", remotePane: true).providerGeneration
    #expect(changed != initial)
    store.recordRemoteToolProvider(remote(revision: 1, connection: "reconnected", cwd: "/changed"), for: "remote")
    #expect(resolve(store, paneID: "remote", remotePane: true).providerGeneration != changed)
  }

  private func resolve(
    _ store: TerminalContextProviderStore, paneID: PaneContentID, remotePane: Bool = false
  ) -> ResolvedTerminalContextSnapshot {
    let pane = PaneContentRecord(
      id: paneID, displayIndex: 1, kind: remotePane ? .sshTerminal : .terminal,
      terminalContext: remotePane ? nil : TerminalPaneContext(requestedCWD: "/shell", reportedCWD: "/shell"),
      fallbackTitle: "Terminal"
    )
    return TerminalContextResolver.resolve(
      pane: pane, workspaceID: "workspace", workspaceTabID: "tab",
      providers: store.snapshot(), now: now
    )
  }

  private func tmux(cwd: String) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available, activePaneCWD: cwd, lastSeenAt: now,
      staleAfter: now.addingTimeInterval(30).timeIntervalSince1970
    )
  }

  private func remote(
    revision: UInt64, receivedAt: Date? = nil, connection: String = "connection", pane: String = "remote",
    cwd: String = "/remote"
  ) -> RemoteToolProviderSnapshot {
    let address = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session", paneContentID: pane, connectionGeneration: connection
    )
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(session: address, toolKind: .tmux, toolInstanceID: "tmux", toolGeneration: 1),
      registrationID: "registration", registrationGeneration: 1, capabilityID: "capability", cwd: cwd
    )
    return RemoteToolProviderSnapshot(
      address: address, revision: revision, registrations: [registration], receivedAt: receivedAt ?? now
    )
  }
}
