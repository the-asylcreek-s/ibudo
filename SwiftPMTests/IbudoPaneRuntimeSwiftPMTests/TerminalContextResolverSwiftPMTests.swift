import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

struct TerminalContextResolverSwiftPMTests {
  let now = Date(timeIntervalSince1970: 42)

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
