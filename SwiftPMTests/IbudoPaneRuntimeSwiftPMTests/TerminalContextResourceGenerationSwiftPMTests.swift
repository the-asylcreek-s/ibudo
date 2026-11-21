import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct TerminalContextResourceGenerationSwiftPMTests {
  private let pane: PaneContentID = "pane"

  @Test func remotePresentationAndActionMetadataPublishWithoutResourceInvalidation() {
    var store = TerminalContextProviderStore()
    store.recordRemoteToolProvider(remote(), for: pane)
    let initial = store.snapshot()
    store.recordRemoteToolProvider(remote(title: "renamed", capabilities: ["open"], buffers: ["/file"]), for: pane)
    #expect(store.snapshot().generation(for: pane) > initial.generation(for: pane))
    #expect(store.snapshot().resourceGeneration(for: pane) == initial.resourceGeneration(for: pane))
    #expect(store.snapshot().remoteToolProvider(for: pane)?.registrations.first?.buffers == ["/file"])
    store.recordRemoteToolProvider(remote(title: "another", cwd: "/other"), for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > initial.resourceGeneration(for: pane))
  }

  @Test func remoteLifecycleAndABAAdvanceResourceEpoch() {
    var store = TerminalContextProviderStore()
    var previous: UInt64 = 0
    let transitions: [RemoteToolProviderSnapshot?] = [
      remote(), remote(activePane: "%2"), remote(), remote(registration: "replacement"),
      remote(connection: "reconnected"), nil, remote(), remote(receivedAt: 120)
    ]
    for provider in transitions {
      store.recordRemoteToolProvider(provider, for: pane)
      let epoch = store.snapshot().resourceGeneration(for: pane)
      #expect(epoch > previous)
      previous = epoch
    }
    #expect(store.snapshot().resourceGeneration(for: "unrelated") == 0)
  }

  @Test func toolFreeRemoteSessionArrivalRevivalAndExpiryKeepResourceEpoch() {
    var store = TerminalContextProviderStore()
    let bare = remote()
    let empty = RemoteToolProviderSnapshot(
      address: bare.address, revision: 1, registrations: [], receivedAt: bare.receivedAt)
    store.recordRemoteToolProvider(empty, for: pane)
    #expect(store.snapshot().generation(for: pane) > 0)
    #expect(store.snapshot().resourceGeneration(for: pane) == 0)
    store.recordRemoteToolProvider(
      .init(address: empty.address, revision: 2, registrations: [],
        receivedAt: Date(timeIntervalSince1970: 130)), for: pane)
    store.recordRemoteToolProvider(nil, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) == 0)

    store.recordRemoteToolProvider(empty, for: pane)
    store.recordRemoteToolProvider(remote(), for: pane)
    let withTool = store.snapshot().resourceGeneration(for: pane)
    #expect(withTool > 0)
    store.recordRemoteToolProvider(empty, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > withTool)
  }

  @Test func remoteTransportRefreshDoesNotAdvanceEitherEpoch() {
    var store = TerminalContextProviderStore()
    store.recordRemoteToolProvider(remote(), for: pane)
    let before = store.snapshot()
    store.recordRemoteToolProvider(remote(receivedAt: 110), for: pane)
    #expect(store.snapshot().generation(for: pane) == before.generation(for: pane))
    #expect(store.snapshot().resourceGeneration(for: pane) == before.resourceGeneration(for: pane))
    #expect(store.snapshot().remoteToolProvider(for: pane)?.receivedAt == Date(timeIntervalSince1970: 110))
  }

  @Test func localMetadataUpdatesPreserveResourceButRoutingAndRevivalInvalidate() {
    var store = TerminalContextProviderStore()
    var tmux = TmuxTerminalContextProviderSnapshot(
      status: .available, socketPath: "/socket", serverPID: 1, activeSessionID: "$1",
      activeWindowID: "@1", activePaneID: "%1", activePaneCWD: "/repo",
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 115
    )
    store.recordTmuxProvider(tmux, for: pane)
    let before = store.snapshot()
    tmux.activeWindowName = "renamed"
    tmux.tmuxCapabilities = [.selectPane]
    store.recordTmuxProvider(tmux, for: pane)
    #expect(store.snapshot().generation(for: pane) > before.generation(for: pane))
    #expect(store.snapshot().resourceGeneration(for: pane) == before.resourceGeneration(for: pane))
    tmux.activePaneID = "%2"
    store.recordTmuxProvider(tmux, for: pane)
    let switched = store.snapshot().resourceGeneration(for: pane)
    #expect(switched > before.resourceGeneration(for: pane))
    tmux.lastSeenAt = Date(timeIntervalSince1970: 120)
    tmux.staleAfter = 135
    store.recordTmuxProvider(tmux, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > switched)
  }

  @Test func nvimBuffersCapabilitiesAndInactiveRegistrationsKeepResourceEpoch() {
    var store = TerminalContextProviderStore()
    var nvim = NvimTerminalContextProviderSnapshot(
      status: .available, workingDirectory: "/repo", instanceID: "nvim", currentFilePath: "/one",
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 115
    )
    store.recordNvimRegistration(nvim, for: pane)
    let before = store.snapshot()
    nvim.currentFilePath = "/two"
    nvim.bufferFilePaths = ["/one", "/two"]
    nvim.supportedOpenModes = [.verticalSplit]
    store.recordNvimUpdate(nvim, for: pane)
    #expect(store.snapshot().generation(for: pane) > before.generation(for: pane))
    #expect(store.snapshot().resourceGeneration(for: pane) == before.resourceGeneration(for: pane))
    var inactive = nvim
    inactive.surfaceIdentity = .tmux(.init(socketPath: "/other", serverPID: 2, tmuxPaneID: "%9"))
    store.recordNvimRegistration(inactive, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) == before.resourceGeneration(for: pane))
    store.recordNvimHeartbeat(surfaceIdentity: .local, instanceID: "nvim",
      lastSeenAt: Date(timeIntervalSince1970: 120), receivedAt: Date(timeIntervalSince1970: 120),
      staleAfter: 135, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > before.resourceGeneration(for: pane))
    let revived = store.snapshot().resourceGeneration(for: pane)
    store.unregisterNvimProvider(surfaceIdentity: .local, instanceID: "nvim", for: pane)
    store.recordNvimRegistration(nvim, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > revived)
  }

  @Test func remoteSelectionIgnoresInactiveRegistrationsButTracksReplacement() {
    var store = TerminalContextProviderStore()
    let base = remote()
    func snapshot(current: Bool, generation: UInt64) -> RemoteToolProviderSnapshot {
      let nvim = RemoteToolRegistration(
        address: .init(session: base.address, toolKind: .nvim, toolInstanceID: "nvim", toolGeneration: 1),
        registrationID: "nvim", registrationGeneration: generation, capabilityID: "grant",
        cwd: "/repo", isCurrent: current, tmuxPaneID: "%1"
      )
      return .init(address: base.address, revision: 2,
        registrations: base.registrations + [nvim], receivedAt: base.receivedAt)
    }
    store.recordRemoteToolProvider(base, for: pane)
    let initial = store.snapshot().resourceGeneration(for: pane)
    store.recordRemoteToolProvider(snapshot(current: false, generation: 1), for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) == initial)
    store.recordRemoteToolProvider(snapshot(current: true, generation: 1), for: pane)
    let selected = store.snapshot().resourceGeneration(for: pane)
    #expect(selected > initial)
    store.recordRemoteToolProvider(snapshot(current: true, generation: 2), for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > selected)
  }

  @Test func resolvedResourceGenerationRoundTripsAndFallsBackForLegacySnapshots() throws {
    let legacy = ResolvedTerminalContextSnapshot(workspaceID: "workspace", workspaceTabID: "tab",
      paneContentID: pane, paneKind: .terminal, resolvedAt: Date(timeIntervalSince1970: 100),
      providerGeneration: 10)
    #expect(legacy.resourceGeneration == 10)
    let legacyDecoded = try JSONDecoder().decode(ResolvedTerminalContextSnapshot.self,
      from: JSONEncoder().encode(legacy))
    #expect(legacyDecoded.providerResourceGeneration == nil)
    #expect(legacyDecoded.resourceGeneration == 10)
    var updated = legacy
    updated.providerResourceGeneration = 3
    let decoded = try JSONDecoder().decode(ResolvedTerminalContextSnapshot.self,
      from: JSONEncoder().encode(updated))
    #expect(decoded.providerGeneration == 10)
    #expect(decoded.resourceGeneration == 3)
  }

  @Test func remoteTmuxRoutingRemainsRelevantWhenNvimOwnsCWD() {
    var store = TerminalContextProviderStore()
    let base = remote()
    let nvim = RemoteToolRegistration(
      address: .init(session: base.address, toolKind: .nvim, toolInstanceID: "nvim", toolGeneration: 1),
      registrationID: "nvim", registrationGeneration: 1, capabilityID: "grant",
      cwd: "/nvim", tmuxPaneID: "%1"
    )
    func snapshot(window: String, cwd: String) -> RemoteToolProviderSnapshot {
      let tmux = RemoteToolRegistration(address: base.registrations[0].address,
        registrationID: "registration", registrationGeneration: 1, capabilityID: "grant", cwd: cwd,
        tmux: .init(serverID: "server", sessionID: "$1", windowID: window, paneID: "%1"))
      return .init(address: base.address, revision: 1, registrations: [nvim, tmux], receivedAt: base.receivedAt)
    }
    store.recordRemoteToolProvider(snapshot(window: "@1", cwd: "/first"), for: pane)
    let initial = store.snapshot().resourceGeneration(for: pane)
    store.recordRemoteToolProvider(snapshot(window: "@1", cwd: "/second"), for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) == initial)
    store.recordRemoteToolProvider(snapshot(window: "@2", cwd: "/second"), for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > initial)
  }

  @Test func localFallbackCWDOnlyInvalidatesWhenNvimCannotSupplyCWD() {
    var store = TerminalContextProviderStore()
    var tmux = TmuxTerminalContextProviderSnapshot(status: .available,
      socketPath: "/socket", serverPID: 1, activePaneID: "%1", activePaneCWD: "/first",
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 115)
    var nvim = NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/nvim",
      instanceID: "nvim", surfaceIdentity: .tmux(.init(socketPath: "/socket", serverPID: 1, tmuxPaneID: "%1")),
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 115)
    store.recordTmuxProvider(tmux, for: pane)
    store.recordNvimRegistration(nvim, for: pane)
    let initial = store.snapshot().resourceGeneration(for: pane)
    tmux.activePaneCWD = "/second"
    store.recordTmuxProvider(tmux, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) == initial)
    nvim.workingDirectory = "invalid"
    store.recordNvimUpdate(nvim, for: pane)
    let invalid = store.snapshot().resourceGeneration(for: pane)
    tmux.activePaneCWD = "/third"
    store.recordTmuxProvider(tmux, for: pane)
    #expect(store.snapshot().resourceGeneration(for: pane) > invalid)
  }

  @Test func expiredNvimPreservesFallbackCWDABAInvalidation() {
    var store = TerminalContextProviderStore()
    var tmux = TmuxTerminalContextProviderSnapshot(status: .available,
      socketPath: "/socket", serverPID: 1, activePaneID: "%1", activePaneCWD: "/first",
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 200)
    let nvim = NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/nvim",
      instanceID: "nvim", surfaceIdentity: .tmux(.init(socketPath: "/socket", serverPID: 1, tmuxPaneID: "%1")),
      lastSeenAt: Date(timeIntervalSince1970: 100), staleAfter: 115)
    store.recordTmuxProvider(tmux, for: pane)
    store.recordNvimRegistration(nvim, for: pane)
    var previous = store.snapshot().resourceGeneration(for: pane)
    for (offset, cwd) in ["/second", "/first"].enumerated() {
      tmux.lastSeenAt = Date(timeIntervalSince1970: Double(120 + offset))
      tmux.activePaneCWD = cwd
      store.recordTmuxProvider(tmux, for: pane)
      let current = store.snapshot().resourceGeneration(for: pane)
      #expect(current > previous)
      previous = current
    }
  }

  private func remote(
    title: String = "title", cwd: String = "/repo", activePane: String = "%1",
    registration: String = "registration", connection: String = "connection",
    capabilities: [String] = [], buffers: [String] = [], receivedAt: TimeInterval = 100
  ) -> RemoteToolProviderSnapshot {
    let session = RemoteToolSessionAddress(remoteCapabilitySessionID: "session",
      paneContentID: pane.rawValue, connectionGeneration: connection)
    let tool = RemoteToolRegistration(
      address: .init(session: session, toolKind: .tmux, toolInstanceID: "tmux", toolGeneration: 1),
      registrationID: registration, registrationGeneration: 1, capabilityID: "grant", cwd: cwd,
      tmux: .init(serverID: "server", sessionID: "$1", windowID: "@1", paneID: activePane,
        targets: [.init(kind: .pane, id: activePane, name: title)]),
      capabilities: capabilities, currentFile: buffers.first, buffers: buffers
    )
    return .init(address: session, revision: 1, registrations: [tool],
      receivedAt: Date(timeIntervalSince1970: receivedAt))
  }
}
