import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

extension TerminalContextResolverSwiftPMTests {
  @Test func testProviderGenerationChangesOnMutation() {
    var providers = TerminalContextProviderStore()
    let firstGeneration = providers.generation

    let firstSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux"),
      for: "pane-1"
    )
    let secondGeneration = providers.generation
    let secondSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    providers.removeProviders(for: "pane-1")
    let thirdSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    #expect(firstGeneration != secondGeneration)
    #expect(secondGeneration != providers.generation)
    expectEqual(firstSnapshot.providerGeneration, firstGeneration)
    expectEqual(secondSnapshot.providerGeneration, secondGeneration)
    expectEqual(thirdSnapshot.providerGeneration, providers.generation)
  }

  @Test func testNvimRegistrationUpdateHeartbeatAndUnregisterAdvanceGenerationByInstance() {
    var providers = TerminalContextProviderStore()
    let firstGeneration = providers.generation

    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        currentFilePath: "/nvim/main.swift",
        bufferFilePaths: ["/nvim/main.swift"],
        rpcAddress: "unix:///tmp/nvim.sock",
        supportedOpenModes: [.currentWindow],
        nvimCapabilities: [.openFileInCurrentWindow],
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    let registrationGeneration = providers.generation

    providers.recordNvimUpdate(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim-updated",
        instanceID: "nvim-1",
        currentFilePath: "/nvim-updated/app.swift",
        bufferFilePaths: ["/nvim-updated/app.swift", "/nvim-updated/package.swift"],
        rpcAddress: "unix:///tmp/nvim-updated.sock",
        supportedOpenModes: [.verticalSplit],
        nvimCapabilities: [.openFileInVerticalSplit],
        lastSeenAt: now.addingTimeInterval(1),
        staleAfter: now.addingTimeInterval(16).timeIntervalSince1970,
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    let updateGeneration = providers.generation

    providers.recordNvimHeartbeat(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      lastSeenAt: now.addingTimeInterval(2),
      receivedAt: now.addingTimeInterval(2),
      staleAfter: now.addingTimeInterval(17).timeIntervalSince1970,
      for: "pane-1"
    )
    let freshHeartbeatGeneration = providers.generation

    providers.unregisterNvimProvider(surfaceIdentity: .local, instanceID: "other", for: "pane-1")
    let mismatchUnregisterGeneration = providers.generation

    providers.unregisterNvimProvider(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      for: "pane-1"
    )

    #expect(firstGeneration != registrationGeneration)
    #expect(registrationGeneration != updateGeneration)
    expectEqual(freshHeartbeatGeneration, updateGeneration)
    expectEqual(mismatchUnregisterGeneration, updateGeneration)
    #expect(providers.generation != mismatchUnregisterGeneration)
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").status, .notRegistered)
  }

  @Test func testNvimHeartbeatRevivesPreviouslyStaleProviderAndAdvancesGeneration() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .stale,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        lastSeenAt: now.addingTimeInterval(-20),
        staleAfter: now.addingTimeInterval(-1).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let staleGeneration = providers.generation

    providers.recordNvimHeartbeat(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      lastSeenAt: now,
      receivedAt: now,
      staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
      for: "pane-1"
    )

    let provider = storedNvimProvider(in: providers)
    #expect(providers.generation != staleGeneration)
    expectEqual(provider.status, .available)
    expectEqual(provider.lastSeenAt, now)
    expectEqual(provider.staleAfter, now.addingTimeInterval(15).timeIntervalSince1970)
  }

  @Test func testStaleNvimFallsBackWithoutMutatingProviderRecord() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let generation = providers.generation

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now.addingTimeInterval(16)
    )

    expectEqual(snapshot.localCWD, "/reported")
    expectEqual(snapshot.cwdSource, .shellReported)
    expectEqual(snapshot.nvim.status, .stale)
    expectEqual(snapshot.nvim.unavailableReasons, [.staleContext])
    expectEqual(providers.generation, generation)
    expectEqual(storedNvimProvider(in: providers).status, .available)

    providers.recordNvimHeartbeat(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      lastSeenAt: now.addingTimeInterval(16),
      receivedAt: now.addingTimeInterval(16),
      staleAfter: now.addingTimeInterval(31).timeIntervalSince1970,
      for: "pane-1"
    )

    let revivedSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now.addingTimeInterval(20)
    )

    #expect(providers.generation != generation)
    expectEqual(revivedSnapshot.localCWD, "/nvim")
    expectEqual(revivedSnapshot.cwdSource, .nvimPlugin)
    expectEqual(revivedSnapshot.nvim.status, .available)
  }

  @Test func testFreshNvimRequiresInstanceID() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        surfaceIdentity: tmuxSurface,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux"),
      for: "pane-1"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/tmux")
    expectEqual(snapshot.cwdSource, .tmuxActivePane)
    expectEqual(snapshot.nvim.status, .notRegistered)
    expectEqual(snapshot.nvim.unavailableReasons, [])
  }

  @Test func testFreshNvimRequiresStaleDeadline() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        surfaceIdentity: tmuxSurface
      ),
      for: "pane-1"
    )
    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux"),
      for: "pane-1"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/tmux")
    expectEqual(snapshot.cwdSource, .tmuxActivePane)
    expectEqual(snapshot.nvim.status, .notRegistered)
    expectEqual(snapshot.nvim.unavailableReasons, [])

    let generation = providers.generation
    providers.recordNvimHeartbeat(
      surfaceIdentity: tmuxSurface,
      instanceID: "nvim-1",
      lastSeenAt: now,
      receivedAt: now,
      staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
      for: "pane-1"
    )

    let revivedSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    #expect(providers.generation != generation)
    expectEqual(revivedSnapshot.localCWD, "/nvim")
    expectEqual(revivedSnapshot.cwdSource, .nvimPlugin)
    expectEqual(revivedSnapshot.nvim.status, .available)
  }

  @Test func testNvimHeartbeatKeepsProviderFreshForResolverPrecedence() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        surfaceIdentity: tmuxSurface,
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux", staleAfterInterval: 25),
      for: "pane-1"
    )
    providers.recordNvimHeartbeat(
      surfaceIdentity: tmuxSurface,
      instanceID: "nvim-1",
      lastSeenAt: now.addingTimeInterval(10),
      receivedAt: now.addingTimeInterval(10),
      staleAfter: now.addingTimeInterval(25).timeIntervalSince1970,
      for: "pane-1"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now.addingTimeInterval(20)
    )

    expectEqual(snapshot.localCWD, "/nvim")
    expectEqual(snapshot.cwdSource, .nvimPlugin)
    expectEqual(snapshot.nvim.status, .available)
  }

  @Test func testNvimRegistrationReplacesOwnerOfSameLocalSurface() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/first",
        instanceID: "nvim-1",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/second",
        instanceID: "nvim-2",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    let provider = storedNvimProvider(in: providers)
    expectEqual(provider.instanceID, "nvim-2")
    expectEqual(provider.workingDirectory, "/second")
  }

  @Test func testExpiredTmuxContextDoesNotProjectMatchingNvimProvider() {
    let surface = NvimTerminalSurfaceIdentity.tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        tmuxPaneID: "%3"
      )
    )
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-3",
        surfaceIdentity: surface,
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        activePaneID: "%3",
        activePaneCWD: "/tmux",
        lastSeenAt: now.addingTimeInterval(-20),
        staleAfter: now.addingTimeInterval(-1).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/reported")
    expectEqual(snapshot.cwdSource, .shellReported)
    expectEqual(snapshot.nvim.status, .notRegistered)
    expectEqual(snapshot.tmux.status, .stale)
  }

  @Test func testHiddenNvimProviderThatExpiresDoesNotProjectWhenPaneBecomesVisible() {
    let socketPath = "/private/tmp/tmux/default"
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/three",
        instanceID: "nvim-3",
        surfaceIdentity: .tmux(
          NvimTmuxTerminalSurfaceIdentity(
            socketPath: socketPath,
            serverPID: 123,
            tmuxPaneID: "%3"
          )
        ),
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(5).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/seven",
        instanceID: "nvim-7",
        surfaceIdentity: .tmux(
          NvimTmuxTerminalSurfaceIdentity(
            socketPath: socketPath,
            serverPID: 123,
            tmuxPaneID: "%7"
          )
        ),
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: socketPath,
        serverPID: 123,
        activePaneID: "%7",
        activePaneCWD: "/tmux-seven",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    let hiddenSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )
    expectEqual(hiddenSnapshot.localCWD, "/seven")

    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: socketPath,
        serverPID: 123,
        activePaneID: "%3",
        activePaneCWD: "/tmux-three",
        lastSeenAt: now.addingTimeInterval(10),
        staleAfter: now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let visibleSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now.addingTimeInterval(10)
    )

    expectEqual(visibleSnapshot.localCWD, "/tmux-three")
    expectEqual(visibleSnapshot.cwdSource, .tmuxActivePane)
    expectEqual(visibleSnapshot.nvim.status, .notRegistered)
  }

  @Test func testNvimUpdateWithMismatchedInstanceLeavesProviderAndGenerationUnchanged() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/first",
        instanceID: "nvim-1",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let generation = providers.generation
    let recordedProvider = storedNvimProvider(in: providers)

    providers.recordNvimUpdate(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/second",
        instanceID: "nvim-2",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    expectEqual(providers.generation, generation)
    expectEqual(storedNvimProvider(in: providers), recordedProvider)
  }
}
