import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct TerminalContextResolverSwiftPMTests {
  let now = Date(timeIntervalSince1970: 42)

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
    expectEqual(
      snapshot.capabilities,
      [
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
    expectEqual(
      snapshot.capabilities,
      [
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
    expectEqual(
      snapshot.capabilities,
      [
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
    expectEqual(
      snapshot.capabilities,
      [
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

  @Test func testRecordingTmuxFreshnessRewritePreservesGenerationAndUpdatesTimestamps() {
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

    expectEqual(providers.generation, generation)
    let refreshed = providers.snapshot().tmuxProvider(for: "pane-1")
    expectEqual(refreshed.lastSeenAt, now.addingTimeInterval(1))
    expectEqual(refreshed.staleAfter, now.addingTimeInterval(16).timeIntervalSince1970)
  }

  @Test func testTmuxRenewalAfterDeadlineRestoresContextAndAdvancesGeneration() {
    var providers = TerminalContextProviderStore()
    var provider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activePaneCWD: "/tmux",
      lastSeenAt: now,
      staleAfter: now.addingTimeInterval(10).timeIntervalSince1970
    )
    providers.recordTmuxProvider(provider, for: "pane-1")
    let generation = providers.generation
    let refreshedAt = now.addingTimeInterval(11)
    let pane = terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/shell")
    let expired = TerminalContextResolver.resolve(
      pane: pane, workspaceID: "workspace-1", workspaceTabID: "tab-1",
      providers: providers.snapshot(), now: refreshedAt
    )
    expectEqual(expired.tmux.status, .stale)
    expectEqual(expired.cwdSource, .shellReported)

    provider.lastSeenAt = refreshedAt
    provider.staleAfter = refreshedAt.addingTimeInterval(10).timeIntervalSince1970
    providers.recordTmuxProvider(provider, for: "pane-1")

    let renewed = TerminalContextResolver.resolve(
      pane: pane, workspaceID: "workspace-1", workspaceTabID: "tab-1",
      providers: providers.snapshot(), now: refreshedAt
    )
    expectEqual(providers.generation, generation + 1)
    #expect(renewed.resourceGeneration != expired.resourceGeneration)
    expectEqual(renewed.tmux.status, .available)
    expectEqual(renewed.cwdSource, .tmuxActivePane)
    expectEqual(renewed.localCWD, "/tmux")
    expectEqual(renewed.tmux.lastSeenAt, refreshedAt)
  }

  @Test func testTmuxContextChangesAndRecordedStatusRevivalAdvanceGeneration() {
    var providers = TerminalContextProviderStore()
    var provider = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activePaneID: "%1",
      activePaneCWD: "/tmux",
      lastSeenAt: now,
      staleAfter: now.addingTimeInterval(10).timeIntervalSince1970
    )
    providers.recordTmuxProvider(provider, for: "pane-1")
    var generation = providers.generation

    provider.activePaneCWD = "/changed"
    providers.recordTmuxProvider(provider, for: "pane-1")
    expectEqual(providers.generation, generation + 1)
    generation = providers.generation

    provider.activePaneID = "%2"
    providers.recordTmuxProvider(provider, for: "pane-1")
    expectEqual(providers.generation, generation + 1)
    generation = providers.generation

    provider.capabilities = [.reportLocalCWD]
    providers.recordTmuxProvider(provider, for: "pane-1")
    expectEqual(providers.generation, generation + 1)
    generation = providers.generation

    for providerStatus in [
      TerminalContextProviderStatus.stale, .available, .unavailable, .available,
    ] {
      provider.status = providerStatus
      providers.recordTmuxProvider(provider, for: "pane-1")
      expectEqual(providers.generation, generation + 1)
      generation = providers.generation
    }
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "server"),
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

  @Test func testSSHRequestedRemoteCWDDoesNotSatisfyTrustedProvider() {
    let requested = RemoteLocation(authority: "server", path: "/requested", trust: .requested)
    let pane = PaneContentRecord(
      id: "ssh-pane",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "server"),
        requestedRemoteCWD: requested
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
    #expect(snapshot.remoteCWD == requested)
    expectEqual(snapshot.cwdSource, .requested)
    expectEqual(snapshot.ssh.status, .unavailable)
    expectEqual(snapshot.ssh.unavailableReasons, [.noRemoteCWD])
    expectEqual(snapshot.capabilities, [])
  }

  @Test func testSSHReportWithRequestedTrustDoesNotSatisfyTrustedProvider() {
    let untrusted = RemoteLocation(authority: "server", path: "/reported", trust: .requested)
    let pane = PaneContentRecord(
      id: "ssh-pane",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "server"),
        reportedRemoteCWD: untrusted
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

    #expect(snapshot.remoteCWD == nil)
    expectEqual(snapshot.ssh.status, .unavailable)
    expectEqual(snapshot.ssh.unavailableReasons, [.noRemoteCWD])
  }

  @Test func testManualAndProfileSSHContextsResolveReportedRemoteCWDEqually() throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "Production",
      address: "server",
      username: "deploy",
      port: 22
    ).makeProfile(createdAt: now, updatedAt: now)
    let identities: [SSHPaneLaunchIdentity] = [
      SSHPaneLaunchIdentity.testProfile(address: "server"),
      try SSHPaneLaunchIdentity(profile: profile),
    ]
    let remote = RemoteLocation(authority: "server", path: "/srv/app", trust: .reported)

    for (index, identity) in identities.enumerated() {
      let pane = PaneContentRecord(
        id: PaneContentID("ssh-pane-\(index)"),
        displayIndex: index + 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          launchIdentity: identity,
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
      expectEqual(snapshot.ssh.status, .available)
      expectEqual(snapshot.capabilities, [.reportRemoteCWD, .describeRemoteLocation])
    }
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
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "server"),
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

  func storedNvimProvider(
    in providers: TerminalContextProviderStore
  ) -> NvimTerminalContextProviderSnapshot {
    providers.snapshot().nvimProvider(
      for: "pane-1",
      tmuxProvider: TmuxTerminalContextProviderSnapshot(),
      now: nil
    )
  }

  func terminalPane(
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

  func freshTmuxProvider(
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

  var tmuxSurface: NvimTerminalSurfaceIdentity {
    .tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: "/private/tmp/tmux/default",
        serverPID: 123,
        tmuxPaneID: "%3"
      )
    )
  }

  func tabRecord(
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
