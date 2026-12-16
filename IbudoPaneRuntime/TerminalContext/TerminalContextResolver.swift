import Foundation
import IbudoCore

public enum TerminalContextResolver {
  public static func resolveFocused(
    in tab: WorkspaceTabRecord,
    workspaceID: WorkspaceID,
    providers: TerminalContextProviderStoreSnapshot,
    now: Date
  ) -> ResolvedTerminalContextSnapshot? {
    guard
      let paneID = tab.focusState.selectedPaneContentID,
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
    else {
      return nil
    }

    return resolve(
      pane: pane,
      workspaceID: workspaceID,
      workspaceTabID: tab.id,
      providers: providers,
      now: now
    )
  }

  public static func resolveLastTerminalLike(
    in tab: WorkspaceTabRecord,
    workspaceID: WorkspaceID,
    providers: TerminalContextProviderStoreSnapshot,
    now: Date
  ) -> ResolvedTerminalContextSnapshot? {
    guard
      let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
    else {
      return nil
    }

    return resolve(
      pane: pane,
      workspaceID: workspaceID,
      workspaceTabID: tab.id,
      providers: providers,
      now: now
    )
  }

  public static func resolve(
    pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    providers: TerminalContextProviderStoreSnapshot,
    now: Date
  ) -> ResolvedTerminalContextSnapshot {
    switch pane.kind {
    case .terminal:
      return resolveLocalTerminal(
        pane: pane,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        providers: providers,
        now: now
      )
    case .sshTerminal:
      return resolveSSHTerminal(
        pane: pane,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        providers: providers,
        now: now
      )
    case .browser, .filePreview, .diff, .capturedPanel:
      return unavailableSnapshot(
        pane: pane,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        now: now,
        providerGeneration: providers.generation(for: pane.id),
        providerResourceGeneration: providers.resourceGeneration(for: pane.id),
        reason: .unsupportedPaneKind
      )
    }
  }

  private static func resolveLocalTerminal(
    pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    providers: TerminalContextProviderStoreSnapshot,
    now: Date
  ) -> ResolvedTerminalContextSnapshot {
    let terminalContext = pane.terminalContext
    let remoteTools = providers.remoteToolProvider(for: pane.id).flatMap {
      $0.address.paneContentID == pane.id.rawValue ? $0 : nil
    }
    let nvimTool = serverTool(.nvim, in: remoteTools, now: now)
    let tmuxTool = serverTool(.tmux, in: remoteTools, now: now)
    let nvim = NvimTerminalContextProviderSnapshot(
      status: nvimTool.status,
      unavailableReasons: nvimTool.status == .stale ? [.staleContext] : [])
    let tmux = TmuxTerminalContextProviderSnapshot(
      status: tmuxTool.status,
      unavailableReasons: tmuxTool.status == .stale ? [.staleContext] : [])
    let shell = shellProvider(from: terminalContext)
    let requested = requestedProvider(from: terminalContext)
    let candidates: [(String?, TerminalContextCWDSource, TerminalContextProviderStatus)] = [
      (nvimTool.registration?.cwd, .nvimPlugin, nvimTool.status),
      (tmuxTool.registration?.cwd, .tmuxActivePane, tmuxTool.status),
      (shell.reportedCWD, .shellReported, shell.status),
      (requested.requestedCWD, .requested, requested.status),
    ]
    let selected = candidates.first { cwd, _, status in
      status == .available && TerminalContextProviderDetailLimits.acceptedLocalCWD(cwd) != nil
    }
    let localUnavailableReasons = localUnavailableReasons(
      selectedLocalCWD: selected?.0,
      providers: [shell, requested, tmux, nvim]
    )

    return ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneContentID: pane.id,
      paneKind: pane.kind,
      resolvedAt: now,
      remoteTools: remoteTools,
      localCWD: selected?.0,
      providerGeneration: providers.generation(for: pane.id),
      providerResourceGeneration: providers.resourceGeneration(for: pane.id),
      cwdSource: selected?.1 ?? .none,
      providerStatuses: statuses(
        shell: shell,
        requested: requested,
        ssh: SSHTerminalContextProviderSnapshot(status: .notApplicable),
        tmux: tmux,
        nvim: nvim
      ),
      toolContexts: registeredToolContexts(nvim: nvimTool.registration, tmux: tmuxTool.registration)
        + toolContexts(shell, requested),
      shell: shell,
      requestedCWD: requested,
      ssh: SSHTerminalContextProviderSnapshot(status: .notApplicable),
      tmux: tmux,
      nvim: nvim,
      capabilities: capabilities(shell, requested),
      unavailableReasons: localUnavailableReasons
    )
  }

  private static func registeredToolContexts(
    nvim: RemoteToolRegistration?, tmux: RemoteToolRegistration?
  ) -> [TerminalToolContextSnapshot] {
    (nvim == nil ? [] : [.init(providerKind: .nvimPlugin, displayName: "nvim")])
      + (tmux == nil ? [] : [.init(providerKind: .tmux, displayName: "tmux")])
  }

  /// The server's registration of `kind` for the pane, and whether its lease still holds.
  private static func serverTool(
    _ kind: RemoteToolKind, in snapshot: RemoteToolProviderSnapshot?, now: Date
  ) -> (registration: RemoteToolRegistration?, status: TerminalContextProviderStatus) {
    guard
      let registration = snapshot?.registrations.first(where: {
        $0.address.toolKind == kind && $0.isCurrent && $0.address.session == snapshot?.address
      })
    else { return (nil, .notRegistered) }
    return (registration, snapshot?.isFresh(at: now) == true ? .available : .stale)
  }

  private static func resolveSSHTerminal(
    pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    providers: TerminalContextProviderStoreSnapshot,
    now: Date
  ) -> ResolvedTerminalContextSnapshot {
    let ssh = sshProvider(from: pane.sshTerminalContext)
    let candidate = providers.remoteToolProvider(for: pane.id)
    let remoteTools = candidate.flatMap { provider in
      pane.sshTerminalContext?.remoteCapabilityState == .ready
        && pane.sshTerminalContext?.remoteCapabilitySessionID
          == provider.address.remoteCapabilitySessionID
        && provider.address.paneContentID == pane.id.rawValue ? provider : nil
    }
    let tmux = TmuxTerminalContextProviderSnapshot(status: .notApplicable)
    let nvim = NvimTerminalContextProviderSnapshot(status: .notApplicable)
    let requested = pane.sshTerminalContext?.requestedRemoteCWD.flatMap {
      ResolvedTerminalContextSnapshot.acceptedRemotePath($0.path) ? $0 : nil
    }
    var result = ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneContentID: pane.id,
      paneKind: pane.kind,
      resolvedAt: now,
      remoteTools: remoteTools,
      remoteConnectionGeneration: pane.sshTerminalContext?.remoteConnectionGeneration,
      remoteCapabilitySessionID: pane.sshTerminalContext?.remoteCapabilitySessionID,
      remoteCWD: ssh.remoteCWD ?? requested,
      providerGeneration: providers.generation(for: pane.id),
      providerResourceGeneration: providers.resourceGeneration(for: pane.id),
      cwdSource: ssh.status == .available ? .sshRemote : requested == nil ? .none : .requested,
      providerStatuses: statuses(
        shell: ShellTerminalContextProviderSnapshot(status: .notApplicable),
        requested: RequestedCWDTerminalContextProviderSnapshot(status: .notApplicable),
        ssh: ssh,
        tmux: tmux,
        nvim: nvim
      ),
      toolContexts: toolContexts(ssh),
      shell: ShellTerminalContextProviderSnapshot(status: .notApplicable),
      requestedCWD: RequestedCWDTerminalContextProviderSnapshot(status: .notApplicable),
      ssh: ssh,
      tmux: tmux,
      nvim: nvim,
      capabilities: capabilities(ssh),
      unavailableReasons: unavailableReasons(ssh)
    )
    if let selected = result.selectedRemoteTool {
      result.remoteCWD = RemoteLocation(
        authority: ssh.remoteCWD?.authority ?? requested?.authority
          ?? pane.sshTerminalContext?.launchIdentity.address ?? "",
        path: selected.cwd,
        trust: .reported
      )
      result.cwdSource = selected.address.toolKind == .nvim ? .nvimPlugin : .tmuxActivePane
      result.capabilities = [.reportRemoteCWD, .describeRemoteLocation]
      result.unavailableReasons = []
    }
    for kind in [RemoteToolKind.nvim, .tmux] {
      let providerKind: TerminalContextProviderKind = kind == .nvim ? .nvimPlugin : .tmux
      let registered = remoteTools?.registrations.contains { $0.address.toolKind == kind } == true
      let status: TerminalContextProviderStatus =
        registered
        ? (remoteTools?.isFresh(at: now) == true ? .available : .stale) : .notRegistered
      result.providerStatuses.removeAll { $0.kind == providerKind }
      result.providerStatuses.append(.init(kind: providerKind, status: status))
      if registered {
        result.toolContexts.append(.init(providerKind: providerKind, displayName: kind.rawValue))
      }
    }
    return result
  }

  private static func unavailableSnapshot(
    pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    now: Date,
    providerGeneration: UInt64?,
    providerResourceGeneration: UInt64?,
    reason: TerminalContextUnavailableReason
  ) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneContentID: pane.id,
      paneKind: pane.kind,
      resolvedAt: now,
      providerGeneration: providerGeneration,
      providerResourceGeneration: providerResourceGeneration,
      cwdSource: .none,
      unavailableReasons: [reason]
    )
  }

  private static func shellProvider(
    from context: TerminalPaneContext?
  ) -> ShellTerminalContextProviderSnapshot {
    guard let reportedCWD = context?.reportedCWD else {
      return ShellTerminalContextProviderSnapshot(status: .notRegistered)
    }

    guard reportedCWD.isAbsoluteLocalPath else {
      return ShellTerminalContextProviderSnapshot(
        status: .invalid,
        reportedCWD: reportedCWD,
        unavailableReasons: [.invalidContext]
      )
    }

    return ShellTerminalContextProviderSnapshot(
      status: .available,
      reportedCWD: reportedCWD,
      capabilities: [.reportLocalCWD]
    )
  }

  private static func requestedProvider(
    from context: TerminalPaneContext?
  ) -> RequestedCWDTerminalContextProviderSnapshot {
    guard let requestedCWD = context?.requestedCWD else {
      return RequestedCWDTerminalContextProviderSnapshot(status: .notRegistered)
    }

    guard requestedCWD.isAbsoluteLocalPath else {
      return RequestedCWDTerminalContextProviderSnapshot(
        status: .invalid,
        requestedCWD: requestedCWD,
        unavailableReasons: [.invalidContext]
      )
    }

    return RequestedCWDTerminalContextProviderSnapshot(
      status: .available,
      requestedCWD: requestedCWD,
      capabilities: [.reportLocalCWD]
    )
  }

  private static func sshProvider(
    from context: SSHTerminalPaneContext?
  ) -> SSHTerminalContextProviderSnapshot {
    guard let remoteCWD = context?.trustedReportedRemoteCWD else {
      return SSHTerminalContextProviderSnapshot(
        status: .unavailable,
        unavailableReasons: [.noRemoteCWD]
      )
    }

    return SSHTerminalContextProviderSnapshot(
      status: .available,
      remoteCWD: remoteCWD,
      capabilities: [.reportRemoteCWD, .describeRemoteLocation]
    )
  }

  private static func statuses(
    shell: ShellTerminalContextProviderSnapshot,
    requested: RequestedCWDTerminalContextProviderSnapshot,
    ssh: SSHTerminalContextProviderSnapshot,
    tmux: TmuxTerminalContextProviderSnapshot,
    nvim: NvimTerminalContextProviderSnapshot
  ) -> [TerminalContextProviderStatusSnapshot] {
    [
      TerminalContextProviderStatusSnapshot(kind: .nvimPlugin, status: nvim.status),
      TerminalContextProviderStatusSnapshot(kind: .tmux, status: tmux.status),
      TerminalContextProviderStatusSnapshot(kind: .shell, status: shell.status),
      TerminalContextProviderStatusSnapshot(kind: .requestedCWD, status: requested.status),
      TerminalContextProviderStatusSnapshot(kind: .ssh, status: ssh.status),
    ]
  }

  private static func toolContexts(_ providers: ToolContextProviding...)
    -> [TerminalToolContextSnapshot]
  {
    providers.compactMap(\.toolContext)
  }

  private static func capabilities(_ providers: CapabilityProviding...)
    -> [TerminalContextCapability]
  {
    providers.flatMap(\.capabilities).deduplicated()
  }

  private static func unavailableReasons(
    _ providers: UnavailableReasonProviding...
  ) -> [TerminalContextUnavailableReason] {
    providers.flatMap(\.unavailableReasons).deduplicated()
  }

  private static func localUnavailableReasons(
    selectedLocalCWD: String?,
    providers: [UnavailableReasonProviding]
  ) -> [TerminalContextUnavailableReason] {
    let providerReasons = providers.flatMap(\.unavailableReasons).deduplicated()
    guard selectedLocalCWD == nil else {
      return providerReasons
    }

    return providerReasons.isEmpty ? [.noReportedCWD] : providerReasons
  }
}

private protocol ToolContextProviding {
  var toolContext: TerminalToolContextSnapshot? { get }
}

private protocol CapabilityProviding {
  var capabilities: [TerminalContextCapability] { get }
}

private protocol UnavailableReasonProviding {
  var unavailableReasons: [TerminalContextUnavailableReason] { get }
}

extension ShellTerminalContextProviderSnapshot:
  ToolContextProviding, CapabilityProviding, UnavailableReasonProviding
{}
extension RequestedCWDTerminalContextProviderSnapshot:
  ToolContextProviding, CapabilityProviding, UnavailableReasonProviding
{}
extension SSHTerminalContextProviderSnapshot:
  ToolContextProviding, CapabilityProviding, UnavailableReasonProviding
{}
extension TmuxTerminalContextProviderSnapshot:
  ToolContextProviding, CapabilityProviding, UnavailableReasonProviding
{}
extension NvimTerminalContextProviderSnapshot:
  ToolContextProviding, CapabilityProviding, UnavailableReasonProviding
{}

extension Array where Element: Hashable {
  fileprivate func deduplicated() -> [Element] {
    var seen = Set<Element>()
    return filter { seen.insert($0).inserted }
  }
}

extension String {
  fileprivate var isAbsoluteLocalPath: Bool {
    hasPrefix("/") && !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}
