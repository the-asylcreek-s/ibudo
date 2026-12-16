import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

extension TerminalContextResolverSwiftPMTests {
  @Test func localCWDFollowsServerToolsBeforeShellAndRequested() {
    let nvim = serverTool(.nvim, cwd: "/nvim")
    let tmux = serverTool(.tmux, cwd: "/tmux")

    let both = resolveLocal(tools: [tmux, nvim])
    expectEqual(both.localCWD, "/nvim")
    expectEqual(both.cwdSource, .nvimPlugin)
    expectEqual(status(.nvimPlugin, in: both), .available)
    expectEqual(status(.tmux, in: both), .available)
    expectEqual(both.toolContexts.map(\.providerKind), [.nvimPlugin, .tmux])

    let tmuxOnly = resolveLocal(tools: [tmux])
    expectEqual(tmuxOnly.localCWD, "/tmux")
    expectEqual(tmuxOnly.cwdSource, .tmuxActivePane)
    expectEqual(status(.nvimPlugin, in: tmuxOnly), .notRegistered)

    let none = resolveLocal(tools: [])
    expectEqual(none.localCWD, "/reported")
    expectEqual(none.cwdSource, .shellReported)
  }

  @Test func nvimWithoutAUsableCWDFallsBackToTmuxThenShell() {
    let relative = resolveLocal(tools: [serverTool(.nvim, cwd: "relative"), serverTool(.tmux, cwd: "/tmux")])
    expectEqual(relative.localCWD, "/tmux")
    expectEqual(relative.cwdSource, .tmuxActivePane)

    let missing = resolveLocal(tools: [serverTool(.nvim, cwd: nil), serverTool(.tmux, cwd: nil)])
    expectEqual(missing.localCWD, "/reported")
    expectEqual(missing.cwdSource, .shellReported)
    expectEqual(status(.nvimPlugin, in: missing), .available)
  }

  @Test func expiredServerToolsFallBackToShellAndResolveAsStale() {
    let expired = RemoteToolProviderSnapshot(
      address: Self.toolAddress, revision: 1, registrations: [serverTool(.nvim, cwd: "/nvim")],
      receivedAt: now.addingTimeInterval(-60))
    let snapshot = resolveLocal(snapshot: expired)
    expectEqual(snapshot.localCWD, "/reported")
    expectEqual(status(.nvimPlugin, in: snapshot), .stale)
    expectEqual(snapshot.unavailableReasons, [.staleContext])
  }

  @Test func onlyCurrentRegistrationsOfThisPaneCount() {
    let other = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "session", paneContentID: "other-pane", connectionGeneration: "connection")
    let notCurrent = serverTool(.nvim, cwd: "/gone", isCurrent: false)
    let snapshot = resolveLocal(tools: [notCurrent])
    expectEqual(snapshot.localCWD, "/reported")
    expectEqual(status(.nvimPlugin, in: snapshot), .notRegistered)

    let foreign = RemoteToolProviderSnapshot(
      address: other, revision: 1, registrations: [serverTool(.nvim, cwd: "/foreign", session: other)],
      receivedAt: now)
    var providers = TerminalContextProviderStore()
    providers.recordRemoteToolProvider(foreign, for: "pane-1")
    let resolved = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1", workspaceTabID: "tab-1", providers: providers.snapshot(), now: now)
    expectEqual(resolved.localCWD, "/reported")
    #expect(resolved.remoteTools == nil)
  }

  private static let toolAddress = RemoteToolSessionAddress(
    remoteCapabilitySessionID: "session", paneContentID: "pane-1", connectionGeneration: "connection")

  private func serverTool(
    _ kind: RemoteToolKind, cwd: String?, isCurrent: Bool = true,
    session: RemoteToolSessionAddress = Self.toolAddress
  ) -> RemoteToolRegistration {
    RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: session, toolKind: kind, toolInstanceID: kind.rawValue, toolGeneration: 1),
      registrationID: "\(kind.rawValue)-registration", registrationGeneration: 1,
      capabilityID: "capability", cwd: cwd, isCurrent: isCurrent)
  }

  private func status(
    _ kind: TerminalContextProviderKind, in snapshot: ResolvedTerminalContextSnapshot
  ) -> TerminalContextProviderStatus? {
    snapshot.providerStatuses.first { $0.kind == kind }?.status
  }

  private func resolveLocal(tools: [RemoteToolRegistration]) -> ResolvedTerminalContextSnapshot {
    resolveLocal(
      snapshot: RemoteToolProviderSnapshot(
        address: Self.toolAddress, revision: 1, registrations: tools, receivedAt: now))
  }

  private func resolveLocal(snapshot: RemoteToolProviderSnapshot) -> ResolvedTerminalContextSnapshot {
    var providers = TerminalContextProviderStore()
    providers.recordRemoteToolProvider(snapshot, for: "pane-1")
    return TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested", reportedCWD: "/reported"),
      workspaceID: "workspace-1", workspaceTabID: "tab-1", providers: providers.snapshot(), now: now)
  }
}
