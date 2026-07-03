import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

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
    expectEqual(snapshot.nvim.status, .invalid)
    expectEqual(snapshot.tmux.status, .stale)
    expectEqual(snapshot.toolContexts.map(\.providerKind), [.nvimPlugin, .tmux])
    expectEqual(snapshot.capabilities, [.reportFocusedFile, .reportActivePane, .reportLocalCWD])
  }

  @Test func testNvimOverridesTmuxShellAndRequestedWhenAvailable() {
    let nvimCWD = longLocalPath(named: "nvim")
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(status: .available, activePaneCWD: "/tmux"),
      for: "pane-1"
    )
    providers.setNvimProvider(
      NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: nvimCWD),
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
        activePaneCWD: "/tmux",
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
    expectEqual(snapshot.nvim.status, .available)
    #expect(snapshot.nvim.workingDirectory == nil)
    expectEqual(snapshot.unavailableReasons, [])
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
      TmuxTerminalContextProviderSnapshot(status: .available, activePaneCWD: "/tmux"),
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
  }

  @Test func testAvailableTmuxWithoutCWDFallsBackToShellAndKeepsCapabilities() {
    var providers = TerminalContextProviderStore()
    providers.setTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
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
      focusedPaneContentID: "browser-pane",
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
      focusedPaneContentID: "missing-pane",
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
      TmuxTerminalContextProviderSnapshot(status: .available, activePaneCWD: "/tmux"),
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

  private func longLocalPath(named leaf: String) -> String {
    "/Users/asyl/" + Array(repeating: "long-path-component", count: 30)
      .joined(separator: "/") + "/" + leaf
  }

  private func tabRecord(
    focusedPaneContentID: PaneContentID?,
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
        focusedPaneContentID: focusedPaneContentID,
        lastFocusedTerminalLikePaneContentID: lastFocusedTerminalLikePaneContentID,
        focusHistory: [focusedPaneContentID, lastFocusedTerminalLikePaneContentID].compactMap(\.self)
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
