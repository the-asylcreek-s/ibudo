import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct NvimTerminalContextProviderRegistrySwiftPMTests {
  private let now = Date(timeIntervalSince1970: 42)

  @Test func testTmuxSurfacesCoexistAndProjectionFollowsActivePane() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3"), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-3")

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%7"), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-7")
  }

  @Test func testRegistrationReplacesOnlyOwnerOfSameTmuxSurface() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3-old", workingDirectory: "/old", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3-new", workingDirectory: "/new", tmuxPaneID: "%3"),
      for: "pane-1"
    )

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3"), for: "pane-1")
    let replacement = projectedNvimProvider(in: providers)
    expectEqual(replacement.instanceID, "nvim-3-new")
    expectEqual(replacement.workingDirectory, "/new")

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%7"), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-7")
  }

  @Test func testLateLifecycleCallsFromReplacedInstanceAreNoOps() {
    let surface = tmuxSurface(tmuxPaneID: "%3")
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-old", workingDirectory: "/old", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-new", workingDirectory: "/new", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3"), for: "pane-1")
    let generation = providers.generation

    providers.recordNvimUpdate(
      nvimProvider(instanceID: "nvim-old", workingDirectory: "/late", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimHeartbeat(
      surfaceIdentity: surface,
      instanceID: "nvim-old",
      lastSeenAt: now.addingTimeInterval(1),
      receivedAt: now.addingTimeInterval(1),
      staleAfter: now.addingTimeInterval(16).timeIntervalSince1970,
      for: "pane-1"
    )
    providers.unregisterNvimProvider(
      surfaceIdentity: surface,
      instanceID: "nvim-old",
      for: "pane-1"
    )

    expectEqual(providers.generation, generation)
    let provider = projectedNvimProvider(in: providers)
    expectEqual(provider.instanceID, "nvim-new")
    expectEqual(provider.workingDirectory, "/new")
  }

  @Test func testLifecycleCallsCannotMutateAnotherSurface() {
    let surface7 = tmuxSurface(tmuxPaneID: "%7")
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    let generation = providers.generation

    providers.recordNvimUpdate(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/wrong", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    providers.recordNvimHeartbeat(
      surfaceIdentity: surface7,
      instanceID: "nvim-3",
      lastSeenAt: now.addingTimeInterval(1),
      receivedAt: now.addingTimeInterval(1),
      staleAfter: now.addingTimeInterval(16).timeIntervalSince1970,
      for: "pane-1"
    )
    providers.unregisterNvimProvider(
      surfaceIdentity: surface7,
      instanceID: "nvim-3",
      for: "pane-1"
    )

    expectEqual(providers.generation, generation)
    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%7"), for: "pane-1")
    let provider = projectedNvimProvider(in: providers)
    expectEqual(provider.instanceID, "nvim-7")
    expectEqual(provider.workingDirectory, "/seven")
  }

  @Test func testProjectionRequiresExactTmuxServerPID() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-old-server",
        workingDirectory: "/old-server",
        tmuxPaneID: "%3",
        serverPID: 123
      ),
      for: "pane-1"
    )
    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3", serverPID: 456), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)

    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-new-server",
        workingDirectory: "/new-server",
        tmuxPaneID: "%3",
        serverPID: 456
      ),
      for: "pane-1"
    )
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-new-server")

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3", serverPID: 123), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-old-server")
  }

  @Test func testProjectionRequiresExactTmuxSocketPath() {
    let firstSocketPath = "/private/tmp/tmux/first"
    let secondSocketPath = "/private/tmp/tmux/second"
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-first-socket",
        workingDirectory: "/first-socket",
        tmuxPaneID: "%3",
        socketPath: firstSocketPath
      ),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-second-socket",
        workingDirectory: "/second-socket",
        tmuxPaneID: "%3",
        socketPath: secondSocketPath
      ),
      for: "pane-1"
    )
    let snapshot = providers.snapshot()

    let firstProvider = snapshot.nvimProvider(
      for: "pane-1",
      tmuxProvider: tmuxProvider(activePaneID: "%3", socketPath: firstSocketPath),
      now: now
    )
    let secondProvider = snapshot.nvimProvider(
      for: "pane-1",
      tmuxProvider: tmuxProvider(activePaneID: "%3", socketPath: secondSocketPath),
      now: now
    )

    expectEqual(firstProvider.instanceID, "nvim-first-socket")
    expectEqual(secondProvider.instanceID, "nvim-second-socket")
  }

  @Test func testProjectionUsesSoleActiveWindowPaneWithoutClientIdentity() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      tmuxProvider(
        activePaneID: "%3",
        activeWindowPanes: [activeWindowPane(id: "%7", isActive: true)]
      ),
      for: "pane-1"
    )

    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-7")
  }

  @Test func testProjectionFallsBackToActivePaneForAmbiguousWindowSnapshot() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      tmuxProvider(
        activePaneID: "%3",
        activeWindowPanes: [
          activeWindowPane(id: "%3", isActive: true),
          activeWindowPane(id: "%7", isActive: true),
        ]
      ),
      for: "pane-1"
    )

    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-3")
  }

  @Test func testProjectionUsesActivePaneWhenClientIdentityExists() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-7", workingDirectory: "/seven", tmuxPaneID: "%7"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      tmuxProvider(
        activePaneID: "%3",
        activeWindowPanes: [activeWindowPane(id: "%7", isActive: true)],
        clientIdentity: TmuxClientSnapshot(clientTarget: "client-1")
      ),
      for: "pane-1"
    )

    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-3")
  }

  @Test func testProjectionRequiresNonemptySocketAndPositiveServerPID() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        serverPID: 123,
        activePaneID: "%3",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)

    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux/default",
        serverPID: 0,
        activePaneID: "%3",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)
  }

  @Test func testProjectionRequiresTmuxFreshnessFields() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(instanceID: "nvim-3", workingDirectory: "/three", tmuxPaneID: "%3"),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        activePaneID: "%3"
      ),
      for: "pane-1"
    )

    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)
  }

  @Test func testPublicProjectionRejectsExpiredContextAndSelectsFreshContext() {
    let observedAt = Date()
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-fresh",
        workingDirectory: "/fresh",
        tmuxPaneID: "%3",
        lastSeenAt: observedAt,
        staleAfter: observedAt.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      tmuxProvider(
        activePaneID: "%3",
        lastSeenAt: observedAt.addingTimeInterval(-20),
        staleAfter: observedAt.addingTimeInterval(-1).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").status, .notRegistered)

    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-expired",
        workingDirectory: "/expired",
        tmuxPaneID: "%3",
        lastSeenAt: observedAt.addingTimeInterval(-20),
        staleAfter: observedAt.addingTimeInterval(-1).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      tmuxProvider(
        activePaneID: "%3",
        lastSeenAt: observedAt,
        staleAfter: observedAt.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").status, .notRegistered)

    providers.recordNvimRegistration(
      nvimProvider(
        instanceID: "nvim-fresh",
        workingDirectory: "/fresh",
        tmuxPaneID: "%3",
        lastSeenAt: observedAt,
        staleAfter: observedAt.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").instanceID, "nvim-fresh")
  }

  @Test func testProjectionRejectsExpiredLocalProvider() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/expired-local",
        instanceID: "nvim-local",
        lastSeenAt: now.addingTimeInterval(-20),
        staleAfter: now.addingTimeInterval(-1).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)
  }

  @Test func testLocalProviderProjectsOnlyWithoutTmuxContext() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/local",
        instanceID: "nvim-local",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-local")

    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(status: .unavailable),
      for: "pane-1"
    )
    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)

    providers.removeTmuxProvider(for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).instanceID, "nvim-local")
  }

  @Test func testGenerationTracksRegistrationHeartbeatRevivalAndCleanup() {
    let surface3 = tmuxSurface(tmuxPaneID: "%3")
    let provider = nvimProvider(
      instanceID: "nvim-3",
      workingDirectory: "/three",
      tmuxPaneID: "%3"
    )
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(provider, for: "pane-1")
    let registrationGeneration = providers.generation

    providers.recordNvimRegistration(provider, for: "pane-1")
    expectEqual(providers.generation, registrationGeneration)

    providers.recordNvimHeartbeat(
      surfaceIdentity: surface3,
      instanceID: "nvim-3",
      lastSeenAt: now.addingTimeInterval(10),
      receivedAt: now.addingTimeInterval(10),
      staleAfter: now.addingTimeInterval(25).timeIntervalSince1970,
      for: "pane-1"
    )
    expectEqual(providers.generation, registrationGeneration)

    providers.recordNvimHeartbeat(
      surfaceIdentity: surface3,
      instanceID: "nvim-3",
      lastSeenAt: now.addingTimeInterval(26),
      receivedAt: now.addingTimeInterval(26),
      staleAfter: now.addingTimeInterval(41).timeIntervalSince1970,
      for: "pane-1"
    )
    let revivedGeneration = providers.generation
    #expect(revivedGeneration != registrationGeneration)

    providers.removeRecordedProviders(for: "pane-1")
    let removalGeneration = providers.generation
    #expect(removalGeneration != revivedGeneration)
    providers.removeRecordedProviders(for: "pane-1")
    expectEqual(providers.generation, removalGeneration)

    providers.recordTmuxProvider(tmuxProvider(activePaneID: "%3"), for: "pane-1")
    expectEqual(projectedNvimProvider(in: providers).status, .notRegistered)
  }

  @Test func testHeartbeatStatusChangeAdvancesGeneration() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .invalid,
        workingDirectory: "/local",
        instanceID: "nvim-local",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let generation = providers.generation

    providers.recordNvimHeartbeat(
      surfaceIdentity: .local,
      instanceID: "nvim-local",
      lastSeenAt: now.addingTimeInterval(1),
      receivedAt: now.addingTimeInterval(1),
      staleAfter: now.addingTimeInterval(16).timeIntervalSince1970,
      for: "pane-1"
    )

    #expect(providers.generation != generation)
    expectEqual(projectedNvimProvider(in: providers).status, .available)
  }

  private func projectedNvimProvider(
    in providers: TerminalContextProviderStore
  ) -> NvimTerminalContextProviderSnapshot {
    let snapshot = providers.snapshot()
    return snapshot.nvimProvider(
      for: "pane-1",
      tmuxProvider: snapshot.tmuxProvider(for: "pane-1"),
      now: now
    )
  }

  private func nvimProvider(
    instanceID: String,
    workingDirectory: String,
    tmuxPaneID: String,
    serverPID: Int = 123,
    socketPath: String = "/private/tmp/tmux/default",
    lastSeenAt: Date? = nil,
    staleAfter: TimeInterval? = nil
  ) -> NvimTerminalContextProviderSnapshot {
    NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: workingDirectory,
      instanceID: instanceID,
      surfaceIdentity: tmuxSurface(
        tmuxPaneID: tmuxPaneID,
        serverPID: serverPID,
        socketPath: socketPath
      ),
      lastSeenAt: lastSeenAt ?? now,
      staleAfter: staleAfter ?? now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  private func tmuxProvider(
    activePaneID: String,
    serverPID: Int = 123,
    socketPath: String = "/private/tmp/tmux/default",
    activeWindowPanes: [TmuxActiveWindowPaneSnapshot] = [],
    clientIdentity: TmuxClientSnapshot? = nil,
    lastSeenAt: Date? = nil,
    staleAfter: TimeInterval? = nil
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: socketPath,
      serverPID: serverPID,
      activePaneID: activePaneID,
      activeWindowPanes: activeWindowPanes,
      clientIdentity: clientIdentity,
      lastSeenAt: lastSeenAt ?? now,
      staleAfter: staleAfter ?? now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  private func tmuxSurface(
    tmuxPaneID: String,
    serverPID: Int = 123,
    socketPath: String = "/private/tmp/tmux/default"
  ) -> NvimTerminalSurfaceIdentity {
    .tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: socketPath,
        serverPID: serverPID,
        tmuxPaneID: tmuxPaneID
      )
    )
  }

  private func activeWindowPane(
    id: String,
    isActive: Bool
  ) -> TmuxActiveWindowPaneSnapshot {
    TmuxActiveWindowPaneSnapshot(
      windowID: "@1",
      id: id,
      left: 0,
      top: 0,
      width: 80,
      height: 24,
      isActive: isActive,
      isZoomed: false
    )
  }
}
