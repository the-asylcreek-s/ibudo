import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct ActionDiagnosticsSwiftPMTests {
  private let sentinel = "PRIVATE_SENTINEL"
  private let now = Date(timeIntervalSince1970: 1_000)

  @Test func excludesNestedPrivateStringsAndPreservesFocusAndCWDRelations() {
    var resolved = local()
    resolved.toolContexts = [.init(providerKind: .tmux, displayName: sentinel, displayDetails: [sentinel])]
    resolved.tmux = .init(status: .available, socketPath: sentinel, activePaneCWD: "/" + sentinel,
                         activePaneCurrentCommand: sentinel)
    resolved.nvim = .init(status: .available, focusedFilePath: sentinel, instanceID: sentinel,
                         rpcAddress: sentinel)
    let pane = PaneActionContext(id: PaneContentID(sentinel), index: 0, kind: .terminal,
                                title: sentinel, localCWD: sentinel, resolvedTerminalContext: resolved)
    let context = ActionContextSnapshot(
      focusedWindowID: sentinel, modalState: sentinel, configState: sentinel, keymapState: sentinel,
      workspace: .init(id: WorkspaceID(sentinel), index: 1, name: sentinel),
      workspaceTab: .init(id: WorkspaceTabID(sentinel), index: 1, title: sentinel),
      keyboardOwnerPane: pane, selectedPane: pane, deliveryTargetPane: pane,
      selectedPanelItemID: sentinel, repo: .init(root: sentinel, branch: sentinel))
    let report = ActionContextDiagnosticsReport(context: context, now: now)
    #expect(report.keyboardMatchesDelivery == true)
    #expect(report.terminal?.requestedMatchesReported == false)
    #expect(report.terminal?.reportedMatchesEffective == true)
    let text = ShellActionContextFormatter.format(report)
    #expect(!text.contains(sentinel))
    #expect(text.count <= 3_900)
    #expect(!String(reflecting: report).contains(sentinel))
    let absent = ActionContextDiagnosticsReport(context: .init())
    #expect(absent.keyboardMatchesSelected == nil)
    #expect(absent.terminal == nil)
  }

  @Test func resolvedRemoteStatusesAndSelectableWinnerAreDistinctFromRegistrations() {
    for (count, current, age, winner) in [(1, true, 0.0, true), (1, false, 0, false),
                                          (2, true, 0, false), (1, true, 20, false)] {
      let resolved = remote(count: count, current: current)
      let report = TerminalDiagnosticsReport(resolved: resolved, now: now.addingTimeInterval(age))
      #expect(report.providerStatuses == [.init(kind: .nvimPlugin, status: .available)])
      #expect(report.registeredToolCount == count)
      #expect((report.selectedToolKind == .nvim) == winner)
      #expect(report.toolGenerationPresent)
      #expect(report.connectionGenerationPresent)
      #expect(report.helperSessionPresent)
      #expect(report.remoteBridgeStatus == (age == 0 ? .available : .stale))
      #expect(!String(reflecting: report).contains(sentinel))
    }
  }

  @Test func boundedReportsRejectCrossPaneToolOwnerAndKeepAbsentRelationsUnknown() {
    var resolved = remote(count: 100, current: true)
    resolved.paneContentID = "different"
    resolved.providerStatuses = Array(repeating: .init(kind: .nvimPlugin, status: .stale), count: 200)
    let report = TerminalDiagnosticsReport(resolved: resolved, now: now)
    #expect(report.registeredToolCount == 64)
    #expect(report.providerStatuses.count == 16)
    #expect(report.remoteBridgeStatus == .invalid)
    #expect(report.selectedToolKind == nil)
    #expect(report.requestedMatchesReported == nil)
    #expect(report.effectiveCWDPresent)
  }

  @Test func sshCapabilityAndCWDProjectionUsesOwningContext() throws {
    let launch = try SSHPaneLaunchIdentity(profile: SSHProfile(
      displayName: sentinel, address: sentinel, createdAt: now, updatedAt: now))
    let ssh = SSHTerminalPaneContext(
      launchIdentity: launch, resolvedDisplayLabel: sentinel,
      requestedRemoteCWD: .init(authority: sentinel, path: "/" + sentinel, trust: .requested),
      reportedRemoteCWD: .init(authority: sentinel, path: "/" + sentinel, trust: .reported),
      remoteCapabilitySessionID: sentinel, remoteCapabilityState: .degraded,
      remoteCapabilityDiagnostic: .deadline,
      remoteCapabilitySummary: try .init(protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible, capabilities: [.control, .filesystemTransport]))
    let resolved = remote(count: 0, current: false)
    let report = TerminalDiagnosticsReport(resolved: resolved, sshContext: ssh, now: now)
    #expect(report.requestedMatchesReported == true)
    #expect(report.requestedMatchesEffective == true)
    #expect(report.sshCapabilityState == .degraded)
    #expect(report.sshCapabilityDiagnostic == .deadline)
    #expect(report.sshCapabilities == [.control, .filesystemTransport])
    #expect(report.helperSessionPresent)
    #expect(!String(reflecting: report).contains(sentinel))
    let context = ActionContextSnapshot(
      keyboardOwnerPane: .init(id: "one", index: 0, kind: .terminal, title: sentinel),
      selectedPane: .init(id: "two", index: 1, kind: .terminal, title: sentinel))
    #expect(ActionContextDiagnosticsReport(context: context).keyboardMatchesSelected == false)
  }

  private func local() -> ResolvedTerminalContextSnapshot {
    .init(workspaceID: WorkspaceID(sentinel), workspaceTabID: WorkspaceTabID(sentinel),
          paneContentID: PaneContentID(sentinel), paneKind: .terminal, resolvedAt: now,
          localCWD: "/reported/" + sentinel, cwdSource: .shellReported,
          shell: .init(status: .available, reportedCWD: "/reported/" + sentinel),
          requestedCWD: .init(status: .available, requestedCWD: "/requested/" + sentinel))
  }

  private func remote(count: Int, current: Bool) -> ResolvedTerminalContextSnapshot {
    let address = RemoteToolSessionAddress(remoteCapabilitySessionID: sentinel,
                                          paneContentID: sentinel, connectionGeneration: sentinel)
    let registration = RemoteToolRegistration(
      address: .init(session: address, toolKind: .nvim, toolInstanceID: sentinel, toolGeneration: 7),
      registrationID: sentinel, registrationGeneration: 4, capabilityID: sentinel,
      cwd: "/" + sentinel, capabilities: [sentinel], currentFile: sentinel,
      buffers: [sentinel], isCurrent: current)
    return .init(
      workspaceID: WorkspaceID(sentinel), workspaceTabID: WorkspaceTabID(sentinel),
      paneContentID: PaneContentID(sentinel), paneKind: .sshTerminal, resolvedAt: now,
      remoteTools: .init(address: address, revision: 1,
                         registrations: Array(repeating: registration, count: count), receivedAt: now),
      remoteCWD: .init(authority: sentinel, path: "/" + sentinel, trust: .reported),
      cwdSource: .nvimPlugin, providerStatuses: [.init(kind: .nvimPlugin, status: .available)],
      tmux: .init(status: .notApplicable), nvim: .init(status: .notApplicable))
  }
}
