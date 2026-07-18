import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct TerminalContextResolverSwiftPMTests {
  private let now = Date(timeIntervalSince1970: 42)

  @Test func testLocalCWDPrecedenceSkipsInvalidHigherProviders() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "relative/path",
        toolContext: TerminalToolContextSnapshot(providerKind: .nvimPlugin, displayName: "nvim"),
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .stale,
        activePaneCWD: "/tmux",
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane]
      ),
      for: "pane-1"
    )
    let pane = terminalPane(
      id: "pane-1",
      requestedCWD: "/requested",
      reportedCWD: "/reported"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/reported")
    expectEqual(snapshot.cwdSource, .shellReported)
    expectEqual(snapshot.nvim.status, .notRegistered)
    expectEqual(snapshot.tmux.status, .stale)
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.tmux])
    expectEqual(snapshot.capabilities, [.reportActivePane, .reportLocalCWD])
  }

  @Test func testNvimOverridesTmuxShellAndRequestedWhenAvailable() {
    let nvimCWD = "/nvim"
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux"),
      for: "pane-1"
    )
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: nvimCWD,
        instanceID: "nvim-1",
        surfaceIdentity: tmuxSurface,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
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

    expectEqual(snapshot.localCWD, nvimCWD)
    expectEqual(snapshot.nvim.workingDirectory, nvimCWD)
    expectEqual(snapshot.cwdSource, .nvimPlugin)
  }

  @Test func testAvailableNvimWithoutCWDFallsBackToTmuxAndKeepsToolContext() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        instanceID: "nvim-1",
        surfaceIdentity: tmuxSurface,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(
          providerKind: .nvimPlugin,
          displayName: "nvim",
          displayDetails: ["file=main.swift"]
        ),
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        activePaneID: "%3",
        activePaneCWD: "/tmux",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane]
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

    expectEqual(snapshot.localCWD, "/tmux")
    expectEqual(snapshot.cwdSource, .tmuxActivePane)
    expectEqual(snapshot.nvim.status, .unavailable)
    #expect(snapshot.nvim.workingDirectory == nil)
    expectEqual(snapshot.unavailableReasons, [.providerUnavailable])
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.nvimPlugin, .tmux])
    expectEqual(snapshot.capabilities, [
      .reportFocusedFile,
      .reportActivePane,
      .reportLocalCWD,
    ])
  }

  @Test func testTmuxOverridesShellAndRequestedWhenNvimIsUnavailable() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(status: .unavailable, workingDirectory: "/nvim"),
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
  }

  @Test func testStaleTmuxFallsBackToShellAndKeepsDiagnosticDetails() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketName: "ibudo",
        activeSessionID: "$1",
        activeSessionName: "app",
        activeWindowID: "@2",
        activeWindowName: "editor",
        activePaneID: "%3",
        activePaneCWD: "/tmux",
        activePaneCurrentCommand: "nvim",
        activePanePID: 1234,
        lastSeenAt: now.addingTimeInterval(-30),
        staleAfter: now.addingTimeInterval(-1).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane, .reportRunningProgram]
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
    expectEqual(snapshot.tmux.status, .stale)
    expectEqual(snapshot.tmux.unavailableReasons, [.staleContext])
    expectEqual(snapshot.tmux.activePaneCWD, "/tmux")
    expectEqual(snapshot.tmux.activePaneCurrentCommand, "nvim")
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.tmux])
    expectEqual(snapshot.capabilities, [
      .reportActivePane,
      .reportRunningProgram,
      .reportLocalCWD,
    ])
  }

  @Test func testFreshTmuxRequiresFreshnessFields() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        activePaneCWD: "/tmux",
        lastSeenAt: now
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
    expectEqual(snapshot.tmux.status, .unavailable)
    expectEqual(snapshot.tmux.unavailableReasons, [.providerUnavailable])
  }

  @Test func testExpiredTmuxWithoutCWDFallsBackAndResolvesAsStale() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketName: "ibudo",
        activePaneID: "%3",
        activePaneCurrentCommand: "zsh",
        lastSeenAt: now.addingTimeInterval(-30),
        staleAfter: now.addingTimeInterval(-1).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane, .reportRunningProgram]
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
    expectEqual(snapshot.tmux.status, .stale)
    expectEqual(snapshot.tmux.unavailableReasons, [.staleContext])
    #expect(snapshot.tmux.activePaneCWD == nil)
    expectEqual(snapshot.tmux.activePaneCurrentCommand, "zsh")
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.tmux])
    expectEqual(snapshot.capabilities, [
      .reportActivePane,
      .reportRunningProgram,
      .reportLocalCWD,
    ])
  }

  @Test func testInvalidFreshTmuxCWDFallsBackToShellAndKeepsDiagnosticDetails() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketName: "ibudo",
        activePaneID: "%3",
        activePaneCWD: "relative/path",
        activePaneCurrentCommand: "zsh",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane, .reportRunningProgram]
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
    expectEqual(snapshot.tmux.status, .invalid)
    expectEqual(snapshot.tmux.unavailableReasons, [.invalidContext])
    expectEqual(snapshot.tmux.activePaneCWD, "relative/path")
    expectEqual(snapshot.tmux.activePaneCurrentCommand, "zsh")
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.tmux])
    expectEqual(snapshot.capabilities, [
      .reportActivePane,
      .reportRunningProgram,
      .reportLocalCWD,
    ])
  }

  @Test func testAvailableTmuxWithoutCWDFallsBackToShellAndKeepsCapabilities() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane]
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
    expectEqual(snapshot.tmux.status, .available)
    #expect(snapshot.tmux.activePaneCWD == nil)
    expectEqual(snapshot.unavailableReasons, [])
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.tmux])
    expectEqual(snapshot.capabilities, [.reportActivePane, .reportLocalCWD])
  }

  @Test func testRecordingSameTmuxProviderDoesNotAdvanceGeneration() {
    var providers = TerminalContextProviderStore()
    let tmuxProvider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activePaneCWD: "/tmux",
      lastSeenAt: now,
      staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
    )

    providers.recordTmuxProvider(tmuxProvider, for: "pane-1")
    let generation = providers.generation

    providers.recordTmuxProvider(tmuxProvider, for: "pane-1")

    expectEqual(providers.generation, generation)
  }

  @Test func testRecordingTmuxFreshnessRewriteAdvancesGeneration() {
    var providers = TerminalContextProviderStore()
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketName: "ibudo",
        activePaneID: "%3",
        activePaneCWD: "/tmux",
        activePaneCurrentCommand: "zsh",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let generation = providers.generation

    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        socketName: "ibudo",
        activePaneID: "%3",
        activePaneCWD: "/tmux",
        activePaneCurrentCommand: "zsh",
        lastSeenAt: now.addingTimeInterval(1),
        staleAfter: now.addingTimeInterval(16).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    #expect(providers.generation != generation)
  }

  @Test func testRemoveRecordedProvidersRemovesTmuxAndNvimForPane() {
    var providers = TerminalContextProviderStore()
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        activePaneCWD: "/tmux",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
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

    providers.removeRecordedProviders(for: "pane-1")
    let removalGeneration = providers.generation
    providers.removeRecordedProviders(for: "pane-1")

    expectEqual(providers.snapshot().tmuxProvider(for: "pane-1").status, .notRegistered)
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").status, .notRegistered)
    #expect(removalGeneration != generation)
    expectEqual(providers.generation, removalGeneration)
  }

  @Test func testRequestedCWDIsFallbackOnly() {
    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: nil),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/requested")
    expectEqual(snapshot.cwdSource, .requested)
    expectEqual(snapshot.shell.status, .notRegistered)
    expectEqual(snapshot.requestedCWD.status, .available)
  }

  @Test func testProviderSnapshotsAreScopedToOwningPane() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/other-nvim"),
      for: "other-pane"
    )
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(status: .available, activePaneCWD: "/other-tmux"),
      for: "other-pane"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: nil),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.localCWD, "/requested")
    expectEqual(snapshot.cwdSource, .requested)
    expectEqual(snapshot.nvim.status, .notRegistered)
    expectEqual(snapshot.tmux.status, .notRegistered)
  }

  @Test func testLocalTerminalWithoutValidCWDReportsUnavailableReason() {
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      fallbackTitle: "Terminal"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )

    #expect(snapshot.localCWD == nil)
    expectEqual(snapshot.cwdSource, .none)
    expectEqual(snapshot.unavailableReasons, [.noReportedCWD])
  }

  @Test func testSSHRemoteCWDNeverPopulatesLocalCWD() {
    let remote = RemoteLocation(authority: "server", path: "/srv/app", trust: .reported)
    let pane = PaneContentRecord(
      id: "ssh-pane",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "server"),
        reportedRemoteCWD: remote
      ),
      fallbackTitle: "SSH"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )

    #expect(snapshot.localCWD == nil)
    expectEqual(snapshot.remoteCWD, remote)
    expectEqual(snapshot.cwdSource, .sshRemote)
    expectEqual(snapshot.ssh.status, .available)
  }

  @Test func testSSHPaneDoesNotSurfaceLocalTmuxOrNvimProviders() {
    var providers = TerminalContextProviderStore()
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        toolContext: TerminalToolContextSnapshot(providerKind: .nvimPlugin, displayName: "nvim"),
        capabilities: [.reportFocusedFile]
      ),
      for: "ssh-pane"
    )
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        activePaneCWD: "/tmux",
        toolContext: TerminalToolContextSnapshot(providerKind: .tmux, displayName: "tmux"),
        capabilities: [.reportActivePane]
      ),
      for: "ssh-pane"
    )
    let remote = RemoteLocation(authority: "server", path: "/srv/app", trust: .reported)
    let pane = PaneContentRecord(
      id: "ssh-pane",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        hostIntent: SSHHostIntent(rawHost: "server"),
        reportedRemoteCWD: remote
      ),
      fallbackTitle: "SSH"
    )

    let snapshot = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    expectEqual(snapshot.tmux.status, .notApplicable)
    expectEqual(snapshot.nvim.status, .notApplicable)
    expectEqual(snapshot.toolContexts.map(\.providerKind), [])
    expectEqual(snapshot.capabilities, [.reportRemoteCWD, .describeRemoteLocation])
  }

  @Test func testFocusedAndLastTerminalLikeResolutionUseFocusState() {
    let tab = tabRecord(
      selectedPaneContentID: "browser-pane",
      lastFocusedTerminalLikePaneContentID: "terminal-pane",
      panes: [
        terminalPane(id: "terminal-pane", requestedCWD: "/requested", reportedCWD: "/terminal"),
        PaneContentRecord(
          id: "browser-pane",
          displayIndex: 2,
          kind: .browser,
          fallbackTitle: "Browser"
        ),
      ]
    )

    let focused = TerminalContextResolver.resolveFocused(
      in: tab,
      workspaceID: "workspace-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )
    let lastTerminalLike = TerminalContextResolver.resolveLastTerminalLike(
      in: tab,
      workspaceID: "workspace-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )

    #expect(focused == nil)
    expectEqual(lastTerminalLike?.paneContentID, "terminal-pane")
    expectEqual(lastTerminalLike?.localCWD, "/terminal")
  }

  @Test func testRemovedPaneReturnsNilFromFocusResolvers() {
    let tab = tabRecord(
      selectedPaneContentID: "missing-pane",
      lastFocusedTerminalLikePaneContentID: "missing-pane",
      panes: [terminalPane(id: "terminal-pane", requestedCWD: "/requested")]
    )

    let focused = TerminalContextResolver.resolveFocused(
      in: tab,
      workspaceID: "workspace-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )
    let lastTerminalLike = TerminalContextResolver.resolveLastTerminalLike(
      in: tab,
      workspaceID: "workspace-1",
      providers: TerminalContextProviderStore().snapshot(),
      now: now
    )

    #expect(focused == nil)
    #expect(lastTerminalLike == nil)
  }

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

  private func storedNvimProvider(
    in providers: TerminalContextProviderStore
  ) -> NvimTerminalContextProviderSnapshot {
    providers.snapshot().nvimProvider(
      for: "pane-1",
      tmuxProvider: TmuxTerminalContextProviderSnapshot(),
      now: nil
    )
  }

  private func terminalPane(
    id: PaneContentID,
    requestedCWD: String,
    reportedCWD: String? = nil
  ) -> PaneContentRecord {
    PaneContentRecord(
      id: id,
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: requestedCWD, reportedCWD: reportedCWD),
      fallbackTitle: "Terminal"
    )
  }

  private func freshTmuxProvider(
    activePaneCWD: String,
    staleAfterInterval: TimeInterval = 15
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/tmux/default",
      serverPID: 123,
      activePaneID: "%3",
      activePaneCWD: activePaneCWD,
      lastSeenAt: now,
      staleAfter: now.addingTimeInterval(staleAfterInterval).timeIntervalSince1970
    )
  }

  private var tmuxSurface: NvimTerminalSurfaceIdentity {
    .tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        tmuxPaneID: "%3"
      )
    )
  }

  private func tabRecord(
    selectedPaneContentID: PaneContentID?,
    lastFocusedTerminalLikePaneContentID: PaneContentID?,
    panes: [PaneContentRecord]
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab",
      layoutState: .initial(slotID: "slot-1", paneContentID: panes[0].id, now: now),
      paneContents: panes,
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: selectedPaneContentID,
        lastFocusedTerminalLikePaneContentID: lastFocusedTerminalLikePaneContentID,
        focusHistory: [selectedPaneContentID, lastFocusedTerminalLikePaneContentID]
          .compactMap(\.self)
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
